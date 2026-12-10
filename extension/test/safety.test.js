import { describe, test, expect } from 'bun:test';
import { createHarness, command, captureError, buildAXTree, FakeInputElement, installFakeDomGlobals } from './fakeChrome.js';
import { fillFieldInPage, focusedEditableInPage } from '../src/pageFunctions.js';
import { ALLOWED_KEYS } from '../src/inputDevices.js';

installFakeDomGlobals();

const FORM_TREE = buildAXTree({
  role: 'RootWebArea',
  name: 'Sign in',
  backendId: 1,
  children: [
    { role: 'textbox', name: 'Email', backendId: 2 },
    { role: 'textbox', name: 'Password', backendId: 3 },
    { role: 'textbox', name: 'Code', backendId: 4 },
    { role: 'textbox', name: 'Card number', backendId: 5 },
    { role: 'textbox', name: 'Birthday', backendId: 6 },
  ],
});

function formPage() {
  return {
    axNodes: FORM_TREE,
    elementsByBackendId: {
      2: new FakeInputElement({ type: 'email' }),
      3: new FakeInputElement({ type: 'password' }),
      4: new FakeInputElement({ type: 'text', autocomplete: 'one-time-code' }),
      5: new FakeInputElement({ type: 'text', autocomplete: 'cc-number' }),
      6: new FakeInputElement({ type: 'date' }),
    },
  };
}

async function snapshotRefs(bridge, tabId) {
  const snapshot = await bridge.execute(command('snapshot', { tabId }));
  return Object.fromEntries(snapshot.nodes.filter((node) => node.ref).map((node) => [node.name, node.ref]));
}

describe('sensitive fields', () => {
  test('fill refuses password, one-time-code and card fields without touching them', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ page: formPage() });
    const refs = await snapshotRefs(bridge, tab.id);
    for (const fieldName of ['Password', 'Code', 'Card number']) {
      const error = await captureError(bridge.execute(command('fill', { tabId: tab.id, ref: refs[fieldName], text: 'secret' })));
      expect(error.message).toBe('Enter passwords, verification codes and payment details yourself.');
    }
    const page = fake.pagesByTab.get(tab.id);
    expect(page.elementsByBackendId[3].value).toBe('');
    expect(page.elementsByBackendId[4].value).toBe('');
    expect(page.elementsByBackendId[5].dispatchedEvents).toEqual([]);
  });

  test('fill works on an ordinary field and fires input and change', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ page: formPage() });
    const refs = await snapshotRefs(bridge, tab.id);
    const result = await bridge.execute(command('fill', { tabId: tab.id, ref: refs.Email, text: 'ada@example.com' }));
    expect(result.done).toBe(true);
    const emailField = fake.pagesByTab.get(tab.id).elementsByBackendId[2];
    expect(emailField.value).toBe('ada@example.com');
    expect(emailField.dispatchedEvents).toEqual(['input', 'change']);
  });

  test('fill refuses input types it cannot type into, and reports a page that drops the text', async () => {
    const { bridge, fake } = createHarness();
    const page = formPage();
    page.elementsByBackendId[2] = new FakeInputElement({ type: 'email', retainsValue: false });
    const tab = fake.addTab({ page });
    const refs = await snapshotRefs(bridge, tab.id);
    expect((await captureError(bridge.execute(command('fill', { tabId: tab.id, ref: refs.Birthday, text: '2020-01-01' })))).message).toBe('Unsupported input type.');
    expect((await captureError(bridge.execute(command('fill', { tabId: tab.id, ref: refs.Email, text: 'x' })))).message).toMatch(/^The page did not retain the entered text/);
  });

  test('fill text is capped at 20,000 characters', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ page: formPage() });
    const refs = await snapshotRefs(bridge, tab.id);
    const error = await captureError(bridge.execute(command('fill', { tabId: tab.id, ref: refs.Email, text: 'x'.repeat(20001) })));
    expect(error.message).toBe('Fill requires text of at most 20,000 characters.');
  });

  test('the page-side fill function refuses new-password and current-password autocomplete too', () => {
    expect(fillFieldInPage.call(new FakeInputElement({ type: 'text', autocomplete: 'new-password' }), 'x')).toEqual({ error: 'sensitive' });
    expect(fillFieldInPage.call(new FakeInputElement({ type: 'text', autocomplete: 'section-pay cc-csc' }), 'x')).toEqual({ error: 'sensitive' });
    expect(fillFieldInPage.call(new FakeInputElement({ type: 'search' }), 'milk')).toEqual({ ok: true });
  });

  test('a select is filled by exact text, then by prefix, else the options are listed', () => {
    const makeSelect = () => {
      const select = new FakeInputElement({ tagName: 'SELECT' });
      select.options = [
        { text: 'Canada', value: 'ca', selected: false },
        { text: 'Brazil', value: 'br', selected: false },
        { text: 'Colombia', value: 'co', selected: false },
      ];
      return select;
    };
    const exact = makeSelect();
    expect(fillFieldInPage.call(exact, 'brazil')).toEqual({ ok: true });
    expect(exact.value).toBe('br');
    const prefix = makeSelect();
    expect(fillFieldInPage.call(prefix, 'Col')).toEqual({ ok: true });
    expect(prefix.value).toBe('co');
    expect(fillFieldInPage.call(makeSelect(), 'France')).toEqual({ error: 'noOption', options: ['Canada', 'Brazil', 'Colombia'] });
  });

  test('type refuses a focused password field and an unfocused page', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    const page = fake.pagesByTab.get(tab.id);
    page.focused = { kind: 'password' };
    expect((await captureError(bridge.execute(command('type', { tabId: tab.id, text: 'hunter2' })))).message).toMatch(/^The focused field is a password field/);
    page.focused = { kind: 'none' };
    expect((await captureError(bridge.execute(command('type', { tabId: tab.id, text: 'hello' })))).message).toMatch(/^Nothing editable has focus/);
    expect(fake.cdpCalls('Input.insertText')).toHaveLength(0);
    page.focused = { kind: 'editable', x: 10, y: 10 };
    const result = await bridge.execute(command('type', { tabId: tab.id, text: 'hello' }));
    expect(result.done).toBe(true);
    expect(fake.cdpCalls('Input.insertText')[0].params).toEqual({ text: 'hello' });
  });

  test('the page-side focus check spots a password field through shadow roots', () => {
    const passwordField = { tagName: 'INPUT', getAttribute: (name) => (name === 'type' ? 'password' : null) };
    const shadowHost = { shadowRoot: { activeElement: passwordField } };
    globalThis.document = { activeElement: shadowHost, body: {}, documentElement: {} };
    try {
      expect(focusedEditableInPage()).toEqual({ kind: 'password' });
    } finally {
      delete globalThis.document;
    }
  });
});

describe('URL scheme allowlist and incognito', () => {
  test('open refuses non-web URLs and URLs with credentials', async () => {
    const { bridge, fake } = createHarness();
    for (const url of ['file:///Users/me/.ssh/id_rsa', 'chrome://settings', 'javascript:alert(1)', 'https://me:pw@bank.example/']) {
      const error = await captureError(bridge.execute(command('open', { url })));
      expect(error.message).toBe('Only HTTP(S) pages without URL credentials can be used.');
    }
    expect(fake.tabsById.size).toBe(0);
  });

  test('page operations refuse tabs on privileged schemes, including a pending redirect', async () => {
    const { bridge, fake } = createHarness();
    const settingsTab = fake.addTab({ url: 'chrome://settings/' });
    expect((await captureError(bridge.execute(command('snapshot', { tabId: settingsTab.id })))).message).toBe('Only HTTP(S) pages without URL credentials can be used.');
    const redirecting = fake.addTab({ url: 'https://example.com/' });
    fake.tabsById.get(redirecting.id).pendingUrl = 'file:///etc/hosts';
    expect((await captureError(bridge.execute(command('snapshot', { tabId: redirecting.id })))).message).toBe('Only HTTP(S) pages without URL credentials can be used.');
    expect(fake.attachedTabIds.size).toBe(0);
  });

  test('a redirect to a privileged scheme mid-operation is caught by the command wrapper', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    await bridge.execute(command('snapshot', { tabId: tab.id }));
    fake.tabsById.get(tab.id).pendingUrl = 'chrome://downloads/';
    const error = await captureError(bridge.execute(command('scroll', { tabId: tab.id, direction: 'down' })));
    expect(error.message).toBe('Only HTTP(S) pages without URL credentials can be used.');
  });

  test('input sent while the page is navigating fails with the is-navigating error', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    // The pointer move starts a navigation; the press that follows must not land on the next page.
    fake.cdpOverrides['Input.dispatchMouseEvent'] = (params, tabId) => {
      if (params.type === 'mouseMoved') fake.tabsById.get(tabId).pendingUrl = 'https://example.com/next';
      return undefined;
    };
    const error = await captureError(bridge.execute(command('click', { tabId: tab.id, ref: snapshot.nodes.find((node) => node.name === 'Go').ref })));
    expect(error.message).toBe('The page is navigating. Take a new snapshot once it has loaded.');
    expect(fake.cdpCalls('Input.dispatchMouseEvent').map((entry) => entry.params.type)).toEqual(['mouseMoved']);
  });

  test('incognito tabs are refused and left out of tabs', async () => {
    const { bridge, fake } = createHarness();
    const privateTab = fake.addTab({ url: 'https://private.example/', incognito: true });
    fake.addTab({ url: 'https://public.example/', title: 'Public', active: true });
    fake.addTab({ url: 'chrome://extensions/' });
    expect((await captureError(bridge.execute(command('snapshot', { tabId: privateTab.id })))).message).toBe('Private browsing is not supported.');
    const listing = await bridge.execute(command('tabs'));
    expect(listing.tabs.map((tab) => tab.url)).toEqual(['https://public.example/']);
    expect(listing.tabs[0].current).toBe(true);
    expect(listing.truncated).toBe(false);
  });

  test('a page still loading after 8 s fails with the still-loading error', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ status: 'loading' });
    const error = await captureError(bridge.execute(command('snapshot', { tabId: tab.id })));
    expect(error.message).toMatch(/^The page is still loading/);
  });

  test('download refuses non-web links', async () => {
    const { bridge } = createHarness();
    const error = await captureError(bridge.execute(command('download', { url: 'file:///etc/passwd' })));
    expect(error.message).toMatch(/^Only http\(s\) links can be downloaded/);
  });
});

describe('press key allowlist', () => {
  test('exactly the documented keys are allowed', () => {
    expect(Object.keys(ALLOWED_KEYS).sort()).toEqual(
      ['ArrowDown', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'Backspace', 'Delete', 'End', 'Enter', 'Escape', 'Home', 'PageDown', 'PageUp', 'Tab'].sort(),
    );
  });

  test('other keys, modifier combos and prototype names are refused before any input', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    await bridge.execute(command('snapshot', { tabId: tab.id }));
    for (const key of ['a', 'Meta+r', 'F5', 'toString', '__proto__', 'Control', undefined]) {
      const error = await captureError(bridge.execute(command('press', { tabId: tab.id, key })));
      expect(error.message).toBe('Unsupported key.');
    }
    expect(fake.cdpCalls('Input.dispatchKeyEvent')).toHaveLength(0);
  });

  test('Enter, Backspace and Delete need a snapshot of the current page first', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    for (const key of ['Enter', 'Backspace', 'Delete']) {
      const error = await captureError(bridge.execute(command('press', { tabId: tab.id, key })));
      expect(error.message).toBe('Take a snapshot of this page before pressing a key.');
    }
    // Tab needs no snapshot.
    expect((await bridge.execute(command('press', { tabId: tab.id, key: 'Tab' }))).done).toBe(true);
    await bridge.execute(command('snapshot', { tabId: tab.id }));
    const result = await bridge.execute(command('press', { tabId: tab.id, key: 'Enter' }));
    expect(result.done).toBe(true);
    const keyDown = fake.cdpCalls('Input.dispatchKeyEvent').find((entry) => entry.params.key === 'Enter' && entry.params.type === 'keyDown');
    expect(keyDown.params.windowsVirtualKeyCode).toBe(13);
    // After a navigation the snapshot no longer counts.
    fake.navigate(tab.id, 'https://example.com/next');
    expect((await captureError(bridge.execute(command('press', { tabId: tab.id, key: 'Enter' })))).message).toBe('Take a snapshot of this page before pressing a key.');
  });

  test('a query snapshot does not unlock Enter', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    await bridge.execute(command('snapshot', { tabId: tab.id, query: 'go' }));
    expect((await captureError(bridge.execute(command('press', { tabId: tab.id, key: 'Enter' })))).message).toBe('Take a snapshot of this page before pressing a key.');
  });
});

describe('coordinate actions need a screenshot of the current page', () => {
  test('click_at, hover_at and drag_at are refused before a screenshot', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    for (const operation of ['click_at', 'hover_at', 'drag_at']) {
      const error = await captureError(bridge.execute(command(operation, { tabId: tab.id, x: 10, y: 10, toX: 50, toY: 50 })));
      expect(error.message).toMatch(/^Take a screenshot of this page first/);
    }
    expect(fake.cdpCalls('Input.dispatchMouseEvent')).toHaveLength(0);
  });

  test('after a screenshot click_at clicks; after a navigation it needs a new one', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    const screenshot = await bridge.execute(command('screenshot', { tabId: tab.id }));
    expect(screenshot.imageUrl.startsWith('data:image/jpeg;base64,')).toBe(true);
    expect(screenshot.width).toBe(1000);
    const result = await bridge.execute(command('click_at', { tabId: tab.id, x: 120, y: 80 }));
    expect(result.done).toBe(true);
    const pressed = fake.cdpCalls('Input.dispatchMouseEvent').find((entry) => entry.params.type === 'mousePressed');
    expect([pressed.params.x, pressed.params.y]).toEqual([120, 80]);
    fake.navigate(tab.id, 'https://example.com/other');
    expect((await captureError(bridge.execute(command('click_at', { tabId: tab.id, x: 1, y: 1 })))).message).toMatch(/^Take a screenshot of this page first/);
  });

  test('missing coordinates are reported before anything else', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    expect((await captureError(bridge.execute(command('click_at', { tabId: tab.id, x: 5 })))).message).toBe('click_at needs x and y from the latest screenshot.');
    expect((await captureError(bridge.execute(command('drag_at', { tabId: tab.id, x: 5, y: 5 })))).message).toBe('drag_at needs toX and toY from the latest screenshot.');
  });

  test('an oversized screenshot is refused', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    fake.cdpOverrides['Page.captureScreenshot'] = () => ({ data: 'A'.repeat(750_001) });
    expect((await captureError(bridge.execute(command('screenshot', { tabId: tab.id })))).message).toBe('Screenshot exceeds the transport limit. Use snapshot.');
  });
});

describe('clicks', () => {
  test('an obscured element needs dismiss:true; with it Escape and then the close button are tried', async () => {
    const { bridge, fake } = createHarness();
    let coverStillThere = true;
    let dismissCalls = 0;
    const tab = fake.addTab({
      page: {
        pageFunctionHandlers: {
          clickTargetInPage: () => (coverStillThere ? { obscured: { role: 'dialog', name: 'Cookies' } } : { x: 40, y: 40 }),
          dismissTargetInPage: () => {
            dismissCalls += 1;
            coverStillThere = false;
            return { x: 300, y: 500, label: 'Reject all' };
          },
        },
      },
    });
    await bridge.execute(command('snapshot', { tabId: tab.id }));
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    const goRef = snapshot.nodes.find((node) => node.name === 'Go').ref;
    const refused = await captureError(bridge.execute(command('click', { tabId: tab.id, ref: goRef })));
    expect(refused.message).toBe('Element is obscured by dialog "Cookies". Retry the click with dismiss:true, or scroll first.');
    const result = await bridge.execute(command('click', { tabId: tab.id, ref: goRef, dismiss: true }));
    expect(result.dismissed).toBe('Reject all');
    expect(dismissCalls).toBe(1);
    const escapes = fake.cdpCalls('Input.dispatchKeyEvent').filter((entry) => entry.params.key === 'Escape');
    expect(escapes.length).toBeGreaterThan(0);
    const presses = fake.cdpCalls('Input.dispatchMouseEvent').filter((entry) => entry.params.type === 'mousePressed').map((entry) => [entry.params.x, entry.params.y]);
    expect(presses).toEqual([[300, 500], [40, 40]]);
  });

  test('click-target errors map to the not-clickable family of messages', async () => {
    const { bridge, fake } = createHarness();
    let clickTarget = { error: 'invisible' };
    const tab = fake.addTab({ page: { pageFunctionHandlers: { clickTargetInPage: () => clickTarget } } });
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    const goRef = snapshot.nodes.find((node) => node.name === 'Go').ref;
    const expectations = [
      [{ error: 'invisible' }, /^Element is not visible/],
      [{ error: 'offScreen', detail: 'far right' }, /^Element is off-screen: far right/],
      [{ error: 'outsidePage' }, /^Element is outside the visible page/],
      [{ error: 'noArea' }, /^The tab has no visible area/],
      [{ error: 'notClickable' }, /^Element is not clickable\.$/],
    ];
    for (const [target, pattern] of expectations) {
      clickTarget = target;
      expect((await captureError(bridge.execute(command('click', { tabId: tab.id, ref: goRef })))).message).toMatch(pattern);
    }
  });
});
