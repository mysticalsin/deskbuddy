import { describe, test, expect } from 'bun:test';
import { createHarness, command, captureError, buildAXTree } from './fakeChrome.js';
import { validateBatch, stepsNotRunSuffix } from '../src/batch.js';

function validationError(batchTabId, steps) {
  try {
    validateBatch(batchTabId, steps);
  } catch (error) {
    return error.message;
  }
  return null;
}

describe('batch validation (nothing runs when it fails)', () => {
  test('needs 1 to 20 steps', () => {
    expect(validationError(5, [])).toBe('batch needs 1 to 20 steps.');
    expect(validationError(5, undefined)).toBe('batch needs 1 to 20 steps.');
    expect(validationError(5, Array.from({ length: 21 }, () => ({ operation: 'scroll', direction: 'down' })))).toBe('batch needs 1 to 20 steps.');
    expect(validationError(5, Array.from({ length: 20 }, () => ({ operation: 'scroll', direction: 'down' })))).toBeNull();
  });

  test('every step operation must be a batch operation', () => {
    expect(validationError(5, [{ operation: 'click', ref: 'e1' }, { operation: 'javascript', code: '1' }])).toBe(
      'Step 2: a batch step can be open, click, fill, press, scroll, wait_for, back or upload. Nothing ran.',
    );
    expect(validationError(5, [{ operation: 'screenshot' }])).toMatch(/^Step 1: a batch step can be/);
  });

  test('a step tabId must equal the batch tabId', () => {
    expect(validationError(5, [{ operation: 'click', ref: 'e1', tabId: 5 }])).toBeNull();
    expect(validationError(5, [{ operation: 'click', ref: 'e1' }, { operation: 'click', ref: 'e2', tabId: 6 }])).toBe(
      "Step 2: steps run in the batch's tab, so leave tabId out or use 5. Nothing ran.",
    );
  });

  test('without a tabId, step 1 must be open and no later step may open a new tab', () => {
    expect(validationError(undefined, [{ operation: 'click', ref: 'e1' }])).toBe('batch needs a tabId, or an open step first.');
    expect(validationError(undefined, [{ operation: 'open', url: 'https://a.example/' }, { operation: 'open', url: 'https://b.example/' }])).toMatch(
      /^Step 2: only the first step can open a new tab/,
    );
    expect(validationError(undefined, [{ operation: 'open', url: 'https://a.example/' }, { operation: 'click', ref: 'e1' }])).toBeNull();
    // With a tabId, open navigates in place and may appear anywhere.
    expect(validationError(5, [{ operation: 'click', ref: 'e1' }, { operation: 'open', url: 'https://b.example/' }])).toBeNull();
  });

  test('the not-run suffix names the remaining steps', () => {
    expect(stepsNotRunSuffix(3, 5)).toBe(' Steps 3-5 did not run.');
    expect(stepsNotRunSuffix(5, 5)).toBe(' Step 5 did not run.');
    expect(stepsNotRunSuffix(6, 5)).toBe('');
  });

  test('an invalid batch sends no input to the page', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    const error = await captureError(bridge.execute(command('batch', { tabId: tab.id, steps: [{ operation: 'scroll', direction: 'down' }, { operation: 'close' }] })));
    expect(error.message).toMatch(/Nothing ran\.$/);
    expect(fake.cdpCalls('Input.dispatchMouseEvent')).toHaveLength(0);
  });
});

describe('batch execution', () => {
  test('stops at the first error with "Step N (op) failed:" and lists the steps that did not run', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    await bridge.execute(command('snapshot', { tabId: tab.id }));
    const result = await bridge.execute(
      command('batch', {
        tabId: tab.id,
        steps: [
          { operation: 'scroll', direction: 'down' },
          { operation: 'click', ref: 'e999' },
          { operation: 'scroll', direction: 'up' },
          { operation: 'scroll', direction: 'up' },
        ],
      }),
    );
    expect(result.error).toBe('Step 2 (click) failed: Stale or unknown reference. Take a new snapshot. Steps 3-4 did not run.');
    expect(result.steps).toEqual([{ operation: 'scroll', done: true }]);
    // The batch still ends with a snapshot.
    expect(Array.isArray(result.snapshot.nodes)).toBe(true);
    const wheelEvents = fake.cdpCalls('Input.dispatchMouseEvent').filter((entry) => entry.params.type === 'mouseWheel');
    expect(wheelEvents).toHaveLength(1);
  });

  test('a failing last step has no not-run suffix', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    const result = await bridge.execute(command('batch', { tabId: tab.id, steps: [{ operation: 'scroll', direction: 'down' }, { operation: 'scroll', direction: 'sideways' }] }));
    expect(result.error).toBe('Step 2 (scroll) failed: Scroll direction must be up or down.');
  });

  test('a step that opens a dialog stops the batch', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({
      page: {
        onInput: (method, params, tabId) => {
          if (method === 'Input.dispatchMouseEvent' && params.type === 'mouseReleased') {
            bridge.handleDebuggerEvent({ tabId }, 'Page.javascriptDialogOpening', { type: 'confirm', message: 'Delete everything?' });
          }
        },
      },
    });
    await bridge.execute(command('snapshot', { tabId: tab.id }));
    const result = await bridge.execute(command('batch', { tabId: tab.id, steps: [{ operation: 'click', ref: 'e2' }, { operation: 'scroll', direction: 'down' }] }));
    expect(result.steps[0].dialog).toEqual({ type: 'confirm', message: 'Delete everything?' });
    expect(result.note).toBe('Stopped after step 1 because a page dialog opened. Step 2 did not run.');
    expect(result.snapshot.dialog).toEqual({ type: 'confirm', message: 'Delete everything?' });
    // While the dialog is open, other operations are refused until it is answered.
    const blocked = await captureError(bridge.execute(command('scroll', { tabId: tab.id, direction: 'down' })));
    expect(blocked.message).toMatch(/^A page dialog is open \(confirm: "Delete everything\?"\)/);
    const answered = await bridge.execute(command('dialog', { tabId: tab.id, accept: false }));
    expect(answered.done).toBe(true);
    expect(fake.cdpCalls('Page.handleJavaScriptDialog')[0].params).toEqual({ accept: false });
  });

  test('a single action that fails throws the plain message (no "Step 1" wrapper)', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    const error = await captureError(bridge.execute(command('click', { tabId: tab.id, ref: 'e1' })));
    expect(error.message).toBe('Stale or unknown reference. Take a new snapshot.');
  });

  test('a single action result is flattened with its snapshot', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    const result = await bridge.execute(command('scroll', { tabId: tab.id, direction: 'down' }));
    expect(result.done).toBe(true);
    expect(result.operation).toBeUndefined();
    expect(result.snapshot.url).toBe('https://example.com/');
  });

  test('open without a tabId opens an unfocused tab in the owner group and snapshots it', async () => {
    const { bridge, fake } = createHarness();
    fake.addTab({ url: 'https://news.example/', active: true });
    const result = await bridge.execute(command('open', { url: 'https://shop.example/', groupTitle: 'Weekly groceries' }));
    const openedTab = fake.tabsById.get(result.tabId);
    expect(openedTab.active).toBe(false);
    expect(openedTab.url).toBe('https://shop.example/');
    const group = fake.groupsById.get(openedTab.groupId);
    expect(group.title).toBe('Weekly groceries');
    expect(group.color).toBe('blue');
    expect(bridge.ownedTabs.get(result.tabId)).toBe('job-1');
    expect(result.snapshot.nodes.length).toBeGreaterThan(0);
  });

  test('a wait_for that times out stops the batch with its own message', async () => {
    const { bridge, fake, clock } = createHarness();
    const tab = fake.addTab({ page: { bodyText: '' } });
    const result = await bridge.execute(
      command('batch', {
        tabId: tab.id,
        steps: [
          { operation: 'scroll', direction: 'down' },
          { operation: 'wait_for', text: 'never', timeout: 25, gone: false },
          { operation: 'scroll', direction: 'down' },
        ],
      }),
    );
    expect(result.error).toMatch(/^Step 2 \(wait_for\) failed: Waited \d+ s, but "never" did not appear\. The page is at https:\/\/example\.com\/\./);
    expect(result.error.endsWith('Step 3 did not run.')).toBe(true);
    expect(clock.now()).toBeGreaterThan(1_000_000);
  });

  test('a step still running at the step deadline fails as an action timeout', async () => {
    const { bridge, fake, clock } = createHarness();
    const startedAt = clock.now();
    const tab = fake.addTab({ page: { bodyText: 'loading' } });
    const page = fake.pagesByTab.get(tab.id);
    // Two waits (each capped at 20 s) bring the batch just before its 27 s
    // step deadline (30 s budget - 3 s reserve)...
    clock.setTimer(() => {
      page.bodyText = 'alpha';
    }, 15_000);
    clock.setTimer(() => {
      page.bodyText = 'alpha results ready';
    }, 26_500);
    // ...and from then on the DOM never goes quiet, so the scroll's quiet wait runs past it.
    page.pageFunctionHandlers.quietProbeInPage = () => ({ idleMs: page.bodyText.includes('results') ? 0 : 5000, ready: true });
    const result = await bridge.execute(
      command('batch', {
        tabId: tab.id,
        steps: [
          { operation: 'wait_for', text: 'alpha', timeout: 20 },
          { operation: 'wait_for', text: 'results', timeout: 20 },
          { operation: 'scroll', direction: 'down' },
          { operation: 'scroll', direction: 'down' },
        ],
      }),
    );
    expect(result.steps.map((step) => step.found)).toEqual([true, true]);
    expect(result.error).toBe('Step 3 (scroll) failed: The action ran out of time. It may or may not have happened; take a snapshot before repeating it. Step 4 did not run.');
    expect(clock.now() - startedAt).toBeGreaterThanOrEqual(27_000);
  });

  test('refs retired by a navigation inside the batch give the changed-page error', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({
      page: {
        axNodes: buildAXTree({ role: 'RootWebArea', name: 'Home', backendId: 1, children: [{ role: 'link', name: 'Next', backendId: 2 }, { role: 'button', name: 'Buy', backendId: 3 }] }),
        onInput: (method, params, tabId) => {
          if (method === 'Input.dispatchMouseEvent' && params.type === 'mouseReleased') fake.navigate(tabId, 'https://example.com/next');
        },
      },
    });
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    const buyRef = snapshot.nodes.find((node) => node.name === 'Buy').ref;
    const nextRef = snapshot.nodes.find((node) => node.name === 'Next').ref;
    const result = await bridge.execute(command('batch', { tabId: tab.id, steps: [{ operation: 'click', ref: nextRef }, { operation: 'click', ref: buyRef }] }));
    expect(result.steps[0].navigated).toBe(true);
    expect(result.steps[0].url).toBe('https://example.com/next');
    expect(result.error).toBe('Step 2 (click) failed: The page changed after an earlier step, so this reference no longer applies. Take a new snapshot.');
  });
});
