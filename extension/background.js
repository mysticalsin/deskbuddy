// Deskbuddy service worker: wires Chrome's events to the bridge and the
// native connection. All logic lives in src/ modules that take `chrome` as a
// parameter; this file only connects them to the real browser.

import { BrowserBridge } from './src/bridge.js';
import { ModelView } from './src/modelView.js';
import { NativeConnection } from './src/connection.js';
import { STORAGE_KEYS } from './src/limits.js';

const startupProblems = [];
let bridge;
let connection;

// The popup and welcome page talk to us with runtime messages. Registered
// first so the popup can always report a broken startup.
chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  const ownPagePrefix = chrome.runtime.getURL('');
  if (sender.id !== chrome.runtime.id || typeof sender.url !== 'string' || !sender.url.startsWith(ownPagePrefix)) return false;
  handlePageMessage(message)
    .then(sendResponse)
    .catch((error) => sendResponse({ ok: false, error: String(error?.message ?? error) }));
  return true;
});

async function handlePageMessage(message) {
  if (!connection) return { state: 'checking', connected: false, lastError: null, active: 0, jobs: [], startupProblems };
  switch (message?.type) {
    case 'status':
      return connection.status(startupProblems);
    case 'connect':
      connection.connect();
      return { ok: true };
    case 'openApp':
      await connection.openApp();
      return { ok: true };
    case 'focusTab': {
      const tab = await chrome.tabs.get(message.tabId);
      await chrome.tabs.update(tab.id, { active: true });
      await chrome.windows.update(tab.windowId, { focused: true });
      return { ok: true };
    }
    case 'stop':
      await connection.stopFromUser();
      return { ok: true };
    default:
      return { ok: false };
  }
}

function guard(label, setup) {
  try {
    setup();
  } catch (error) {
    startupProblems.push(`${label}: ${error?.message ?? error}`);
  }
}

const TOOLBAR_LOOK = {
  working: { title: 'Deskbuddy is working in Chrome', on: true },
  connected: { title: 'Deskbuddy is ready', on: true },
  profile: { title: 'Deskbuddy uses another Chrome profile', on: false },
  offline: { title: 'Open Deskbuddy to connect', on: false },
  setup: { title: 'Finish setting up Deskbuddy', on: false },
  checking: { title: 'Looking for Deskbuddy…', on: false },
};

function updateToolbar(state) {
  const look = TOOLBAR_LOOK[state] ?? TOOLBAR_LOOK.checking;
  const iconPrefix = look.on ? 'icons/icon' : 'icons/icon-off';
  chrome.action.setIcon({ path: { 16: `${iconPrefix}-16.png`, 32: `${iconPrefix}-32.png` } }).catch(() => {});
  chrome.action.setTitle({ title: look.title }).catch(() => {});
  chrome.action.setBadgeBackgroundColor({ color: '#3380ff' }).catch(() => {});
  chrome.action.setBadgeText({ text: state === 'working' ? ' ' : '' }).catch(() => {});
}

guard('bridge', () => {
  bridge = new BrowserBridge(chrome);
  const bridgeRestored = bridge.restore();
  connection = new NativeConnection(chrome, bridge, new ModelView(), { bridgeRestored });
  connection.onStateChange(updateToolbar);
  bridge.onStateChange(() => updateToolbar(connection.state()));
  // For the service worker console while developing.
  globalThis.deskbuddyBridge = bridge;
  globalThis.deskbuddyConnection = connection;
});

guard('cursor setting', () => {
  chrome.storage.local.get(STORAGE_KEYS.cursorOverlay).then((stored) => {
    bridge.cursorOverlayEnabled = stored?.[STORAGE_KEYS.cursorOverlay] !== false;
  });
  chrome.storage.onChanged.addListener((changes, areaName) => {
    if (areaName === 'local' && changes[STORAGE_KEYS.cursorOverlay]) {
      bridge.cursorOverlayEnabled = changes[STORAGE_KEYS.cursorOverlay].newValue !== false;
    }
  });
});

guard('debugger events', () => {
  chrome.debugger.onEvent.addListener((source, method, params) => bridge.handleDebuggerEvent(source, method, params));
  chrome.debugger.onDetach.addListener((source, reason) => {
    bridge.handleDebuggerDetach(source, reason);
  });
});

guard('tab events', () => {
  chrome.tabs.onUpdated.addListener((tabId, changeInfo) => bridge.handleTabUpdated(tabId, changeInfo));
  chrome.tabs.onRemoved.addListener((tabId) => bridge.handleTabRemoved(tabId));
});

guard('download events', () => {
  chrome.downloads.onDeterminingFilename.addListener((downloadItem, suggest) => {
    bridge.downloads.handleDeterminingFilename(downloadItem, suggest);
  });
  chrome.downloads.onCreated.addListener((downloadItem) => bridge.downloads.handleCreated(downloadItem));
});

guard('reconnect alarm', () => {
  // Wakes the worker every 30 s (Chrome's minimum) to reconnect if the port
  // dropped and to apply a waiting update. The open port itself keeps the
  // worker alive while connected.
  chrome.alarms.create('reconnect', { periodInMinutes: 0.5 });
  chrome.alarms.onAlarm.addListener((alarm) => {
    if (alarm.name !== 'reconnect') return;
    connection.connect();
    connection.applyUpdateWhenIdle();
  });
});

guard('lifecycle', () => {
  chrome.runtime.onStartup.addListener(() => connection.connect());
  chrome.runtime.onInstalled.addListener((details) => {
    if (details.reason === 'install') chrome.tabs.create({ url: chrome.runtime.getURL('welcome.html') });
    connection.connect();
  });
  chrome.runtime.onUpdateAvailable.addListener(() => {
    connection.updateWaiting = true;
    connection.applyUpdateWhenIdle();
  });
});

guard('connect', () => {
  updateToolbar('checking');
  connection.connect();
});
