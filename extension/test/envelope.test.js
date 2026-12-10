import { describe, test, expect } from 'bun:test';
import { createHarness, command, captureError } from './fakeChrome.js';
import { normalizeGroupTitle, normalizeSay, normalizeCursorColor, ownerFromTaskIdentifier, isAllowedWebURL, slugifyForFolder, sanitizeFileName, urlKeepsEveryPartOf } from '../src/textRules.js';

describe('turn metadata normalisation', () => {
  test('group title collapses whitespace and keeps short titles as they are', () => {
    expect(normalizeGroupTitle('  Weekly \n  groceries\t ')).toBe('Weekly groceries');
  });

  test('group title longer than 32 characters ends in an ellipsis and is exactly 32 long', () => {
    const title = normalizeGroupTitle('Compare three laptop offers and pick the cheapest one');
    expect(Array.from(title).length).toBe(32);
    expect(title.endsWith('…')).toBe(true);
    expect(title.startsWith('Compare three laptop offers')).toBe(true);
  });

  test('a title of exactly 32 characters is not cut', () => {
    const exactly32 = 'a'.repeat(32);
    expect(normalizeGroupTitle(exactly32)).toBe(exactly32);
  });

  test('emoji are never split when the title is cut', () => {
    const title = normalizeGroupTitle(`🛒 ${'x'.repeat(40)}`);
    expect(title.startsWith('🛒 ')).toBe(true);
    expect(Array.from(title).length).toBe(32);
  });

  test('missing or blank titles fall back to "Deskbuddy"', () => {
    expect(normalizeGroupTitle(undefined)).toBe('Deskbuddy');
    expect(normalizeGroupTitle('   ')).toBe('Deskbuddy');
    expect(normalizeGroupTitle(42)).toBe('Deskbuddy');
  });

  test('say is collapsed and capped at 160 characters', () => {
    expect(normalizeSay(' Opening   the\nstore ')).toBe('Opening the store');
    const long = normalizeSay('word '.repeat(80));
    expect(long.length).toBe(160);
    expect(long.endsWith('…')).toBe(true);
    expect(normalizeSay('   ')).toBeUndefined();
  });

  test('cursor colour accepts only #rrggbb', () => {
    expect(normalizeCursorColor('#3380FF')).toBe('#3380ff');
    expect(normalizeCursorColor('#abc')).toBeUndefined();
    expect(normalizeCursorColor('red')).toBeUndefined();
    expect(normalizeCursorColor('#3380FF; background:url(x)')).toBeUndefined();
    expect(normalizeCursorColor('3380FF')).toBeUndefined();
  });

  test('owner is the task id before its last slash', () => {
    expect(ownerFromTaskIdentifier('job-7/3')).toBe('job-7');
    expect(ownerFromTaskIdentifier('team/job-7/3')).toBe('team/job-7');
    expect(ownerFromTaskIdentifier('solo')).toBe('solo');
  });
});

describe('URL scheme allowlist', () => {
  test('only http(s) without credentials passes', () => {
    expect(isAllowedWebURL('https://shop.example/cart')).toBe(true);
    expect(isAllowedWebURL('http://localhost:3000/')).toBe(true);
    for (const refused of ['file:///etc/passwd', 'chrome://settings', 'javascript:alert(1)', 'data:text/html,hi', 'chrome-extension://abc/page.html', 'https://user:pass@example.com/', 'https://user@example.com/', 'about:blank', 'not a url', '']) {
      expect(isAllowedWebURL(refused)).toBe(false);
    }
  });

  test('download folder slug and file names are sanitised', () => {
    expect(slugifyForFolder('Café prices — Montréal!')).toBe('cafe-prices-montreal');
    expect(slugifyForFolder('🛒')).toBe('task');
    expect(sanitizeFileName('../../.ssh/id_rsa')).toBe('id_rsa');
    expect(sanitizeFileName('..hidden:file?.txt')).toBe('hidden_file_.txt');
  });

  test('show matches a tab that keeps every part of the wanted URL', () => {
    expect(urlKeepsEveryPartOf('https://a.example/p?x=1&y=2#h', 'https://a.example/p?x=1')).toBe(true);
    expect(urlKeepsEveryPartOf('https://a.example/p?x=1', 'https://a.example/p?x=2')).toBe(false);
    expect(urlKeepsEveryPartOf('https://a.example/p#a', 'https://a.example/p#b')).toBe(false);
    expect(urlKeepsEveryPartOf('https://b.example/p', 'https://a.example/p')).toBe(false);
  });
});

describe('envelope', () => {
  test('a task operation without a task fails with the missing-identity error', async () => {
    const { bridge } = createHarness();
    const error = await captureError(bridge.execute({ type: 'command', id: 1, operation: 'tabs' }));
    expect(error.message).toBe('Missing app-issued turn identity.');
    const emptyTaskError = await captureError(bridge.execute({ type: 'command', id: 2, task: '', operation: 'tabs' }));
    expect(emptyTaskError.message).toBe('Missing app-issued turn identity.');
  });

  test('end without a task also needs the identity, but sweep and show do not', async () => {
    const { bridge } = createHarness();
    expect((await captureError(bridge.execute({ operation: 'end', tidy: true }))).message).toBe('Missing app-issued turn identity.');
    expect(await bridge.execute({ operation: 'sweep', running: [] })).toEqual({ swept: true, closed: [] });
    expect(await bridge.execute({ operation: 'show', owner: 'nobody' })).toEqual({ shown: false });
  });

  test('unknown operations are refused', async () => {
    const { bridge } = createHarness();
    expect((await captureError(bridge.execute(command('format_disk')))).message).toBe('Unsupported browser operation.');
  });

  test('metadata from the command is applied to the turn and invalid colours are ignored', async () => {
    const { bridge } = createHarness();
    await bridge.execute(command('tabs', { groupTitle: '  Plan   a trip to Lisbon with three hotel options  ', cursorColor: '#FF0000', say: '  Looking at hotels ' }));
    const taskRecord = bridge.tasks.get('job-1/1');
    expect(taskRecord.owner).toBe('job-1');
    expect(taskRecord.groupTitle).toBe('Plan a trip to Lisbon with thre…');
    expect(taskRecord.cursorColor).toBe('#ff0000');
    expect(taskRecord.say).toBe('Looking at hotels');
    await bridge.execute(command('tabs', { cursorColor: 'blue', say: '' }));
    expect(taskRecord.cursorColor).toBe('#ff0000');
    expect(taskRecord.say).toBe('Looking at hotels');
  });

  test('internal fields sent by the host are dropped before the operation sees them', async () => {
    const { bridge } = createHarness();
    const seenRequests = [];
    const originalBeginTaskCall = bridge.beginTaskCall.bind(bridge);
    bridge.beginTaskCall = (request) => {
      seenRequests.push(request);
      return originalBeginTaskCall(request);
    };
    await bridge.execute(command('tabs', { deadline: 1, inBatch: true, afterSteps: 3 }));
    expect(seenRequests).toHaveLength(1);
    expect('deadline' in seenRequests[0]).toBe(false);
    expect('inBatch' in seenRequests[0]).toBe(false);
    expect('afterSteps' in seenRequests[0]).toBe(false);
  });

  test('every later call of an ended turn fails with the access-stopped error', async () => {
    const { bridge } = createHarness();
    await bridge.execute(command('tabs'));
    const endResult = await bridge.execute(command('end', { tidy: true }));
    expect(endResult).toEqual({ ended: true, closed: [] });
    const error = await captureError(bridge.execute(command('tabs')));
    expect(error.message.startsWith('Browser access stopped for this turn: the turn has ended.')).toBe(true);
  });

  test('a popup stop gives the stop reason to later calls of that turn', async () => {
    const { bridge } = createHarness();
    await bridge.execute(command('tabs'));
    await bridge.stop('the user pressed Stop in the extension', { handOver: true });
    const error = await captureError(bridge.execute(command('tabs')));
    expect(error.message).toContain('Browser access stopped for this turn');
    expect(error.message).toContain('the user pressed Stop in the extension');
  });

  test('a turn stopped mid-operation fails its in-flight call at the next check', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ page: { bodyText: 'nothing here' } });
    const waiting = bridge.execute(command('wait_for', { tabId: tab.id, text: 'never', timeout: 15 }));
    await Promise.resolve();
    setTimeout(() => bridge.stop('the Deskbuddy app stopped browser access', { handOver: true }), 0);
    const error = await captureError(waiting);
    expect(error.message).toMatch(/^Browser access stopped for this turn: the Deskbuddy app stopped browser access/);
  });
});
