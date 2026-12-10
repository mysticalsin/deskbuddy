// Test doubles: a virtual clock and a scriptable fake `chrome`.
//
// Virtual clock: timers fire in time order, one per macrotask, only after all
// pending microtasks have run. So code that waits on clock.sleep() runs in
// virtual time, and anything that resolves immediately (every fake Chrome
// call) always wins a race against a timer, as it would in a real browser.

import { BrowserBridge } from '../src/bridge.js';

export function createVirtualClock(startAt = 1_000_000) {
  let currentTime = startAt;
  let timerSequence = 0;
  let pumpScheduled = false;
  const pendingTimers = [];

  function schedulePump() {
    if (pumpScheduled || pendingTimers.length === 0) return;
    pumpScheduled = true;
    setTimeout(pumpOneTimer, 0);
  }
  function pumpOneTimer() {
    pumpScheduled = false;
    if (pendingTimers.length === 0) return;
    pendingTimers.sort((left, right) => left.at - right.at || left.sequence - right.sequence);
    const nextTimer = pendingTimers.shift();
    currentTime = Math.max(currentTime, nextTimer.at);
    nextTimer.callback();
    schedulePump();
  }
  function setTimer(callback, milliseconds) {
    const timer = { at: currentTime + Math.max(0, milliseconds), sequence: timerSequence++, callback };
    pendingTimers.push(timer);
    schedulePump();
    return () => {
      const timerIndex = pendingTimers.indexOf(timer);
      if (timerIndex >= 0) pendingTimers.splice(timerIndex, 1);
    };
  }
  return {
    now: () => currentTime,
    setTimer,
    sleep: (milliseconds) => new Promise((resolve) => setTimer(resolve, milliseconds)),
    advance: (milliseconds) => {
      currentTime += milliseconds;
    },
  };
}

function createEvent() {
  const listeners = new Set();
  return {
    addListener: (listener) => listeners.add(listener),
    removeListener: (listener) => listeners.delete(listener),
    hasListener: (listener) => listeners.has(listener),
    emit: (...eventArguments) => [...listeners].map((listener) => listener(...eventArguments)),
    listeners,
  };
}

function createStorageArea() {
  const values = new Map();
  return {
    values,
    async get(keys) {
      const keyList = keys === undefined || keys === null ? [...values.keys()] : Array.isArray(keys) ? keys : [keys];
      const result = {};
      for (const key of keyList) if (values.has(key)) result[key] = structuredClone(values.get(key));
      return result;
    },
    async set(items) {
      for (const [key, value] of Object.entries(items)) values.set(key, structuredClone(value));
    },
    async remove(keys) {
      for (const key of Array.isArray(keys) ? keys : [keys]) values.delete(key);
    },
  };
}

// Minimal stand-ins so page functions that use the native value setter run in tests.
export class FakeInputElement {
  constructor({ tagName = 'INPUT', type = '', autocomplete = '', value = '', retainsValue = true, options } = {}) {
    this.tagName = tagName;
    this.attributes = { type, autocomplete };
    this.type = type || 'text';
    this.storedValue = value;
    this.retainsValue = retainsValue;
    this.nodeType = 1;
    this.isConnected = true;
    this.disabled = false;
    this.readOnly = false;
    this.isContentEditable = false;
    this.dispatchedEvents = [];
    this.options = options;
    this.focused = false;
  }
  get value() {
    return this.storedValue;
  }
  set value(newValue) {
    if (this.retainsValue) this.storedValue = String(newValue);
  }
  getAttribute(name) {
    return this.attributes[name] ?? null;
  }
  focus() {
    this.focused = true;
  }
  dispatchEvent(event) {
    this.dispatchedEvents.push(event.type);
    return true;
  }
}

export function installFakeDomGlobals() {
  globalThis.HTMLInputElement ??= FakeInputElement;
  globalThis.HTMLTextAreaElement ??= FakeInputElement;
}

// Builds Accessibility.getFullAXTree nodes from a compact description.
// Each entry: { role, name?, backendId?, props?: {checked: true…}, children?: [...], ignored? }
export function buildAXTree(rootDescription) {
  const nodes = [];
  let nodeCounter = 0;
  function visit(description, parentId) {
    const nodeId = String(++nodeCounter);
    const axNode = {
      nodeId,
      ignored: description.ignored === true,
      role: { type: 'role', value: description.role },
      name: { type: 'computedString', value: description.name ?? '' },
      properties: Object.entries(description.props ?? {}).map(([propertyName, value]) => ({ name: propertyName, value: { type: 'boolean', value } })),
      childIds: [],
      backendDOMNodeId: description.backendId,
    };
    if (parentId) axNode.parentId = parentId;
    nodes.push(axNode);
    for (const child of description.children ?? []) axNode.childIds.push(visit(child, nodeId));
    return nodeId;
  }
  visit(rootDescription, null);
  return nodes;
}

export function createFakeChrome({ clock }) {
  const fake = {
    tabsById: new Map(),
    windowsById: new Map(),
    groupsById: new Map(),
    pagesByTab: new Map(), // tabId → page model (see addTab)
    cdpLog: [],
    cdpOverrides: {}, // method → (params, tabId) => result
    attachedTabIds: new Set(),
    downloadsById: new Map(),
    nativePorts: [],
    reloadCount: 0,
    nextTabId: 100,
    nextGroupId: 500,
    nextWindowId: 2,
    nextDownloadId: 1,
    focusedWindowId: 1,
  };
  fake.windowsById.set(1, { id: 1, type: 'normal', incognito: false, focused: true });

  const tabsEvents = { onUpdated: createEvent(), onRemoved: createEvent() };

  function requireTab(tabId) {
    const tab = fake.tabsById.get(tabId);
    if (!tab) throw new Error(`No tab with id: ${tabId}.`);
    return tab;
  }
  function tabsInWindow(windowId) {
    return [...fake.tabsById.values()].filter((tab) => tab.windowId === windowId).sort((left, right) => left.index - right.index);
  }
  function reindexWindow(windowId) {
    tabsInWindow(windowId).forEach((tab, position) => {
      tab.index = position;
    });
  }

  fake.addTab = ({ url = 'https://example.com/', title = 'Example', windowId = 1, active = false, incognito = false, status = 'complete', groupId = -1, page = {} } = {}) => {
    const tabId = fake.nextTabId++;
    const index = tabsInWindow(windowId).length;
    if (active) for (const tab of tabsInWindow(windowId)) tab.active = false;
    const tab = { id: tabId, url, title, windowId, index, active, incognito, status, groupId, pinned: false };
    fake.tabsById.set(tabId, tab);
    fake.pagesByTab.set(tabId, {
      axNodes: page.axNodes ?? buildAXTree({ role: 'RootWebArea', name: title, backendId: 1, children: [{ role: 'button', name: 'Go', backendId: 2 }] }),
      quadsByBackendId: page.quadsByBackendId ?? {},
      elementsByBackendId: page.elementsByBackendId ?? {},
      bodyText: page.bodyText ?? '',
      viewport: page.viewport ?? { pageX: 0, pageY: 0, clientWidth: 1000, clientHeight: 800 },
      pageFunctionHandlers: page.pageFunctionHandlers ?? {},
      onInput: page.onInput,
    });
    return tab;
  };

  fake.addWindow = ({ incognito = false, type = 'normal' } = {}) => {
    const windowId = fake.nextWindowId++;
    fake.windowsById.set(windowId, { id: windowId, type, incognito, focused: false });
    return windowId;
  };

  function pageFunctionNameOf(source) {
    const nameMatch = /function\s+([A-Za-z0-9_]+)\s*\(/.exec(source);
    return nameMatch ? nameMatch[1] : null;
  }

  // Default behaviour of the page-side functions, overridable per page.
  function runPageFunction(tabId, functionName, element, functionArguments, source) {
    const page = fake.pagesByTab.get(tabId);
    const override = page.pageFunctionHandlers[functionName];
    if (override) return override(element, ...functionArguments);
    switch (functionName) {
      case 'quietProbeInPage':
        return { idleMs: 5000, ready: true };
      case 'overlayProbeInPage':
        return [];
      case 'presenceInPage':
        return true;
      case 'textPresentInPage':
        return page.bodyText.toLowerCase().includes(functionArguments[0]);
      case 'clickTargetInPage':
        return element?.clickTarget ?? { x: 60, y: 25 };
      case 'viewportSizeInPage':
        return { width: 1000, height: 800 };
      case 'focusedEditableInPage':
        return page.focused ?? { kind: 'none' };
      case 'fillFieldInPage':
      case 'fileTargetInPage':
      case 'linkURLInPage': {
        // Run the real page function against the fake element.
        const pageFunction = new Function(`return (${source})`)();
        return pageFunction.apply(element, functionArguments);
      }
      default:
        return undefined;
    }
  }

  function parseCalledExpression(expression) {
    const functionName = pageFunctionNameOf(expression);
    const argumentsMatch = /\}\)\((.*)\)$/s.exec(expression);
    let functionArguments = [];
    if (argumentsMatch && argumentsMatch[1].trim() !== '') {
      try {
        functionArguments = JSON.parse(`[${argumentsMatch[1]}]`);
      } catch {
        functionArguments = [];
      }
    }
    return { functionName, functionArguments };
  }

  function defaultCdp(tabId, method, params) {
    const page = fake.pagesByTab.get(tabId);
    switch (method) {
      case 'Accessibility.getFullAXTree':
        return { nodes: page.axNodes };
      case 'Page.getLayoutMetrics':
        return { cssLayoutViewport: page.viewport };
      case 'DOM.getContentQuads': {
        const quads = page.quadsByBackendId[params.backendNodeId];
        if (quads === null) throw new Error('Could not compute content quads.');
        return { quads: quads ?? [[10, 10, 110, 10, 110, 40, 10, 40]] };
      }
      case 'DOM.resolveNode': {
        const known = page.axNodes.some((axNode) => axNode.backendDOMNodeId === params.backendNodeId) || page.elementsByBackendId[params.backendNodeId];
        if (!known) throw new Error('No node with given id found');
        return { object: { objectId: `object-${params.backendNodeId}` } };
      }
      case 'DOM.describeNode': {
        const backendNodeId = Number(String(params.objectId).replace('object-', ''));
        return { node: { backendNodeId } };
      }
      case 'Page.getFrameTree':
        return { frameTree: { frame: { id: 'main-frame' } } };
      case 'Page.createIsolatedWorld':
        return { executionContextId: 77 };
      case 'Page.captureScreenshot':
        return { data: 'aGVsbG8=' };
      case 'Runtime.evaluate': {
        const { functionName, functionArguments } = parseCalledExpression(params.expression);
        if (!functionName) return { result: { value: undefined } };
        return { result: { value: runPageFunction(tabId, functionName, null, functionArguments, params.expression) } };
      }
      case 'Runtime.callFunctionOn': {
        const backendNodeId = Number(String(params.objectId).replace('object-', ''));
        const element = page.elementsByBackendId[backendNodeId] ?? null;
        const functionName = pageFunctionNameOf(params.functionDeclaration);
        const functionArguments = (params.arguments ?? []).map((argument) => argument.value);
        const value = runPageFunction(tabId, functionName, element, functionArguments, params.functionDeclaration);
        if (params.returnByValue === false) return { result: value && typeof value === 'object' && value.objectId ? value : { objectId: undefined } };
        return { result: { value } };
      }
      case 'Input.dispatchMouseEvent':
      case 'Input.dispatchKeyEvent':
      case 'Input.insertText':
        if (page.onInput) page.onInput(method, params, tabId);
        return {};
      default:
        return {};
    }
  }

  const chrome = {
    runtime: {
      id: 'deskbuddy-test-extension',
      lastError: undefined,
      getURL: (path) => `chrome-extension://deskbuddy-test-extension/${path}`,
      connectNative(hostName) {
        const port = {
          name: hostName,
          posted: [],
          onMessage: createEvent(),
          onDisconnect: createEvent(),
          postMessage(message) {
            port.posted.push(structuredClone(message));
          },
          disconnect() {},
        };
        fake.nativePorts.push(port);
        return port;
      },
      reload() {
        fake.reloadCount += 1;
      },
      onMessage: createEvent(),
      onStartup: createEvent(),
      onInstalled: createEvent(),
      onUpdateAvailable: createEvent(),
    },
    storage: { local: createStorageArea(), session: createStorageArea(), onChanged: createEvent() },
    tabs: {
      ...tabsEvents,
      async get(tabId) {
        return { ...requireTab(tabId) };
      },
      async query(queryInfo = {}) {
        let matchingTabs = [...fake.tabsById.values()];
        if (queryInfo.active !== undefined) matchingTabs = matchingTabs.filter((tab) => tab.active === queryInfo.active);
        if (queryInfo.lastFocusedWindow) matchingTabs = matchingTabs.filter((tab) => tab.windowId === fake.focusedWindowId);
        if (queryInfo.windowId !== undefined) matchingTabs = matchingTabs.filter((tab) => tab.windowId === queryInfo.windowId);
        if (queryInfo.groupId !== undefined) matchingTabs = matchingTabs.filter((tab) => tab.groupId === queryInfo.groupId);
        return matchingTabs.map((tab) => ({ ...tab }));
      },
      async create({ url, active = false, windowId = fake.focusedWindowId, index }) {
        const createdTab = fake.addTab({ url, title: 'New page', windowId, active });
        if (index !== undefined) {
          const ordered = tabsInWindow(windowId).filter((tab) => tab.id !== createdTab.id);
          ordered.splice(index, 0, createdTab);
          ordered.forEach((tab, position) => {
            tab.index = position;
          });
        }
        return { ...createdTab };
      },
      async update(tabId, updateProperties) {
        const tab = requireTab(tabId);
        if (updateProperties.url !== undefined) tab.url = updateProperties.url;
        if (updateProperties.active) {
          for (const other of tabsInWindow(tab.windowId)) other.active = false;
          tab.active = true;
        }
        return { ...tab };
      },
      async remove(tabId) {
        const tab = requireTab(tabId);
        fake.tabsById.delete(tabId);
        reindexWindow(tab.windowId);
        tabsEvents.onRemoved.emit(tabId, { windowId: tab.windowId });
      },
      async group({ groupId, tabIds, createProperties }) {
        let targetGroupId = groupId;
        if (targetGroupId === undefined) {
          targetGroupId = fake.nextGroupId++;
          const windowId = createProperties?.windowId ?? requireTab(tabIds[0]).windowId;
          fake.groupsById.set(targetGroupId, { id: targetGroupId, title: '', color: 'grey', collapsed: false, windowId });
        } else if (!fake.groupsById.has(targetGroupId)) {
          throw new Error(`No group with id: ${targetGroupId}.`);
        }
        for (const tabId of tabIds) requireTab(tabId).groupId = targetGroupId;
        return targetGroupId;
      },
      async ungroup(tabIds) {
        for (const tabId of Array.isArray(tabIds) ? tabIds : [tabIds]) requireTab(tabId).groupId = -1;
      },
      async move(tabId, { index }) {
        const tab = requireTab(tabId);
        const ordered = tabsInWindow(tab.windowId).filter((other) => other.id !== tabId);
        ordered.splice(index, 0, tab);
        ordered.forEach((other, position) => {
          other.index = position;
        });
        return { ...tab };
      },
      async goBack(tabId) {
        const tab = requireTab(tabId);
        if (!tab.history || tab.history.length === 0) throw new Error('Cannot find a next page in history.');
        tab.url = tab.history.pop();
      },
    },
    tabGroups: {
      async get(groupId) {
        const group = fake.groupsById.get(groupId);
        if (!group) throw new Error(`No group with id: ${groupId}.`);
        return { ...group };
      },
      async update(groupId, updateProperties) {
        const group = fake.groupsById.get(groupId);
        if (!group) throw new Error(`No group with id: ${groupId}.`);
        Object.assign(group, updateProperties);
        return { ...group };
      },
    },
    windows: {
      async get(windowId) {
        const windowInfo = fake.windowsById.get(windowId);
        if (!windowInfo) throw new Error(`No window with id: ${windowId}.`);
        return { ...windowInfo };
      },
      async getAll() {
        return [...fake.windowsById.values()].map((windowInfo) => ({ ...windowInfo }));
      },
      async getLastFocused() {
        return { ...fake.windowsById.get(fake.focusedWindowId) };
      },
      async create({ url }) {
        const windowId = fake.addWindow();
        const createdTab = fake.addTab({ url, windowId, active: true });
        return { id: windowId, tabs: [{ ...createdTab }] };
      },
      async update(windowId) {
        fake.focusedWindowId = windowId;
        return { ...fake.windowsById.get(windowId) };
      },
    },
    debugger: {
      onEvent: createEvent(),
      onDetach: createEvent(),
      async attach({ tabId }) {
        requireTab(tabId);
        if (fake.attachedTabIds.has(tabId)) throw new Error(`Another debugger is already attached to the tab with id: ${tabId}.`);
        fake.attachedTabIds.add(tabId);
      },
      async detach({ tabId }) {
        if (!fake.attachedTabIds.has(tabId)) throw new Error(`Debugger is not attached to the tab with id: ${tabId}.`);
        fake.attachedTabIds.delete(tabId);
      },
      async sendCommand({ tabId }, method, params = {}) {
        if (!fake.attachedTabIds.has(tabId)) throw new Error(`Debugger is not attached to the tab with id: ${tabId}.`);
        fake.cdpLog.push({ tabId, method, params });
        const override = fake.cdpOverrides[method];
        if (override) {
          const overrideResult = override(params, tabId);
          if (overrideResult !== undefined) return overrideResult;
        }
        return defaultCdp(tabId, method, params);
      },
    },
    downloads: {
      onCreated: createEvent(),
      onDeterminingFilename: createEvent(),
      async download({ url }) {
        const downloadId = fake.nextDownloadId++;
        fake.downloadsById.set(downloadId, { id: downloadId, url, finalUrl: url, state: 'complete', danger: 'safe', bytesReceived: 10, totalBytes: 10, filename: `/Users/test/Downloads/Deskbuddy/x/${url.split('/').pop()}`, mime: 'application/pdf' });
        return downloadId;
      },
      async search({ id }) {
        const item = fake.downloadsById.get(id);
        return item ? [{ ...item }] : [];
      },
    },
    alarms: { create() {}, onAlarm: createEvent() },
    action: {
      setIcon: async () => {},
      setTitle: async () => {},
      setBadgeText: async () => {},
      setBadgeBackgroundColor: async () => {},
    },
  };

  fake.chrome = chrome;
  fake.cdpCalls = (method) => fake.cdpLog.filter((entry) => entry.method === method);
  fake.deliverToPort = (port, message) => Promise.all(port.onMessage.emit(structuredClone(message)));
  fake.disconnectPort = async (port, errorMessage) => {
    chrome.runtime.lastError = errorMessage ? { message: errorMessage } : undefined;
    await Promise.all(port.onDisconnect.emit());
    chrome.runtime.lastError = undefined;
  };
  return fake;
}

let identifierCounter = 0;
export function createHarness() {
  installFakeDomGlobals();
  const clock = createVirtualClock();
  const fake = createFakeChrome({ clock });
  const bridge = new BrowserBridge(fake.chrome, { clock, newIdentifier: () => `id-${++identifierCounter}` });
  // Navigation helper: what Chrome reports when the main frame commits a new document.
  fake.navigate = (tabId, url) => {
    const tab = fake.tabsById.get(tabId);
    tab.history = [...(tab.history ?? []), tab.url];
    tab.url = url;
    bridge.handleDebuggerEvent({ tabId }, 'Page.frameNavigated', { frame: { id: 'main-frame', url } });
  };
  return { clock, fake, chrome: fake.chrome, bridge };
}

// A turn's command with the app's usual metadata.
export function command(operation, fields = {}, task = 'job-1/1') {
  return { type: 'command', id: `c-${Math.random().toString(36).slice(2, 8)}`, task, owner: task.split('/')[0], operation, ...fields };
}

export async function captureError(promise) {
  try {
    await promise;
  } catch (error) {
    return error;
  }
  throw new Error('Expected the promise to reject, but it resolved.');
}
