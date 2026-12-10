import { describe, test, expect } from 'bun:test';
import { createHarness, command } from './fakeChrome.js';
import { NativeConnection } from '../src/connection.js';
import { ModelView } from '../src/modelView.js';
import { STORAGE_KEYS } from '../src/limits.js';

function createConnectionHarness() {
  const harness = createHarness();
  const connection = new NativeConnection(harness.chrome, harness.bridge, new ModelView(), { clock: harness.clock, newIdentifier: () => 'profile-uuid-1' });
  return { ...harness, connection };
}

async function connectAndReady(harness, readyMessage = { type: 'ready', selected: true, app: true }) {
  await harness.connection.connect();
  const port = harness.fake.nativePorts.at(-1);
  await harness.fake.deliverToPort(port, readyMessage);
  return port;
}

describe('handshake', () => {
  test('connect opens com.deskbuddy.browser and says hello with a persistent profile id', async () => {
    const { connection, fake, chrome } = createConnectionHarness();
    await connection.connect();
    expect(fake.nativePorts).toHaveLength(1);
    expect(fake.nativePorts[0].name).toBe('com.deskbuddy.browser');
    expect(fake.nativePorts[0].posted).toEqual([{ type: 'hello', protocol: 1, profileId: 'profile-uuid-1' }]);
    expect((await chrome.storage.local.get(STORAGE_KEYS.profileId))[STORAGE_KEYS.profileId]).toBe('profile-uuid-1');
    // A second connect while the port is open does nothing.
    await connection.connect();
    expect(fake.nativePorts).toHaveLength(1);
  });

  test('an existing profile id is reused', async () => {
    const { connection, fake, chrome } = createConnectionHarness();
    await chrome.storage.local.set({ [STORAGE_KEYS.profileId]: 'stored-profile' });
    await connection.connect();
    expect(fake.nativePorts[0].posted[0].profileId).toBe('stored-profile');
  });

  test('ready drives the connection state', async () => {
    const harness = createConnectionHarness();
    const { connection, fake } = harness;
    expect(connection.state()).toBe('checking');
    await connection.connect();
    const port = fake.nativePorts[0];
    expect(connection.state()).toBe('checking');
    await fake.deliverToPort(port, { type: 'ready', selected: false, app: true });
    expect(connection.state()).toBe('profile');
    await fake.deliverToPort(port, { type: 'ready', selected: false, app: false });
    expect(connection.state()).toBe('offline');
    await fake.deliverToPort(port, { type: 'ready', selected: true, app: true });
    expect(connection.state()).toBe('connected');
    // Older hosts send only `selected`.
    await fake.deliverToPort(port, { type: 'ready', selected: true });
    expect(connection.appReachable).toBe(true);
  });

  test('a missing or forbidden host shows the setup state', async () => {
    const { connection, fake } = createConnectionHarness();
    await connection.connect();
    await fake.disconnectPort(fake.nativePorts[0], 'Specified native messaging host not found.');
    expect(connection.state()).toBe('setup');
    await connection.connect();
    await fake.disconnectPort(fake.nativePorts[1], 'Access to the specified native messaging host is forbidden.');
    expect(connection.state()).toBe('setup');
  });
});

describe('commands and results', () => {
  test('a command is executed and answered with result, passed through the model view', async () => {
    const harness = createConnectionHarness();
    const port = await connectAndReady(harness);
    const tab = harness.fake.addTab({ url: 'https://shop.example/', title: 'Shop' });
    await harness.fake.deliverToPort(port, command('snapshot', { tabId: tab.id, id: 'c1' }));
    const reply = port.posted.at(-1);
    expect(reply.type).toBe('result');
    expect(reply.id).toBe('c1');
    expect(reply.error).toBeUndefined();
    expect(typeof reply.result.elements).toBe('string');
    expect(reply.result.elements.split('\n')[0]).toMatch(/^RootWebArea: Shop \[e\d+\]$/);
    expect(reply.result.nodes).toBeUndefined();
  });

  test('a failing command is answered with an error string and the same id', async () => {
    const harness = createConnectionHarness();
    const port = await connectAndReady(harness);
    await harness.fake.deliverToPort(port, { type: 'command', id: 42, operation: 'tabs' });
    expect(port.posted.at(-1)).toEqual({ type: 'result', id: 42, error: 'Missing app-issued turn identity.' });
  });

  test('a result is not posted on a port that has since been replaced', async () => {
    const harness = createConnectionHarness();
    const { fake, connection } = harness;
    const firstPort = await connectAndReady(harness);
    const tab = fake.addTab({ status: 'loading' });
    const pending = fake.deliverToPort(firstPort, command('snapshot', { tabId: tab.id, id: 'slow' }));
    await fake.disconnectPort(firstPort, 'Native host has exited.');
    await connection.connect();
    await pending;
    expect(firstPort.posted.some((message) => message.id === 'slow')).toBe(false);
    expect(fake.nativePorts[1].posted.some((message) => message.id === 'slow')).toBe(false);
  });

  test('unknown host messages are ignored', async () => {
    const harness = createConnectionHarness();
    const port = await connectAndReady(harness);
    const postedBefore = port.posted.length;
    await harness.fake.deliverToPort(port, { type: 'mystery', payload: 1 });
    expect(port.posted.length).toBe(postedBefore);
  });
});

describe('stop and disconnect', () => {
  test('host stop ends every turn with hand-over', async () => {
    const harness = createConnectionHarness();
    const port = await connectAndReady(harness);
    await harness.fake.deliverToPort(port, command('open', { url: 'https://a.example/', id: 'o1' }));
    const tabId = port.posted.at(-1).result.tabId;
    await harness.fake.deliverToPort(port, { type: 'stop' });
    expect(harness.bridge.tasks.size).toBe(0);
    expect(harness.bridge.ownedTabs.has(tabId)).toBe(false);
    await harness.fake.deliverToPort(port, command('tabs', { id: 't2' }));
    expect(port.posted.at(-1).error).toMatch(/^Browser access stopped for this turn: the Deskbuddy app stopped browser access/);
  });

  test('the popup Stop stops locally first, then tells the host', async () => {
    const harness = createConnectionHarness();
    const port = await connectAndReady(harness);
    await harness.fake.deliverToPort(port, command('tabs', { id: 't1' }));
    await harness.connection.stopFromUser();
    expect(harness.bridge.tasks.size).toBe(0);
    expect(port.posted.at(-1)).toEqual({ type: 'stop' });
  });

  test('losing selection stops turns without hand-over (tabs stay owned)', async () => {
    const harness = createConnectionHarness();
    const port = await connectAndReady(harness);
    await harness.fake.deliverToPort(port, command('open', { url: 'https://a.example/', id: 'o1' }));
    const tabId = port.posted.at(-1).result.tabId;
    await harness.fake.deliverToPort(port, { type: 'ready', selected: false, app: false });
    expect(harness.bridge.tasks.size).toBe(0);
    expect(harness.bridge.ownedTabs.get(tabId)).toBe('job-1');
    expect([...harness.bridge.stoppedTasks.values()].at(-1)).toBe('the Deskbuddy app stopped answering');
  });

  test('a dropped port stops turns, clears the state, and the next connect says hello again', async () => {
    const harness = createConnectionHarness();
    const { fake, connection } = harness;
    const port = await connectAndReady(harness);
    await fake.deliverToPort(port, command('tabs', { id: 't1' }));
    await fake.disconnectPort(port, 'Native host has exited.');
    expect(connection.port).toBeNull();
    expect(connection.state()).toBe('offline');
    expect(harness.bridge.tasks.size).toBe(0);
    expect([...harness.bridge.stoppedTasks.values()].at(-1)).toBe('the connection to the Deskbuddy app dropped (Native host has exited.)');
    await connection.connect();
    expect(fake.nativePorts[1].posted[0].type).toBe('hello');
  });
});

describe('self-update when idle', () => {
  test('waits while a job works, then saves the tab state and reloads', async () => {
    const harness = createConnectionHarness();
    const { fake, connection } = harness;
    const port = await connectAndReady(harness);
    await fake.deliverToPort(port, command('open', { url: 'https://a.example/', id: 'o1' }));
    connection.updateWaiting = true;
    expect(await connection.applyUpdateWhenIdle()).toBe(false);
    expect(fake.reloadCount).toBe(0);
    await fake.deliverToPort(port, command('end', { tidy: false, id: 'e1' }));
    expect(fake.reloadCount).toBe(1);
    const saved = (await fake.chrome.storage.local.get(STORAGE_KEYS.tabStateAcrossUpdate))[STORAGE_KEYS.tabStateAcrossUpdate];
    expect(saved.state.owned).toHaveLength(1);
    expect(typeof saved.at).toBe('number');
  });

  test('no reload without a waiting update', async () => {
    const harness = createConnectionHarness();
    await connectAndReady(harness);
    expect(await harness.connection.applyUpdateWhenIdle()).toBe(false);
    expect(harness.fake.reloadCount).toBe(0);
  });
});

describe('popup status', () => {
  test('lists working jobs with their tabs', async () => {
    const harness = createConnectionHarness();
    const port = await connectAndReady(harness);
    await harness.fake.deliverToPort(port, command('open', { url: 'https://a.example/', id: 'o1', groupTitle: 'Groceries', say: 'Adding milk' }));
    const status = await harness.connection.status([]);
    expect(status.state).toBe('working');
    expect(status.active).toBe(1);
    expect(status.jobs).toHaveLength(1);
    expect(status.jobs[0].name).toBe('Groceries');
    expect(status.jobs[0].doing).toBe('Adding milk');
    expect(status.jobs[0].tabs[0].url).toBe('https://a.example/');
  });
});
