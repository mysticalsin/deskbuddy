import { describe, test, expect } from 'bun:test';
import { readFileSync, existsSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { createVirtualClock, createFakeChrome } from './fakeChrome.js';
import * as pageFunctions from '../src/pageFunctions.js';
import { describeConnection } from '../ui/statusCopy.js';

const extensionFolder = new URL('..', import.meta.url).pathname;
const manifest = JSON.parse(readFileSync(`${extensionFolder}manifest.json`, 'utf8'));

describe('manifest (contract §4)', () => {
  test('MV3 module worker, Chrome 120+, exactly the contract permissions', () => {
    expect(manifest.manifest_version).toBe(3);
    expect(manifest.minimum_chrome_version).toBe('120');
    expect(manifest.background).toEqual({ service_worker: 'background.js', type: 'module' });
    expect([...manifest.permissions].sort()).toEqual(['alarms', 'debugger', 'downloads', 'nativeMessaging', 'storage', 'tabGroups', 'tabs']);
    expect(manifest.content_scripts).toBeUndefined();
    expect(manifest.host_permissions).toBeUndefined();
    expect(manifest.optional_host_permissions).toBeUndefined();
  });

  test('every file the manifest points at exists', () => {
    const paths = [manifest.background.service_worker, manifest.action.default_popup, ...Object.values(manifest.icons), ...Object.values(manifest.action.default_icon), 'welcome.html'];
    for (const path of paths) expect(existsSync(`${extensionFolder}${path}`)).toBe(true);
  });

  test('the pinned key maps to the documented dev extension ID', () => {
    if (!manifest.key) return;
    const digest = createHash('sha256').update(Buffer.from(manifest.key, 'base64')).digest('hex').slice(0, 32);
    const extensionId = [...digest].map((hexDigit) => String.fromCharCode(97 + parseInt(hexDigit, 16))).join('');
    const readme = readFileSync(`${extensionFolder}README.md`, 'utf8');
    expect(readme).toContain(extensionId);
  });
});

describe('page functions', () => {
  test('each one compiles on its own (Chrome receives only its source text)', () => {
    for (const [exportName, exported] of Object.entries(pageFunctions)) {
      if (typeof exported !== 'function' || exportName === 'expressionCalling') continue;
      const standalone = new Function(`return (${exported.toString()})`)();
      expect(typeof standalone).toBe('function');
    }
  });
});

describe('popup copy', () => {
  test('each state gets the right action', () => {
    expect(describeConnection({ state: 'setup' }).action).toBe('openApp');
    expect(describeConnection({ state: 'offline' }).action).toBe('openApp');
    expect(describeConnection({ state: 'profile' }).pill).toEqual({ text: 'Paused', look: 'paused' });
    expect(describeConnection({ state: 'connected' }).action).toBeNull();
    expect(describeConnection({ state: 'working', jobs: [{}, {}] }).pill.text).toBe('2 working');
    expect(describeConnection({ state: 'working', jobs: [{}] }).stopLabel).toBe('Stop the job');
    expect(describeConnection(null).breathing).toBe(true);
    expect(describeConnection({ state: 'connected' }, { stalled: true }).action).toBe('restart');
  });
});

describe('background.js wiring', () => {
  test('starts without problems, says hello, and answers the popup', async () => {
    const fake = createFakeChrome({ clock: createVirtualClock() });
    globalThis.chrome = fake.chrome;
    try {
      await import(`../background.js?wiring=${Date.now()}`);
      // Let restore() and connect() finish.
      for (let tick = 0; tick < 20; tick += 1) await new Promise((resolve) => setTimeout(resolve, 0));
      expect(fake.nativePorts).toHaveLength(1);
      expect(fake.nativePorts[0].posted[0]).toMatchObject({ type: 'hello', protocol: 1 });
      expect(fake.chrome.debugger.onEvent.listeners.size).toBe(1);
      expect(fake.chrome.debugger.onDetach.listeners.size).toBe(1);
      expect(fake.chrome.downloads.onDeterminingFilename.listeners.size).toBe(1);

      const [popupListener] = fake.chrome.runtime.onMessage.listeners;
      const status = await new Promise((resolve) => {
        const keptChannelOpen = popupListener({ type: 'status' }, { id: fake.chrome.runtime.id, url: fake.chrome.runtime.getURL('popup.html') }, resolve);
        expect(keptChannelOpen).toBe(true);
      });
      expect(status.state).toBe('checking');
      expect(status.startupProblems).toEqual([]);
      // Messages from web pages or other extensions are ignored.
      expect(popupListener({ type: 'stop' }, { id: 'someone-else', url: 'https://evil.example/' }, () => {})).toBe(false);
    } finally {
      delete globalThis.chrome;
    }
  });
});
