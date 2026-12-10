// Where tabs open (one blue group per owner), using the user's tabs (claims),
// other jobs' tabs (holders), keeps, closing, folding and "show".

import { LIMITS, GROUP_COLOR } from './limits.js';
import { MESSAGES, fail, messageOf } from './messages.js';
import { isAllowedWebURL, urlKeepsEveryPartOf } from './textRules.js';
import { getTabOrNull } from './tabSession.js';

const NO_GROUP = -1;

export class TabPolicy {
  constructor(bridge) {
    this.bridge = bridge;
  }

  get chrome() {
    return this.bridge.chrome;
  }

  // Chrome refuses tab edits while the user drags a tab; retry a few times.
  async retryingTabEdit(edit) {
    for (let attempt = 0; ; attempt += 1) {
      try {
        return await edit();
      } catch (error) {
        if (attempt >= LIMITS.tabEditRetries || !/tabs cannot be edited right now/i.test(messageOf(error))) throw error;
        await this.bridge.clock.sleep(LIMITS.tabEditRetryDelayMs);
      }
    }
  }

  async usersCurrentTabId() {
    try {
      const [activeTab] = await this.chrome.tabs.query({ active: true, lastFocusedWindow: true });
      return activeTab?.id;
    } catch {
      return undefined;
    }
  }

  async groupExists(groupId) {
    if (groupId === undefined || groupId === NO_GROUP) return null;
    try {
      return await this.chrome.tabGroups.get(groupId);
    } catch {
      return null;
    }
  }

  // ---- Holders and claims -------------------------------------------------

  // The label of another running job that owns, claims or is attached to the tab.
  otherJobHoldingTab(taskRecord, tabId) {
    const { bridge } = this;
    for (const otherTask of bridge.tasks.values()) {
      if (otherTask.owner === taskRecord.owner) continue;
      const ownsIt = bridge.ownedTabs.get(tabId) === otherTask.owner;
      const claimsIt = bridge.claims.get(tabId)?.owner === otherTask.owner;
      const attachedTask = bridge.attachedTabs.get(tabId)?.task;
      const attachedToIt = attachedTask !== undefined && bridge.tasks.get(attachedTask)?.owner === otherTask.owner;
      if (ownsIt || claimsIt || attachedToIt) return otherTask.groupTitle;
    }
    return null;
  }

  assertNotHeldByOtherJob(taskRecord, tabId) {
    const holderLabel = this.otherJobHoldingTab(taskRecord, tabId);
    if (holderLabel !== null) fail(MESSAGES.tabHeldByOtherJob(holderLabel));
  }

  // Using a tab this owner did not open claims it, unless the operation only
  // looks and the tab is not the one the user is looking at.
  async holdTab(taskRecord, tabId, looksOnly) {
    const { bridge } = this;
    if (bridge.ownedTabs.get(tabId) === taskRecord.owner) return;
    if (bridge.claims.get(tabId)?.owner === taskRecord.owner) return;
    if (looksOnly && (await this.usersCurrentTabId()) !== tabId) return;
    await this.claimTab(taskRecord, tabId);
  }

  async claimTab(taskRecord, tabId) {
    const { bridge, chrome } = this;
    const tab = await getTabOrNull(chrome, tabId);
    if (!tab) fail(MESSAGES.tabClosed);
    const originalGroup = await this.groupExists(tab.groupId);
    const claim = {
      task: taskRecord.task,
      owner: taskRecord.owner,
      into: NO_GROUP,
      groupId: tab.groupId ?? NO_GROUP,
      windowId: tab.windowId,
      look: originalGroup ? { title: originalGroup.title, color: originalGroup.color } : null,
      index: tab.index,
    };
    bridge.claims.set(tabId, claim);

    let windowInfo = null;
    try {
      windowInfo = await chrome.windows.get(tab.windowId);
    } catch {
      windowInfo = null;
    }
    const movable = !tab.pinned && !tab.incognito && windowInfo && windowInfo.type === 'normal' && !windowInfo.incognito;
    if (!movable) return claim;

    await bridge.queue.run(`group:${taskRecord.owner}`, async () => {
      const home = bridge.homes.get(taskRecord.owner);
      const homeGroup = home ? await this.groupExists(home.groupId) : null;
      try {
        if (homeGroup && homeGroup.windowId === tab.windowId) {
          await this.retryingTabEdit(() => chrome.tabs.group({ groupId: homeGroup.id, tabIds: [tabId] }));
          claim.into = homeGroup.id;
        } else {
          const newGroupId = await this.retryingTabEdit(() => chrome.tabs.group({ tabIds: [tabId], createProperties: { windowId: tab.windowId } }));
          await this.retryingTabEdit(() => chrome.tabGroups.update(newGroupId, { title: taskRecord.groupTitle, color: GROUP_COLOR }));
          claim.into = newGroupId;
          if (!homeGroup) bridge.homes.set(taskRecord.owner, { groupId: newGroupId, windowId: tab.windowId });
        }
      } catch {
        // Grouping is cosmetic; the claim stands even if Chrome refuses it.
      }
    });
    return claim;
  }

  // Puts a claimed tab back where it was, unless the user moved it meanwhile.
  async releaseClaim(tabId, claim) {
    const { chrome } = this;
    this.bridge.claims.delete(tabId);
    const tab = await getTabOrNull(chrome, tabId);
    if (!tab) return;
    if (claim.into === NO_GROUP || tab.groupId !== claim.into) return;
    try {
      if (claim.groupId !== NO_GROUP) {
        const originalGroup = await this.groupExists(claim.groupId);
        if (originalGroup) {
          await this.retryingTabEdit(() => chrome.tabs.group({ groupId: claim.groupId, tabIds: [tabId] }));
        } else {
          const recreatedGroupId = await this.retryingTabEdit(() => chrome.tabs.group({ tabIds: [tabId], createProperties: { windowId: tab.windowId } }));
          if (claim.look) await this.retryingTabEdit(() => chrome.tabGroups.update(recreatedGroupId, claim.look));
        }
      } else {
        await this.retryingTabEdit(() => chrome.tabs.ungroup(tabId));
      }
      if (Number.isInteger(claim.index)) await this.retryingTabEdit(() => chrome.tabs.move(tabId, { index: claim.index }));
    } catch {
      // The user may be dragging or the window may be gone; leave the tab be.
    }
  }

  // ---- Opening tabs --------------------------------------------------------

  async pickWorkWindow() {
    const { bridge, chrome } = this;
    let normalWindows = [];
    try {
      normalWindows = (await chrome.windows.getAll({ windowTypes: ['normal'] })).filter((windowInfo) => !windowInfo.incognito && windowInfo.type === 'normal');
    } catch {
      return null;
    }
    const usableWindowIds = new Set(normalWindows.map((windowInfo) => windowInfo.id));
    for (const home of bridge.homes.values()) {
      if (home.groupId !== undefined && usableWindowIds.has(home.windowId) && (await this.groupExists(home.groupId))) return home.windowId;
    }
    try {
      const focusedWindow = await chrome.windows.getLastFocused({ windowTypes: ['normal'] });
      if (focusedWindow && usableWindowIds.has(focusedWindow.id)) return focusedWindow.id;
    } catch {
      // fall through
    }
    for (const home of bridge.homes.values()) {
      if (usableWindowIds.has(home.windowId)) return home.windowId;
    }
    return normalWindows[0]?.id ?? null;
  }

  // Opens an unfocused tab in the owner's group (or a new group in the work
  // window, or a new unfocused window) and records it as owned.
  async openNewTab(taskRecord, url) {
    const { bridge, chrome } = this;
    if (!isAllowedWebURL(url)) fail(MESSAGES.onlyWebPages);
    const openedTab = await bridge.queue.run(`group:${taskRecord.owner}`, async () => {
      bridge.assertTaskRunning(taskRecord.task);
      const home = bridge.homes.get(taskRecord.owner);
      const homeGroup = home ? await this.groupExists(home.groupId) : null;
      if (homeGroup) {
        await this.retryingTabEdit(() => chrome.tabGroups.update(homeGroup.id, { collapsed: false, title: taskRecord.groupTitle }));
        const groupTabs = await chrome.tabs.query({ groupId: homeGroup.id });
        const lastIndex = groupTabs.reduce((highest, groupTab) => Math.max(highest, groupTab.index), -1);
        const createdTab = await this.retryingTabEdit(() => chrome.tabs.create({ url, active: false, windowId: homeGroup.windowId, index: lastIndex + 1 }));
        await this.retryingTabEdit(() => chrome.tabs.group({ groupId: homeGroup.id, tabIds: [createdTab.id] }));
        return createdTab;
      }

      const workWindowId = await this.pickWorkWindow();
      if (workWindowId !== null) {
        const [usersActiveTab] = await chrome.tabs.query({ active: true, windowId: workWindowId });
        let insertIndex;
        if (usersActiveTab) {
          insertIndex = usersActiveTab.index + 1;
          if (usersActiveTab.groupId !== undefined && usersActiveTab.groupId !== NO_GROUP) {
            const usersGroupTabs = await chrome.tabs.query({ groupId: usersActiveTab.groupId });
            insertIndex = usersGroupTabs.reduce((highest, groupTab) => Math.max(highest, groupTab.index), usersActiveTab.index) + 1;
          }
        }
        const createProperties = { url, active: false, windowId: workWindowId };
        if (insertIndex !== undefined) createProperties.index = insertIndex;
        const createdTab = await this.retryingTabEdit(() => chrome.tabs.create(createProperties));
        try {
          const newGroupId = await this.retryingTabEdit(() => chrome.tabs.group({ tabIds: [createdTab.id], createProperties: { windowId: workWindowId } }));
          await this.retryingTabEdit(() => chrome.tabGroups.update(newGroupId, { title: taskRecord.groupTitle, color: GROUP_COLOR }));
          bridge.homes.set(taskRecord.owner, { groupId: newGroupId, windowId: workWindowId });
        } catch {
          bridge.homes.set(taskRecord.owner, { windowId: workWindowId });
        }
        return createdTab;
      }

      return bridge.queue.run('window', async () => {
        const secondChanceWindowId = await this.pickWorkWindow();
        if (secondChanceWindowId !== null) {
          return this.retryingTabEdit(() => chrome.tabs.create({ url, active: false, windowId: secondChanceWindowId }));
        }
        const createdWindow = await chrome.windows.create({ url, focused: false, type: 'normal' });
        const createdTab = createdWindow?.tabs?.[0];
        if (!createdTab) fail(MESSAGES.windowWithoutTab);
        bridge.homes.set(taskRecord.owner, { windowId: createdWindow.id });
        return createdTab;
      });
    });
    bridge.ownedTabs.set(openedTab.id, taskRecord.owner);
    taskRecord.lastTabId = openedTab.id;
    await bridge.persist();
    return openedTab;
  }

  // ---- Keeps, close, end-of-turn tidy ------------------------------------

  keepTab(taskRecord, tabId, why) {
    const { bridge } = this;
    if (why !== 'result' && why !== 'waiting') fail(MESSAGES.keepNeedsWhy);
    if (bridge.claims.get(tabId)?.owner === taskRecord.owner && bridge.ownedTabs.get(tabId) !== taskRecord.owner) {
      return { kept: true, tabId, note: MESSAGES.keepUsersTab };
    }
    if (bridge.ownedTabs.get(tabId) !== taskRecord.owner) fail(MESSAGES.keepOnlyOwnTabs);
    bridge.keptTabs.set(tabId, { owner: taskRecord.owner, why, at: bridge.clock.now() });
    return { kept: true, tabId, why };
  }

  clearKeepsOfOwner(owner) {
    for (const [tabId, keep] of this.bridge.keptTabs) {
      if (keep.owner === owner) this.bridge.keptTabs.delete(tabId);
    }
  }

  async closeOwnedTab(taskRecord, tabId) {
    const { bridge, chrome } = this;
    if (bridge.ownedTabs.get(tabId) !== taskRecord.owner) fail(MESSAGES.closeOnlyOwnTabs);
    // Detach first so Chrome does not report the close as the user cancelling.
    await bridge.detachTab(tabId, { removePresence: false });
    bridge.ownedTabs.delete(tabId);
    bridge.keptTabs.delete(tabId);
    try {
      await this.retryingTabEdit(() => chrome.tabs.remove(tabId));
    } catch (error) {
      if (!/no tab with id/i.test(messageOf(error))) throw error;
    }
    await bridge.persist();
    return { closed: true, tabId };
  }

  // Closes the owner's unkept tabs. The tab the user is looking at, and a tab
  // the user dragged out of the owner's group, are handed to the user instead.
  async closeUnkeptTabsOfOwner(owner) {
    const { bridge, chrome } = this;
    const closedTabIds = [];
    const usersTabId = await this.usersCurrentTabId();
    const home = bridge.homes.get(owner);
    for (const [tabId, tabOwner] of [...bridge.ownedTabs]) {
      if (tabOwner !== owner || bridge.keptTabs.has(tabId)) continue;
      const tab = await getTabOrNull(chrome, tabId);
      if (!tab) {
        bridge.ownedTabs.delete(tabId);
        continue;
      }
      const draggedOutOfGroup = home?.groupId !== undefined && home.groupId !== NO_GROUP && tab.groupId !== home.groupId;
      if (tabId === usersTabId || draggedOutOfGroup) {
        bridge.ownedTabs.delete(tabId);
        continue;
      }
      await bridge.detachTab(tabId, { removePresence: false });
      bridge.ownedTabs.delete(tabId);
      try {
        await this.retryingTabEdit(() => chrome.tabs.remove(tabId));
        closedTabIds.push(tabId);
      } catch {
        // Already gone.
      }
    }
    return closedTabIds;
  }

  // Collapses a group unless the user's active tab is inside it.
  async foldGroup(groupId) {
    const { chrome } = this;
    const group = await this.groupExists(groupId);
    if (!group) return;
    const usersTabId = await this.usersCurrentTabId();
    if (usersTabId !== undefined) {
      const usersTab = await getTabOrNull(chrome, usersTabId);
      if (usersTab && usersTab.groupId === groupId) return;
    }
    try {
      await this.retryingTabEdit(() => chrome.tabGroups.update(groupId, { collapsed: true }));
    } catch {
      // Cosmetic.
    }
  }

  // ---- Show (the app's "Open page" button) ---------------------------------

  async showTabForOwner(owner, url) {
    const { bridge, chrome } = this;
    const candidateTabIds = [];
    const keepsOfOwner = [...bridge.keptTabs].filter(([, keep]) => keep.owner === owner).sort((left, right) => right[1].at - left[1].at);
    for (const [tabId, keep] of keepsOfOwner) if (keep.why === 'waiting') candidateTabIds.push(tabId);
    for (const [tabId, keep] of keepsOfOwner) if (keep.why === 'result') candidateTabIds.push(tabId);
    const ownedOfOwner = [...bridge.ownedTabs].filter(([, tabOwner]) => tabOwner === owner).map(([tabId]) => tabId).reverse();
    candidateTabIds.push(...ownedOfOwner);
    for (const [tabId, claim] of bridge.claims) if (claim.owner === owner) candidateTabIds.push(tabId);

    for (const tabId of candidateTabIds) {
      const tab = await getTabOrNull(chrome, tabId);
      if (tab && !tab.incognito) return this.bringForward(tab);
    }
    if (typeof url === 'string' && isAllowedWebURL(url)) {
      const allTabs = await chrome.tabs.query({});
      const matchingTab = allTabs.find((tab) => !tab.incognito && isAllowedWebURL(tab.url) && urlKeepsEveryPartOf(tab.url, url));
      if (matchingTab) return this.bringForward(matchingTab);
    }
    return { shown: false };
  }

  async bringForward(tab) {
    const { chrome } = this;
    if (tab.groupId !== undefined && tab.groupId !== NO_GROUP) {
      try {
        await chrome.tabGroups.update(tab.groupId, { collapsed: false });
      } catch {
        // Cosmetic.
      }
    }
    await chrome.tabs.update(tab.id, { active: true });
    try {
      await chrome.windows.update(tab.windowId, { focused: true });
    } catch {
      // The window may be minimised on another Space; the tab is active anyway.
    }
    return { shown: true, tabId: tab.id };
  }
}
