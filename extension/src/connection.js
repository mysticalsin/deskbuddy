// The native-messaging port to com.deskbuddy.browser: hello handshake,
// ready / stop / command handling, result replies, connection state for the
// popup and toolbar, and applying a Chrome update once no job is working.

import { NATIVE_HOST_NAME, PROTOCOL_VERSION, STORAGE_KEYS, APP_SETTINGS_URL } from './limits.js';
import { messageOf } from './messages.js';
import { realClock } from './clock.js';
import { isAllowedWebURL } from './textRules.js';

export const CONNECTION_STATES = Object.freeze(['checking', 'setup', 'offline', 'profile', 'connected', 'working']);

export class NativeConnection {
  constructor(chrome, bridge, modelView, { clock = realClock, newIdentifier = () => crypto.randomUUID(), bridgeRestored = Promise.resolve() } = {}) {
    this.chrome = chrome;
    this.bridge = bridge;
    this.modelView = modelView;
    this.clock = clock;
    this.newIdentifier = newIdentifier;
    this.bridgeRestored = bridgeRestored;

    this.port = null;
    this.connecting = false;
    this.hostHasSpoken = false;
    this.selected = false;
    this.appReachable = false;
    this.lastError = null;
    this.inFlight = 0;
    this.updateWaiting = false;
    this.profileId = null;
    this.stateListeners = new Set();
  }

  onStateChange(listener) {
    this.stateListeners.add(listener);
  }

  notifyStateChange() {
    for (const listener of this.stateListeners) {
      try {
        listener(this.state());
      } catch {
        // UI listeners never break the connection.
      }
    }
  }

  // One word for the popup, welcome page and toolbar icon.
  state() {
    if (this.port && this.hostHasSpoken) {
      if (this.selected) return this.bridge.tasks.size > 0 ? 'working' : 'connected';
      if (this.appReachable) return 'profile';
      return 'offline';
    }
    if (this.lastError && /not found|forbidden/i.test(this.lastError)) return 'setup';
    if (!this.port && this.lastError) return 'offline';
    return 'checking';
  }

  async loadProfileId() {
    if (this.profileId) return this.profileId;
    let storedProfileId;
    try {
      storedProfileId = (await this.chrome.storage.local.get(STORAGE_KEYS.profileId))?.[STORAGE_KEYS.profileId];
    } catch {
      storedProfileId = undefined;
    }
    this.profileId = typeof storedProfileId === 'string' && storedProfileId !== '' ? storedProfileId : this.newIdentifier();
    try {
      await this.chrome.storage.local.set({ [STORAGE_KEYS.profileId]: this.profileId });
    } catch {
      // Kept in memory for this worker's life.
    }
    return this.profileId;
  }

  // A no-op while a port exists or a connect is running.
  async connect() {
    if (this.port || this.connecting) return;
    this.connecting = true;
    try {
      await this.bridgeRestored;
      const profileId = await this.loadProfileId();
      let port;
      try {
        port = this.chrome.runtime.connectNative(NATIVE_HOST_NAME);
      } catch (error) {
        this.lastError = messageOf(error);
        return;
      }
      this.port = port;
      this.hostHasSpoken = false;
      this.selected = false;
      this.appReachable = false;
      port.onDisconnect.addListener(() => this.handleDisconnect(port));
      // The returned promise is ignored by Chrome; tests await it.
      port.onMessage.addListener((message) => this.handleHostMessage(port, message));
      port.postMessage({ type: 'hello', protocol: PROTOCOL_VERSION, profileId });
    } finally {
      this.connecting = false;
      this.notifyStateChange();
    }
  }

  async handleDisconnect(port) {
    this.lastError = this.chrome.runtime.lastError?.message || 'Open Deskbuddy to reconnect.';
    if (port !== this.port) return;
    this.port = null;
    this.hostHasSpoken = false;
    this.selected = false;
    this.appReachable = false;
    this.notifyStateChange();
    // Tabs stay as they are; the app's sweep after reconnecting tidies up.
    await this.countInFlight(() => this.bridge.stop(`the connection to the Deskbuddy app dropped (${this.lastError})`, { handOver: false }));
    this.notifyStateChange();
  }

  async countInFlight(work) {
    this.inFlight += 1;
    try {
      return await work();
    } finally {
      this.inFlight -= 1;
      await this.applyUpdateWhenIdle();
    }
  }

  async handleHostMessage(port, message) {
    if (port !== this.port || !message || typeof message !== 'object') return;
    switch (message.type) {
      case 'ready': {
        this.hostHasSpoken = true;
        this.lastError = null;
        const wasSelected = this.selected;
        this.selected = message.selected === true;
        // Older hosts send only `selected`.
        this.appReachable = typeof message.app === 'boolean' ? message.app : this.selected;
        this.notifyStateChange();
        if (wasSelected && !this.selected) {
          const reason = message.app === false ? 'the Deskbuddy app stopped answering' : 'this Chrome profile is no longer the one Deskbuddy uses';
          await this.countInFlight(() => this.bridge.stop(reason, { handOver: false }));
          this.notifyStateChange();
        }
        return;
      }
      case 'stop':
        await this.countInFlight(() => this.bridge.stop('the Deskbuddy app stopped browser access', { handOver: true }));
        this.notifyStateChange();
        return;
      case 'command':
        await this.runCommand(port, message);
        return;
      default:
        return;
    }
  }

  async runCommand(port, message) {
    let reply;
    await this.countInFlight(async () => {
      try {
        const result = await this.bridge.execute(message);
        reply = { type: 'result', id: message.id, result: this.modelView.forModel(result, message) };
      } catch (error) {
        reply = { type: 'result', id: message.id, error: messageOf(error) };
      }
    });
    // Only answer on the port that delivered the command.
    if (port === this.port) {
      try {
        port.postMessage(reply);
      } catch {
        // The port closed while we worked.
      }
    }
    this.notifyStateChange();
  }

  // The popup's Stop button: stop locally (tabs become the user's), then tell the app.
  async stopFromUser() {
    await this.countInFlight(() => this.bridge.stop('the user pressed Stop in the extension', { handOver: true }));
    if (this.port) {
      try {
        this.port.postMessage({ type: 'stop' });
      } catch {
        // Nothing to tell.
      }
    }
    this.notifyStateChange();
  }

  async openApp() {
    if (this.port && this.hostHasSpoken) {
      this.port.postMessage({ type: 'openApp' });
      return;
    }
    // No host to ask: let Chrome hand the deskbuddy:// link to macOS.
    const [activeTab] = await this.chrome.tabs.query({ active: true, lastFocusedWindow: true });
    if (activeTab && isAllowedWebURL(activeTab.url)) await this.chrome.tabs.update(activeTab.id, { url: APP_SETTINGS_URL });
    else await this.chrome.tabs.create({ url: APP_SETTINGS_URL });
  }

  // Chrome only applies an update when the extension is idle, and the open
  // port means it never is; so reload ourselves once no job is working.
  async applyUpdateWhenIdle() {
    if (!this.updateWaiting || this.inFlight > 0) return false;
    const isIdle = () => this.inFlight === 0 && (this.bridge.tasks.size === 0 || !this.appReachable);
    if (!isIdle()) return false;
    try {
      await this.chrome.storage.local.set({ [STORAGE_KEYS.tabStateAcrossUpdate]: { state: this.bridge.savedState(), at: this.clock.now() } });
    } catch {
      // Reload anyway; the session copy may still be there.
    }
    if (!isIdle()) return false;
    this.chrome.runtime.reload();
    return true;
  }

  async status(startupProblems = []) {
    return {
      state: this.state(),
      connected: this.selected,
      lastError: this.lastError,
      active: this.bridge.tasks.size,
      jobs: await this.bridge.workingJobs(),
      startupProblems,
    };
  }
}
