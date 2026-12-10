// BrowserBridge: turn bookkeeping (tasks, stopped turns, owners), tab
// bookkeeping (owned, homes, keeps, claims, attached tabs), the command entry
// point, end / stop / sweep, Chrome event handling and persistence.

import { LIMITS, DEFAULT_GROUP_TITLE, DEFAULT_CURSOR_COLOR, STORAGE_KEYS } from './limits.js';
import { MESSAGES, fail } from './messages.js';
import { realClock, KeyedQueue } from './clock.js';
import { normalizeGroupTitle, normalizeCursorColor, normalizeSay, ownerFromTaskIdentifier } from './textRules.js';
import { invalidateTabState, getTabOrNull } from './tabSession.js';
import { TabPolicy } from './tabPolicy.js';
import { DownloadTracker } from './downloads.js';
import { UploadStager } from './uploads.js';
import { removePresence } from './presence.js';
import { runTaskOperation } from './operations.js';

// Operations that do not count as "this turn used Chrome" for end-of-turn tidying.
const BOOKKEEPING_OPERATIONS = new Set(['stage_file', 'page_site']);

export class BrowserBridge {
  constructor(chrome, { clock = realClock, newIdentifier = () => crypto.randomUUID() } = {}) {
    this.chrome = chrome;
    this.clock = clock;
    this.newIdentifier = newIdentifier;

    this.tasks = new Map(); // task → { task, owner, groupTitle, cursorColor, say, lastTabId, usedChrome }
    this.stoppedTasks = new Map(); // task → reason
    this.ownedTabs = new Map(); // tabId → owner
    this.homes = new Map(); // owner → { groupId?, windowId }
    this.keptTabs = new Map(); // tabId → { owner, why, at }
    this.claims = new Map(); // tabId → claim (see TabPolicy.claimTab)
    this.attachedTabs = new Map(); // tabId → tab state (see createTabState)
    this.targetClosedDropsByTab = new Map();

    this.refCounter = 0;
    this.lastInput = null;
    this.cursorOverlayEnabled = true;
    this.queue = new KeyedQueue();
    this.tabPolicy = new TabPolicy(this);
    this.downloads = new DownloadTracker(this);
    this.uploadStager = new UploadStager();
    this.stateChangeListeners = new Set();
  }

  // ---- Small shared helpers ------------------------------------------------

  nextRef() {
    this.refCounter += 1;
    return `e${this.refCounter}`;
  }

  recordInput(task) {
    this.lastInput = { task, at: this.clock.now() };
  }

  assertTaskRunning(task) {
    if (this.stoppedTasks.has(task)) fail(MESSAGES.accessStopped(this.stoppedTasks.get(task)));
    if (!this.tasks.has(task)) fail(MESSAGES.accessStopped('the turn is not running'));
  }

  onStateChange(listener) {
    this.stateChangeListeners.add(listener);
    return () => this.stateChangeListeners.delete(listener);
  }

  notifyStateChange() {
    for (const listener of this.stateChangeListeners) {
      try {
        listener();
      } catch {
        // A UI listener must never break the bridge.
      }
    }
  }

  rememberStopped(task, reason) {
    this.stoppedTasks.delete(task);
    this.stoppedTasks.set(task, reason);
    while (this.stoppedTasks.size > LIMITS.rememberedStoppedTasks) {
      this.stoppedTasks.delete(this.stoppedTasks.keys().next().value);
    }
  }

  // ---- Command entry point -------------------------------------------------

  async execute(incomingRequest) {
    const request = { ...incomingRequest };
    // Internal fields only the extension itself may set.
    delete request.inBatch;
    delete request.afterSteps;
    delete request.deadline;

    switch (request.operation) {
      case 'sweep':
        return this.sweep(request.running);
      case 'show':
        if (typeof request.owner !== 'string' || request.owner === '') return { shown: false };
        return this.tabPolicy.showTabForOwner(request.owner, request.url);
      case 'end':
        if (typeof request.task !== 'string' || request.task === '') fail(MESSAGES.missingTask);
        return this.end(request.task, {
          tidy: request.tidy === true,
          reason: request.tidy === true ? 'the turn has ended' : 'the app ended the turn after a timeout',
        });
      default:
        break;
    }

    if (typeof request.task !== 'string' || request.task === '') fail(MESSAGES.missingTask);
    const taskRecord = this.beginTaskCall(request);
    // Every operation in one tab runs one at a time.
    const result = Number.isInteger(request.tabId)
      ? await this.queue.run(`tab:${request.tabId}`, () => runTaskOperation(this, taskRecord, request))
      : await runTaskOperation(this, taskRecord, request);
    const downloadReports = await this.downloads.reportsForTask(taskRecord.task);
    if (downloadReports.length > 0 && result && typeof result === 'object') result.downloads = downloadReports;
    this.notifyStateChange();
    return result;
  }

  // Registers the turn on its first call (clearing the owner's keeps) and
  // applies this call's turn metadata.
  beginTaskCall(request) {
    const task = request.task;
    if (this.stoppedTasks.has(task)) fail(MESSAGES.accessStopped(this.stoppedTasks.get(task)));
    let taskRecord = this.tasks.get(task);
    if (!taskRecord) {
      const owner = typeof request.owner === 'string' && request.owner !== '' ? request.owner : ownerFromTaskIdentifier(task);
      taskRecord = {
        task,
        owner,
        groupTitle: DEFAULT_GROUP_TITLE,
        cursorColor: DEFAULT_CURSOR_COLOR,
        say: undefined,
        lastTabId: undefined,
        usedChrome: false,
      };
      this.tasks.set(task, taskRecord);
      // A keep lasts one turn: the first call of a new turn clears the owner's keeps.
      this.tabPolicy.clearKeepsOfOwner(owner);
      this.persist();
    }
    if (request.groupTitle !== undefined) taskRecord.groupTitle = normalizeGroupTitle(request.groupTitle);
    const cursorColor = normalizeCursorColor(request.cursorColor);
    if (cursorColor) taskRecord.cursorColor = cursorColor;
    const say = normalizeSay(request.say);
    if (say) taskRecord.say = say;
    if (!BOOKKEEPING_OPERATIONS.has(request.operation)) taskRecord.usedChrome = true;
    return taskRecord;
  }

  // ---- Ending turns ---------------------------------------------------------

  async detachTab(tabId, { removePresence: shouldRemovePresence }) {
    const tabState = this.attachedTabs.get(tabId);
    if (!tabState) return;
    if (shouldRemovePresence) await removePresence(this, tabState);
    this.attachedTabs.delete(tabId);
    try {
      await this.chrome.debugger.detach({ tabId });
    } catch {
      // Already detached or the tab is gone.
    }
  }

  // Ends a turn. tidy: the app's normal end (close unkept tabs, release
  // claims, fold groups). handOver: the user or the app stopped the job, so
  // its tabs become the user's and nothing closes them. Neither: detach only.
  async end(task, { tidy = false, handOver = false, reason }) {
    const taskRecord = this.tasks.get(task);
    this.rememberStopped(task, reason);
    if (!taskRecord) return { ended: true, closed: [] };
    this.tasks.delete(task);
    this.uploadStager.forgetTask(task);
    this.downloads.forgetTask(task);
    const owner = taskRecord.owner;

    for (const [tabId, tabState] of [...this.attachedTabs]) {
      if (tabState.task === task) await this.detachTab(tabId, { removePresence: true });
    }

    const claimsOfTask = [...this.claims].filter(([, claim]) => claim.task === task);
    let closedTabIds = [];
    if (handOver) {
      for (const [tabId, tabOwner] of [...this.ownedTabs]) {
        if (tabOwner !== owner) continue;
        this.ownedTabs.delete(tabId);
        this.keptTabs.delete(tabId);
      }
      for (const [tabId] of claimsOfTask) this.claims.delete(tabId);
    } else if (tidy) {
      if (taskRecord.usedChrome) closedTabIds = await this.tabPolicy.closeUnkeptTabsOfOwner(owner);
      const groupsToFold = new Set();
      const home = this.homes.get(owner);
      if (home?.groupId !== undefined) groupsToFold.add(home.groupId);
      for (const [tabId, claim] of claimsOfTask) {
        if (claim.into !== -1) groupsToFold.add(claim.into);
        await this.tabPolicy.releaseClaim(tabId, claim);
      }
      for (const groupId of groupsToFold) await this.tabPolicy.foldGroup(groupId);
    } else {
      for (const [tabId] of claimsOfTask) this.claims.delete(tabId);
    }

    await this.persist();
    this.notifyStateChange();
    return { ended: true, closed: closedTabIds };
  }

  // Stops every running turn (popup Stop, host stop, disconnect, deselection).
  async stop(reason, { handOver = false } = {}) {
    for (const task of [...this.tasks.keys()]) {
      await this.end(task, { tidy: false, handOver, reason });
    }
  }

  // After the app (re)connects: end turns it no longer runs, then tidy the
  // tabs of every owner with no running turn.
  async sweep(running) {
    const runningTasks = new Set(Array.isArray(running) ? running.filter((task) => typeof task === 'string') : []);
    for (const task of [...this.tasks.keys()]) {
      if (!runningTasks.has(task)) await this.end(task, { tidy: false, reason: 'the Deskbuddy app restarted' });
    }
    const runningOwners = new Set([...runningTasks].map(ownerFromTaskIdentifier));
    for (const taskRecord of this.tasks.values()) runningOwners.add(taskRecord.owner);

    const knownOwners = new Set([...this.ownedTabs.values(), ...this.homes.keys(), ...[...this.keptTabs.values()].map((keep) => keep.owner)]);
    const closedTabIds = [];
    for (const owner of knownOwners) {
      if (runningOwners.has(owner)) continue;
      closedTabIds.push(...(await this.tabPolicy.closeUnkeptTabsOfOwner(owner)));
      const home = this.homes.get(owner);
      if (home?.groupId !== undefined) await this.tabPolicy.foldGroup(home.groupId);
    }
    await this.persist();
    this.notifyStateChange();
    return { swept: true, closed: closedTabIds };
  }

  // ---- Chrome events -------------------------------------------------------

  handleDebuggerEvent(source, method, params = {}) {
    const tabState = this.attachedTabs.get(source?.tabId);
    if (!tabState) return;
    switch (method) {
      case 'Page.frameNavigated':
        // Main frame only: ad iframes navigating must not retire refs.
        if (!params.frame?.parentId) {
          tabState.mainFrameId = params.frame?.id ?? tabState.mainFrameId;
          invalidateTabState(this, tabState);
        }
        break;
      case 'Page.navigatedWithinDocument':
        if (!tabState.mainFrameId || params.frameId === tabState.mainFrameId) invalidateTabState(this, tabState);
        break;
      case 'Page.javascriptDialogOpening':
        tabState.dialog = { type: String(params.type ?? 'alert'), message: String(params.message ?? '').slice(0, 500) };
        for (const listener of [...tabState.dialogListeners]) listener();
        break;
      case 'Page.javascriptDialogClosed':
        tabState.dialog = null;
        break;
      case 'Page.fileChooserOpened':
        for (const listener of [...tabState.fileChooserListeners]) listener(params);
        break;
      case 'Network.requestWillBeSent': {
        const requestMethod = String(params.request?.method ?? 'GET').toUpperCase();
        if (requestMethod !== 'GET' && (params.type === 'XHR' || params.type === 'Fetch')) {
          tabState.savingRequests.set(params.requestId, this.clock.now());
        }
        break;
      }
      case 'Network.loadingFinished':
      case 'Network.loadingFailed':
        tabState.savingRequests.delete(params.requestId);
        break;
      default:
        break;
    }
  }

  async handleDebuggerDetach(source, reason) {
    const tabId = source?.tabId;
    const tabState = this.attachedTabs.get(tabId);
    if (!tabState) return;
    this.attachedTabs.delete(tabId);
    const task = tabState.task;
    if (reason === 'canceled_by_user') {
      await this.end(task, { handOver: true, reason: 'the user dismissed Chrome\'s debugging bar' });
      return;
    }
    if (reason === 'target_closed') {
      const tab = await getTabOrNull(this.chrome, tabId);
      if (!tab) return;
      // Another extension's frame or a page swap: the next call reattaches.
      const drops = (this.targetClosedDropsByTab.get(tabId) ?? 0) + 1;
      this.targetClosedDropsByTab.set(tabId, drops);
      if (drops >= LIMITS.targetClosedDropsBeforeEnd) {
        this.targetClosedDropsByTab.delete(tabId);
        await this.end(task, { reason: 'Chrome detached from this tab three times' });
      }
      return;
    }
    await this.end(task, { reason: `Chrome detached the debugger (${reason})` });
  }

  handleTabUpdated(tabId, changeInfo) {
    const tabState = this.attachedTabs.get(tabId);
    if (!tabState) return;
    if (changeInfo.url !== undefined || changeInfo.status === 'loading') invalidateTabState(this, tabState);
  }

  handleTabRemoved(tabId) {
    this.attachedTabs.delete(tabId);
    this.targetClosedDropsByTab.delete(tabId);
    const wasOwned = this.ownedTabs.delete(tabId);
    const wasKept = this.keptTabs.delete(tabId);
    const wasClaimed = this.claims.delete(tabId);
    if (wasOwned || wasKept || wasClaimed) this.persist();
    this.notifyStateChange();
  }

  // ---- Persistence ---------------------------------------------------------

  savedState() {
    return {
      owned: [...this.ownedTabs],
      homes: [...this.homes],
      kept: [...this.keptTabs],
    };
  }

  mergeSavedState(savedState) {
    if (!savedState || typeof savedState !== 'object') return;
    for (const [tabId, owner] of savedState.owned ?? []) if (!this.ownedTabs.has(tabId)) this.ownedTabs.set(tabId, owner);
    for (const [owner, home] of savedState.homes ?? []) if (!this.homes.has(owner)) this.homes.set(owner, home);
    for (const [tabId, keep] of savedState.kept ?? []) if (!this.keptTabs.has(tabId)) this.keptTabs.set(tabId, keep);
  }

  async persist() {
    try {
      await this.chrome.storage.session.set({ [STORAGE_KEYS.tabState]: this.savedState() });
    } catch {
      // Session storage can be unavailable while Chrome shuts down.
    }
  }

  async restore() {
    try {
      const sessionData = await this.chrome.storage.session.get(STORAGE_KEYS.tabState);
      this.mergeSavedState(sessionData?.[STORAGE_KEYS.tabState]);
    } catch {
      // Nothing saved.
    }
    try {
      const localData = await this.chrome.storage.local.get(STORAGE_KEYS.tabStateAcrossUpdate);
      const acrossUpdate = localData?.[STORAGE_KEYS.tabStateAcrossUpdate];
      if (acrossUpdate) {
        if (this.clock.now() - acrossUpdate.at <= LIMITS.updateStateMaximumAgeMs) this.mergeSavedState(acrossUpdate.state);
        await this.chrome.storage.local.remove(STORAGE_KEYS.tabStateAcrossUpdate);
        await this.persist();
      }
    } catch {
      // Nothing saved across an update.
    }
  }

  // ---- Popup data ----------------------------------------------------------

  // Up to three working jobs with up to four tabs each, for the popup cards.
  async workingJobs() {
    const jobsByOwner = new Map();
    for (const taskRecord of this.tasks.values()) {
      if (!jobsByOwner.has(taskRecord.owner)) jobsByOwner.set(taskRecord.owner, { name: taskRecord.groupTitle, doing: taskRecord.say ?? '', tabIds: [] });
      const job = jobsByOwner.get(taskRecord.owner);
      job.name = taskRecord.groupTitle;
      if (taskRecord.say) job.doing = taskRecord.say;
    }
    const addTab = (owner, tabId) => {
      const job = jobsByOwner.get(owner);
      if (job && !job.tabIds.includes(tabId)) job.tabIds.push(tabId);
    };
    for (const [tabId, tabState] of this.attachedTabs) addTab(this.tasks.get(tabState.task)?.owner, tabId);
    for (const [tabId, claim] of this.claims) addTab(claim.owner, tabId);
    for (const [tabId, owner] of this.ownedTabs) addTab(owner, tabId);

    const jobs = [];
    for (const job of jobsByOwner.values()) {
      const tabs = [];
      for (const tabId of job.tabIds.slice(0, 4)) {
        const tab = await getTabOrNull(this.chrome, tabId);
        if (tab) tabs.push({ id: tab.id, title: tab.title ?? '', url: tab.url ?? '', favIconUrl: tab.favIconUrl ?? '' });
      }
      jobs.push({ name: job.name, doing: job.doing, tabs, moreTabs: Math.max(0, job.tabIds.length - 4) });
    }
    return jobs;
  }
}
