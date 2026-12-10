// Attaching to a tab and talking CDP to it safely: the attach path, the
// command wrapper that re-checks the turn and the page before every call,
// load / quiet / settle waits, refs, and the isolated world.

import { LIMITS, ISOLATED_WORLD_NAME } from './limits.js';
import { MESSAGES, BrowserOperationError, fail, messageOf } from './messages.js';
import { isAllowedWebURL } from './textRules.js';
import { withTimeout } from './clock.js';
import { quietProbeInPage, expressionCalling } from './pageFunctions.js';

export function createTabState(tabId, task, epoch) {
  return {
    tabId,
    task,
    epoch,
    refs: new Map(), // ref → { backendNodeId, epoch }
    refIds: new Map(), // backendNodeId → ref, so a node keeps its ref within one document
    navigatedRefs: new Set(), // refs retired by the last navigation (clearer batch error)
    observedEpoch: null, // epoch of the last full snapshot (allows Enter/Backspace/Delete)
    screenshotEpoch: null, // epoch of the last screenshot (allows click_at & co.)
    dialog: null, // { type, message } while a JS dialog blocks the page
    dialogListeners: new Set(),
    fileChooserListeners: new Set(),
    mainFrameId: null,
    isolatedWorld: null, // { epoch, contextId }
    networkEnabled: false,
    savingRequests: new Map(), // requestId → startedAt, for non-GET XHR/fetch
    targetClosedDrops: 0,
  };
}

// Translates Chrome's CDP / tabs errors into the messages the app classifies.
export function translateChromeError(error) {
  if (error instanceof BrowserOperationError) return error;
  const rawMessage = messageOf(error);
  if (/no tab with (given )?id|tab not found|no target with given id/i.test(rawMessage)) return new BrowserOperationError(MESSAGES.tabClosed);
  if (/detached while handling|debugger is not attached|not attached to the tab/i.test(rawMessage)) return new BrowserOperationError(MESSAGES.chromeDetached);
  if (/chrome-extension:\/\//i.test(rawMessage)) return new BrowserOperationError(MESSAGES.otherExtensionFrame);
  return error instanceof Error ? error : new Error(rawMessage);
}

export async function getTabOrNull(chrome, tabId) {
  try {
    return await chrome.tabs.get(tabId);
  } catch {
    return null;
  }
}

// The command wrapper. Before each call it checks that the turn still runs,
// that we are still attached with the same state, that (for inputs) the page
// has not navigated since the caller looked, and that no navigation is pending.
export async function sendPageCommand(bridge, tabState, method, params = {}, { expectedEpoch } = {}) {
  bridge.assertTaskRunning(tabState.task);
  if (bridge.attachedTabs.get(tabState.tabId) !== tabState) fail(MESSAGES.chromeDetached);
  if (expectedEpoch !== undefined && expectedEpoch !== tabState.epoch) fail(MESSAGES.navigating);
  const tab = await getTabOrNull(bridge.chrome, tabState.tabId);
  if (!tab) fail(MESSAGES.tabClosed);
  if (tab.pendingUrl) {
    if (!isAllowedWebURL(tab.pendingUrl)) fail(MESSAGES.onlyWebPages);
    fail(MESSAGES.navigating);
  }
  if (!isAllowedWebURL(tab.url)) fail(MESSAGES.onlyWebPages);
  try {
    return await bridge.chrome.debugger.sendCommand({ tabId: tabState.tabId }, method, params);
  } catch (error) {
    throw translateChromeError(error);
  }
}

// Input events never return while a JS dialog blocks the page, so each one
// races against a dialog opening. Inputs also mark the turn as the likely
// source of any download the page starts next.
export async function sendInputCommand(bridge, tabState, method, params, expectedEpoch) {
  bridge.recordInput(tabState.task);
  if (tabState.dialog) return { dialogOpened: true };
  let removeDialogListener = () => {};
  const dialogOpened = new Promise((resolve) => {
    const listener = () => resolve({ dialogOpened: true });
    tabState.dialogListeners.add(listener);
    removeDialogListener = () => tabState.dialogListeners.delete(listener);
  });
  try {
    return await Promise.race([sendPageCommand(bridge, tabState, method, params, { expectedEpoch }), dialogOpened]);
  } finally {
    removeDialogListener();
  }
}

// Waits until the tab has finished loading, at most 8 s or until the deadline.
// A redirect to a non-web scheme fails at once.
export async function waitForTabLoad(bridge, tabId, deadline) {
  const { clock } = bridge;
  const giveUpAt = Math.min(clock.now() + LIMITS.pageLoadWaitMs, deadline ?? Infinity);
  for (;;) {
    const tab = await getTabOrNull(bridge.chrome, tabId);
    if (!tab) fail(MESSAGES.tabClosed);
    if (tab.pendingUrl && !isAllowedWebURL(tab.pendingUrl)) fail(MESSAGES.onlyWebPages);
    if (tab.status === 'complete' && !tab.pendingUrl) return { loaded: true, tab };
    if (clock.now() >= giveUpAt) return { loaded: false, tab };
    await clock.sleep(LIMITS.loadPollIntervalMs);
  }
}

// Reads race against our own timer so a frozen background tab cannot hang a call.
export function withinReadLimit(bridge, workPromise, milliseconds) {
  return withTimeout(bridge.clock, workPromise, milliseconds, MESSAGES.didNotRespond);
}

export async function evaluateInPage(bridge, tabState, expression, { contextId, awaitPromise = false, userGesture = false, timeoutMs = LIMITS.observeMs } = {}) {
  const evaluateParams = { expression, returnByValue: true, awaitPromise, userGesture };
  if (contextId !== undefined) evaluateParams.contextId = contextId;
  const response = await withinReadLimit(bridge, sendPageCommand(bridge, tabState, 'Runtime.evaluate', evaluateParams), timeoutMs);
  if (response?.exceptionDetails) {
    const description = response.exceptionDetails.exception?.description ?? response.exceptionDetails.text ?? 'unknown error';
    const pageError = new Error(description);
    pageError.pageException = true;
    throw pageError;
  }
  return response?.result?.value;
}

export async function callFunctionOnObject(bridge, tabState, objectId, pageFunction, functionArguments = [], { returnByValue = true, timeoutMs = LIMITS.observeMs } = {}) {
  const response = await withinReadLimit(
    bridge,
    sendPageCommand(bridge, tabState, 'Runtime.callFunctionOn', {
      objectId,
      functionDeclaration: pageFunction.toString(),
      arguments: functionArguments.map((value) => ({ value })),
      returnByValue,
      awaitPromise: true,
    }),
    timeoutMs,
  );
  if (response?.exceptionDetails) {
    fail(MESSAGES.elementActionFailed(response.exceptionDetails.exception?.description ?? response.exceptionDetails.text ?? 'the page threw'));
  }
  return returnByValue ? response?.result?.value : response?.result;
}

// Brings a background tab's page back to life enough to read it.
export async function wakeTab(bridge, tabState) {
  const bestEffort = async (method, params) => {
    try {
      await sendPageCommand(bridge, tabState, method, params);
    } catch (error) {
      if (error instanceof BrowserOperationError && /browser access stopped/i.test(error.message)) throw error;
    }
  };
  await bestEffort('Page.setWebLifecycleState', { state: 'active' });
  if (!tabState.networkEnabled) {
    tabState.networkEnabled = true;
    await bestEffort('Network.enable', { maxPostDataSize: 0 });
  }
  await bestEffort('Emulation.setFocusEmulationEnabled', { enabled: true });
}

// Waits until the DOM has had no mutations for idleMs, giving up after capMs.
// Best effort: a page that is navigating or not answering just ends the wait.
export async function waitForQuietDom(bridge, tabState, idleMs, capMs) {
  const { clock } = bridge;
  const giveUpAt = clock.now() + capMs;
  const quietExpression = expressionCalling(quietProbeInPage);
  while (clock.now() < giveUpAt) {
    let probe;
    try {
      probe = await withinReadLimit(bridge, evaluateInPage(bridge, tabState, quietExpression), Math.max(1, giveUpAt - clock.now()));
    } catch (error) {
      if (error instanceof BrowserOperationError && /browser access stopped/i.test(error.message)) throw error;
      return false;
    }
    if (probe && probe.idleMs >= idleMs) return true;
    await clock.sleep(Math.min(50, Math.max(1, giveUpAt - clock.now())));
  }
  return false;
}

// Waits for non-GET XHR/fetch requests started around the input to finish.
async function waitForSavingRequests(bridge, tabState, inputAt) {
  const { clock } = bridge;
  for (;;) {
    const relevantStarts = [];
    for (const startedAt of tabState.savingRequests.values()) {
      if (startedAt >= inputAt && startedAt <= inputAt + LIMITS.savingRequestWaitMs) relevantStarts.push(startedAt);
    }
    if (relevantStarts.length === 0) return false;
    const waitUntil = Math.max(...relevantStarts) + LIMITS.savingRequestWaitMs;
    if (clock.now() >= waitUntil) return true;
    await clock.sleep(Math.min(100, waitUntil - clock.now()));
  }
}

// After an action: give the page a moment, wait for load and a quiet DOM,
// then report what happened (navigation, still loading, a dialog, a save in flight).
export async function settleAfterAction(bridge, tabState, { epochBeforeAction, inputAt, deadline }) {
  const { clock } = bridge;
  await clock.sleep(LIMITS.settleInitialDelayMs);
  let loadState = await waitForTabLoad(bridge, tabState.tabId, deadline);
  const navigated = tabState.epoch !== epochBeforeAction;
  if (!tabState.dialog && bridge.attachedTabs.get(tabState.tabId) === tabState) {
    await waitForQuietDom(bridge, tabState, LIMITS.quietIdleMs, navigated ? LIMITS.quietCapAfterNavigationMs : LIMITS.quietCapMs);
    loadState = await waitForTabLoad(bridge, tabState.tabId, deadline);
  }
  const settleReport = {};
  if (tabState.epoch !== epochBeforeAction) {
    settleReport.navigated = true;
    settleReport.url = loadState.tab.url;
  }
  if (!loadState.loaded) settleReport.loading = true;
  if (tabState.dialog) settleReport.dialog = { ...tabState.dialog };
  if (inputAt !== undefined && (await waitForSavingRequests(bridge, tabState, inputAt))) {
    settleReport.pending = 'The page was still saving when this step ended. Check that it finished before going on.';
  }
  return settleReport;
}

// Retires every ref of the tab: a new document (or SPA route) means new refs.
export function invalidateTabState(bridge, tabState) {
  for (const retiredRef of tabState.refs.keys()) tabState.navigatedRefs.add(retiredRef);
  tabState.refs.clear();
  tabState.refIds.clear();
  tabState.epoch = bridge.newIdentifier();
  tabState.observedEpoch = null;
  tabState.screenshotEpoch = null;
  tabState.isolatedWorld = null;
}

// ref → a Runtime object id for the element, or the right error.
export async function resolveReferenceToObject(bridge, tabState, ref, { treatRetiredAsChangedPage = false } = {}) {
  const target = typeof ref === 'string' ? tabState.refs.get(ref) : undefined;
  if (!target || target.epoch !== tabState.epoch) {
    if (treatRetiredAsChangedPage && typeof ref === 'string' && tabState.navigatedRefs.has(ref)) fail(MESSAGES.referenceRetiredInBatch);
    fail(MESSAGES.staleReference);
  }
  let response;
  try {
    response = await sendPageCommand(bridge, tabState, 'DOM.resolveNode', { backendNodeId: target.backendNodeId });
  } catch (error) {
    if (error instanceof BrowserOperationError) throw error;
    fail(MESSAGES.elementDisappeared);
  }
  if (!response?.object?.objectId) fail(MESSAGES.elementDisappeared);
  return response.object.objectId;
}

// The isolated world is made once per epoch. Page scripts cannot see into it.
export async function ensureIsolatedWorld(bridge, tabState) {
  if (tabState.isolatedWorld && tabState.isolatedWorld.epoch === tabState.epoch) return tabState.isolatedWorld.contextId;
  const epochAtStart = tabState.epoch;
  const frameTreeResponse = await sendPageCommand(bridge, tabState, 'Page.getFrameTree');
  const mainFrameId = frameTreeResponse?.frameTree?.frame?.id;
  if (!mainFrameId) fail(MESSAGES.didNotRespond);
  tabState.mainFrameId = mainFrameId;
  const worldResponse = await sendPageCommand(bridge, tabState, 'Page.createIsolatedWorld', {
    frameId: mainFrameId,
    worldName: ISOLATED_WORLD_NAME,
    grantUniversalAccess: false,
  });
  if (tabState.epoch === epochAtStart) tabState.isolatedWorld = { epoch: epochAtStart, contextId: worldResponse.executionContextId };
  return worldResponse.executionContextId;
}

// The attach path every page operation goes through: web URL only, no
// incognito, not another running job's tab, loaded, then debugger attached.
export async function attachToTab(bridge, taskRecord, tabId, { looksOnly, deadline }) {
  const { chrome } = bridge;
  if (!Number.isInteger(tabId)) fail(MESSAGES.tabIdRequired);
  const tab = await getTabOrNull(chrome, tabId);
  if (!tab) fail(MESSAGES.tabClosed);
  if (!isAllowedWebURL(tab.pendingUrl ?? tab.url)) fail(MESSAGES.onlyWebPages);
  if (tab.incognito) fail(MESSAGES.privateBrowsing);
  bridge.tabPolicy.assertNotHeldByOtherJob(taskRecord, tabId);

  const loadState = await waitForTabLoad(bridge, tabId, deadline);
  bridge.assertTaskRunning(taskRecord.task);
  if (!loadState.loaded) fail(MESSAGES.stillLoading);

  let tabState = bridge.attachedTabs.get(tabId);
  if (!tabState) {
    try {
      await chrome.debugger.attach({ tabId }, '1.3');
    } catch (error) {
      const rawMessage = messageOf(error);
      // We may already be attached (for example after a worker restart lost our map).
      if (!/already attached/i.test(rawMessage)) throw translateChromeError(error);
    }
    bridge.assertTaskRunning(taskRecord.task);
    tabState = createTabState(tabId, taskRecord.task, bridge.newIdentifier());
    bridge.attachedTabs.set(tabId, tabState);
    await sendPageCommand(bridge, tabState, 'Page.enable');
  } else {
    tabState.task = taskRecord.task;
  }
  await wakeTab(bridge, tabState);
  await bridge.tabPolicy.holdTab(taskRecord, tabId, looksOnly);
  taskRecord.lastTabId = tabId;
  return tabState;
}
