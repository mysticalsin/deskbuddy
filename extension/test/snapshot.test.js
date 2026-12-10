import { describe, test, expect } from 'bun:test';
import { createHarness, command, captureError, buildAXTree } from './fakeChrome.js';
import { selectAccessibilityNodes, applyVisibilityAndBudget, placementFromQuads, SNAPSHOT_BASE_NOTE } from '../src/snapshot.js';
import { ModelView, renderNodeLine, diffLines } from '../src/modelView.js';

const SHOP_TREE = buildAXTree({
  role: 'RootWebArea',
  name: 'Shop',
  backendId: 1,
  children: [
    { role: 'generic', name: '', backendId: 10, children: [{ role: 'searchbox', name: 'Search', backendId: 2, props: { focused: true, required: true } }] },
    { role: 'button', name: 'Go', backendId: 3, props: { disabled: false } },
    { role: 'heading', name: 'Deals', backendId: 4, children: [{ role: 'StaticText', name: 'Deals', backendId: 40 }] },
    { role: 'paragraph', name: '', backendId: 5, children: [{ role: 'StaticText', name: '  Fresh   milk  ', backendId: 50 }, { role: 'InlineTextBox', name: 'Fresh milk', backendId: 51 }] },
    { role: 'checkbox', name: 'Organic only', backendId: 6, props: { checked: 'mixed' } },
    { role: 'link', name: 'Hidden promo', backendId: 7 },
    { role: 'button', name: 'Ignored', backendId: 8, ignored: true },
  ],
});

describe('accessibility node selection', () => {
  test('skips ignored nodes, text boxes, unnamed containers and text repeating its parent', () => {
    const roles = selectAccessibilityNodes(SHOP_TREE).map((item) => `${item.role}:${item.name}`);
    expect(roles).toEqual(['RootWebArea:Shop', 'searchbox:Search', 'button:Go', 'heading:Deals', 'StaticText:Fresh milk', 'checkbox:Organic only', 'link:Hidden promo']);
  });

  test('query keeps nodes whose name contains it or whose role equals it', () => {
    expect(selectAccessibilityNodes(SHOP_TREE, { query: 'button' }).map((item) => item.name)).toEqual(['Go']);
    expect(selectAccessibilityNodes(SHOP_TREE, { query: 'milk' }).map((item) => item.name)).toEqual(['Fresh milk']);
  });

  test('interactive keeps actionable roles plus the root and headings', () => {
    expect(selectAccessibilityNodes(SHOP_TREE, { interactive: true }).map((item) => item.role)).toEqual(['RootWebArea', 'searchbox', 'button', 'heading', 'checkbox', 'link']);
  });

  test('names are capped at 1200 characters', () => {
    const longTree = buildAXTree({ role: 'RootWebArea', name: 'x'.repeat(5000), backendId: 1 });
    expect(selectAccessibilityNodes(longTree)[0].name.length).toBe(1200);
  });

  test('hidden actionable nodes are dropped, labelled form controls stay', () => {
    const items = selectAccessibilityNodes(SHOP_TREE);
    const viewport = { pageX: 0, pageY: 0, clientWidth: 1000, clientHeight: 800 };
    const tinyQuad = [[0, 0, 1, 0, 1, 1, 0, 1]];
    const placements = new Map([
      [7, placementFromQuads(tinyQuad, viewport)],
      [6, placementFromQuads(tinyQuad, viewport)],
      [3, placementFromQuads([[10, 10, 50, 10, 50, 30, 10, 30]], viewport)],
    ]);
    const budgeted = applyVisibilityAndBudget(items, placements, 800);
    expect(budgeted.items.map((item) => item.name)).not.toContain('Hidden promo');
    expect(budgeted.items.map((item) => item.name)).toContain('Organic only');
    expect(budgeted.droppedHiddenCount).toBe(1);
    expect(budgeted.truncated).toBe(false);
  });

  test('a box entirely above the page is hidden; one below the fold is not', () => {
    const viewport = { pageX: 0, pageY: 0, clientWidth: 1000, clientHeight: 800 };
    expect(placementFromQuads([[10, -200, 50, -200, 50, -150, 10, -150]], viewport).hidden).toBe(true);
    const below = placementFromQuads([[10, 2000, 50, 2000, 50, 2040, 10, 2040]], viewport);
    expect(below.hidden).toBe(false);
    expect(below.distance).toBe(1200);
  });

  test('over 600 nodes keeps the root and the nodes nearest the viewport, in document order', () => {
    const children = Array.from({ length: 1000 }, (unused, position) => ({ role: 'link', name: `Item ${position}`, backendId: 1000 + position }));
    const items = selectAccessibilityNodes(buildAXTree({ role: 'RootWebArea', name: 'Long', backendId: 1, children }));
    const viewport = { pageX: 0, pageY: 0, clientWidth: 1000, clientHeight: 800 };
    // Items are 40 px apart; the first 20 are on screen, later ones farther away.
    const placements = new Map(children.map((child, position) => [child.backendId, placementFromQuads([[0, position * 40, 100, position * 40, 100, position * 40 + 30, 0, position * 40 + 30]], viewport)]));
    const budgeted = applyVisibilityAndBudget(items, placements, 800);
    expect(budgeted.items).toHaveLength(600);
    expect(budgeted.truncated).toBe(true);
    expect(budgeted.nearFirst).toBe(true);
    expect(budgeted.items[0].role).toBe('RootWebArea');
    expect(budgeted.items[1].name).toBe('Item 0');
    expect(budgeted.items.at(-1).name).toBe('Item 598');
  });

  test('the byte budget caps very long names too', () => {
    const children = Array.from({ length: 700 }, (unused, position) => ({ role: 'link', name: `${position} ${'w'.repeat(1190)}`, backendId: 1000 + position }));
    const items = selectAccessibilityNodes(buildAXTree({ role: 'RootWebArea', name: 'Long', backendId: 1, children }));
    const budgeted = applyVisibilityAndBudget(items, new Map(), 800);
    const totalBytes = budgeted.items.reduce((sum, item) => sum + JSON.stringify({ role: item.role, name: item.name, ref: 'e000000' }).length + 1, 0);
    expect(totalBytes).toBeLessThanOrEqual(640000);
    expect(budgeted.items.length).toBeLessThan(600);
  });
});

describe('snapshot operation and refs', () => {
  test('returns nodes with refs, states, and the untrusted-content note', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ url: 'https://shop.example/', title: 'Shop', page: { axNodes: SHOP_TREE } });
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    expect(snapshot.url).toBe('https://shop.example/');
    expect(snapshot.note.startsWith(SNAPSHOT_BASE_NOTE)).toBe(true);
    const searchbox = snapshot.nodes.find((node) => node.role === 'searchbox');
    expect(searchbox).toEqual({ role: 'searchbox', name: 'Search', focused: true, required: true, ref: searchbox.ref });
    expect(searchbox.ref).toMatch(/^e\d+$/);
    // Text nodes never get refs, and no node carries a field value.
    expect(snapshot.nodes.find((node) => node.role === 'StaticText').ref).toBeUndefined();
    expect(snapshot.nodes.every((node) => !('value' in node))).toBe(true);
  });

  test('a node keeps its ref across snapshots of one document; refs are never reused across tabs', async () => {
    const { bridge, fake } = createHarness();
    const firstTab = fake.addTab({ page: { axNodes: SHOP_TREE } });
    const secondTab = fake.addTab({ page: { axNodes: SHOP_TREE } });
    const first = await bridge.execute(command('snapshot', { tabId: firstTab.id }));
    const again = await bridge.execute(command('snapshot', { tabId: firstTab.id }));
    expect(again.nodes.map((node) => node.ref)).toEqual(first.nodes.map((node) => node.ref));
    const other = await bridge.execute(command('snapshot', { tabId: secondTab.id }));
    const firstRefs = new Set(first.nodes.map((node) => node.ref).filter(Boolean));
    expect(other.nodes.some((node) => node.ref && firstRefs.has(node.ref))).toBe(false);
    // A ref from another tab is unknown here.
    const goRef = first.nodes.find((node) => node.name === 'Go').ref;
    const error = await captureError(bridge.execute(command('click', { tabId: secondTab.id, ref: goRef })));
    expect(error.message).toBe('Stale or unknown reference. Take a new snapshot.');
  });

  test('after a main-frame navigation old refs are stale; a subframe navigation keeps them', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ page: { axNodes: SHOP_TREE } });
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    const goRef = snapshot.nodes.find((node) => node.name === 'Go').ref;

    bridge.handleDebuggerEvent({ tabId: tab.id }, 'Page.frameNavigated', { frame: { id: 'ad-frame', parentId: 'main-frame' } });
    const clickResult = await bridge.execute(command('click', { tabId: tab.id, ref: goRef }));
    expect(clickResult.done).toBe(true);

    fake.navigate(tab.id, 'https://example.com/other');
    const error = await captureError(bridge.execute(command('click', { tabId: tab.id, ref: goRef })));
    expect(error.message).toBe('Stale or unknown reference. Take a new snapshot.');
  });

  test('SPA route changes and tab URL updates also retire refs', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ page: { axNodes: SHOP_TREE } });
    let snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    let goRef = snapshot.nodes.find((node) => node.name === 'Go').ref;
    bridge.handleDebuggerEvent({ tabId: tab.id }, 'Page.navigatedWithinDocument', { frameId: 'main-frame', url: 'https://example.com/#cart' });
    expect((await captureError(bridge.execute(command('click', { tabId: tab.id, ref: goRef })))).message).toMatch(/^Stale or unknown reference/);

    snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    goRef = snapshot.nodes.find((node) => node.name === 'Go').ref;
    bridge.handleTabUpdated(tab.id, { status: 'loading' });
    expect((await captureError(bridge.execute(command('click', { tabId: tab.id, ref: goRef })))).message).toMatch(/^Stale or unknown reference/);
  });

  test('a ref whose DOM node is gone reports that it disappeared', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ page: { axNodes: SHOP_TREE } });
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    fake.cdpOverrides['DOM.resolveNode'] = () => {
      throw new Error('No node with given id found');
    };
    const error = await captureError(bridge.execute(command('click', { tabId: tab.id, ref: snapshot.nodes.find((node) => node.name === 'Go').ref })));
    expect(error.message).toBe('Element disappeared from the page. Take a new snapshot.');
  });

  test('a page that changes during observation is retried once after it loads', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab({ page: { axNodes: SHOP_TREE } });
    let treeReads = 0;
    fake.cdpOverrides['Accessibility.getFullAXTree'] = (params, tabId) => {
      treeReads += 1;
      if (treeReads === 1) bridge.handleDebuggerEvent({ tabId }, 'Page.frameNavigated', { frame: { id: 'main-frame' } });
      return undefined;
    };
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    expect(treeReads).toBe(2);
    expect(snapshot.nodes.length).toBeGreaterThan(0);
  });

  test('a frozen tab fails with "did not respond in time" instead of hanging', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    fake.cdpOverrides['Accessibility.getFullAXTree'] = () => new Promise(() => {});
    const error = await captureError(bridge.execute(command('snapshot', { tabId: tab.id })));
    expect(error.message).toMatch(/^The page did not respond in time/);
  });
});

describe('model text view', () => {
  test('one line per node: role, name, states, ref', () => {
    expect(renderNodeLine({ role: 'button', name: 'Save', disabled: true, ref: 'e12' })).toBe('button: Save (disabled) [e12]');
    expect(renderNodeLine({ role: 'checkbox', name: 'Organic', checked: 'mixed', ref: 'e3' })).toBe('checkbox: Organic (checked=mixed) [e3]');
    expect(renderNodeLine({ role: 'StaticText', name: ' Fresh \n milk ' })).toBe('text: Fresh milk');
    expect(renderNodeLine({ role: 'RootWebArea', name: '', ref: 'e1' })).toBe('RootWebArea [e1]');
    expect(renderNodeLine({ role: 'tab', name: 'Specs', selected: 'true', ref: 'e4' })).toBe('tab: Specs (selected) [e4]');
  });

  test('a top-level snapshot becomes elements text and becomes the diff base', async () => {
    const { bridge, fake } = createHarness();
    const modelView = new ModelView();
    const tab = fake.addTab({ url: 'https://shop.example/', title: 'Shop', page: { axNodes: SHOP_TREE } });
    const request = command('snapshot', { tabId: tab.id });
    const view = modelView.forModel(await bridge.execute(request), request);
    expect(Object.keys(view).sort()).toEqual(['elements', 'note', 'title', 'truncated', 'url']);
    const lines = view.elements.split('\n');
    expect(lines[0]).toMatch(/^RootWebArea: Shop \[e\d+\]$/);
    expect(lines[1]).toMatch(/^searchbox: Search \(focused\) \(required\) \[e\d+\]$/);
    expect(lines).toContain('text: Fresh milk');

    // The next action's snapshot is a diff against it.
    const scrollRequest = command('scroll', { tabId: tab.id, direction: 'down' });
    const scrollView = modelView.forModel(await bridge.execute(scrollRequest), scrollRequest);
    expect(scrollView.snapshot.unchanged).toBe(true);
    expect(scrollView.snapshot.elements).toBeUndefined();
  });

  test('small changes come back as added/removed; a query snapshot is not stored as the base', () => {
    const modelView = new ModelView();
    const baseNodes = Array.from({ length: 30 }, (unused, position) => ({ role: 'link', name: `Row ${position}`, ref: `e${position + 1}` }));
    modelView.forModel({ url: 'https://a.example/', title: 'A', nodes: baseNodes, truncated: false, note: 'n' }, { operation: 'snapshot', tabId: 9 });
    const partial = modelView.forModel({ url: 'https://a.example/', title: 'A', nodes: [baseNodes[0]], truncated: false, note: 'n', partial: true }, { operation: 'snapshot', tabId: 9 });
    expect(partial.elements).toBe('link: Row 0 [e1]');

    const changedNodes = [...baseNodes.slice(0, 29), { role: 'button', name: 'Checkout', ref: 'e99' }];
    const view = modelView.forModel({ done: true, snapshot: { url: 'https://a.example/', title: 'A', nodes: changedNodes, truncated: false, note: 'n' } }, { operation: 'click', tabId: 9 });
    expect(view.snapshot.added).toEqual(['button: Checkout [e99]']);
    expect(view.snapshot.removed).toEqual(['link: Row 29 [e30]']);
    expect(view.snapshot.note).toContain('29 other elements as before, refs unchanged');
  });

  test('a different URL or a large change returns the full elements', () => {
    const modelView = new ModelView();
    const nodes = Array.from({ length: 10 }, (unused, position) => ({ role: 'link', name: `Row ${position}`, ref: `e${position + 1}` }));
    modelView.forModel({ url: 'https://a.example/', title: 'A', nodes, note: 'n' }, { operation: 'snapshot', tabId: 3 });
    const otherPage = modelView.forModel({ snapshot: { url: 'https://a.example/next', title: 'B', nodes, note: 'n' } }, { operation: 'click', tabId: 3 });
    expect(typeof otherPage.snapshot.elements).toBe('string');
    const mostlyNew = Array.from({ length: 10 }, (unused, position) => ({ role: 'button', name: `New ${position}`, ref: `e${position + 50}` }));
    const bigChange = modelView.forModel({ snapshot: { url: 'https://a.example/next', title: 'B', nodes: mostlyNew, note: 'n' } }, { operation: 'click', tabId: 3 });
    expect(bigChange.snapshot.elements.split('\n')).toHaveLength(10);
  });

  test('diffLines counts repeated lines as a multiset', () => {
    expect(diffLines(['a', 'a', 'b'], ['a', 'b', 'b'])).toEqual({ added: ['b'], removed: ['a'], unchangedCount: 2 });
  });
});
