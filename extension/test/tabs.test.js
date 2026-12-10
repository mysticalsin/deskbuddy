import { describe, test, expect } from 'bun:test';
import { createHarness, command, captureError } from './fakeChrome.js';
import { STORAGE_KEYS } from '../src/limits.js';

async function openTab(bridge, url, task = 'job-1/1', fields = {}) {
  const result = await bridge.execute(command('open', { url, ...fields }, task));
  return result.tabId;
}

describe('keep and close ownership', () => {
  test('keep needs why: result or waiting', async () => {
    const { bridge } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/');
    expect((await captureError(bridge.execute(command('keep', { tabId, why: 'forever' })))).message).toBe('keep needs why: "result" or "waiting".');
    expect(await bridge.execute(command('keep', { tabId, why: 'result' }))).toEqual({ kept: true, tabId, why: 'result' });
  });

  test('only tabs this owner opened can be kept or closed', async () => {
    const { bridge, fake } = createHarness();
    const usersTab = fake.addTab({ url: 'https://mail.example/' });
    const otherJobsTabId = await openTab(bridge, 'https://b.example/', 'job-2/1');
    expect((await captureError(bridge.execute(command('keep', { tabId: usersTab.id, why: 'result' })))).message).toBe('Only a tab you opened can be kept.');
    expect((await captureError(bridge.execute(command('close', { tabId: usersTab.id })))).message).toBe('Only a tab this Deskbuddy job opened can be closed.');
    expect((await captureError(bridge.execute(command('close', { tabId: otherJobsTabId })))).message).toBe('Only a tab this Deskbuddy job opened can be closed.');
    expect(fake.tabsById.has(usersTab.id)).toBe(true);
    expect(fake.tabsById.has(otherJobsTabId)).toBe(true);
  });

  test("keeping the user's own (claimed) tab is a no-op with a note", async () => {
    const { bridge, fake } = createHarness();
    const usersTab = fake.addTab({ url: 'https://mail.example/', active: true });
    // Scrolling the user's current tab claims it.
    await bridge.execute(command('scroll', { tabId: usersTab.id, direction: 'down' }));
    expect(bridge.claims.get(usersTab.id).owner).toBe('job-1');
    expect(await bridge.execute(command('keep', { tabId: usersTab.id, why: 'result' }))).toEqual({ kept: true, tabId: usersTab.id, note: "This is the user's own tab: it always stays open." });
  });

  test('close detaches first, closes the tab, and forgets it', async () => {
    const { bridge, fake } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/');
    expect(fake.attachedTabIds.has(tabId)).toBe(true);
    expect(await bridge.execute(command('close', { tabId }))).toEqual({ closed: true, tabId });
    expect(fake.tabsById.has(tabId)).toBe(false);
    expect(fake.attachedTabIds.has(tabId)).toBe(false);
    expect(bridge.ownedTabs.has(tabId)).toBe(false);
    const stored = await fake.chrome.storage.session.get(STORAGE_KEYS.tabState);
    expect(stored[STORAGE_KEYS.tabState].owned).toEqual([]);
  });

  test("navigating with open+tabId works only on a tab the job already had", async () => {
    const { bridge, fake } = createHarness();
    const usersTab = fake.addTab({ url: 'https://mail.example/' });
    expect((await captureError(bridge.execute(command('open', { tabId: usersTab.id, url: 'https://evil.example/' })))).message).toMatch(/^Only a tab this Deskbuddy job opened or is working in can be navigated/);
    expect(fake.tabsById.get(usersTab.id).url).toBe('https://mail.example/');
    const ownTabId = await openTab(bridge, 'https://a.example/');
    const navigated = await bridge.execute(command('open', { tabId: ownTabId, url: 'https://a.example/page2' }));
    expect(navigated.url).toBe('https://a.example/page2');
  });

  test('a tab held by another running job is refused; once that job ends it is free', async () => {
    const { bridge } = createHarness();
    const otherTabId = await openTab(bridge, 'https://b.example/', 'job-2/1', { groupTitle: 'Book flights' });
    const error = await captureError(bridge.execute(command('snapshot', { tabId: otherTabId })));
    expect(error.message).toBe('This tab belongs to another running job ("Book flights"). Leave it alone and open your own tab.');
    await bridge.execute(command('end', { tidy: false }, 'job-2/1'));
    const snapshot = await bridge.execute(command('snapshot', { tabId: otherTabId }));
    expect(snapshot.nodes.length).toBeGreaterThan(0);
  });
});

describe('end of turn', () => {
  test('tidy end closes unkept tabs, keeps kept ones, folds the group and detaches', async () => {
    const { bridge, fake } = createHarness();
    fake.addTab({ url: 'https://news.example/', active: true });
    const scratchTabId = await openTab(bridge, 'https://a.example/');
    const resultTabId = await openTab(bridge, 'https://b.example/');
    await bridge.execute(command('keep', { tabId: resultTabId, why: 'result' }));
    const groupId = fake.tabsById.get(resultTabId).groupId;
    const endResult = await bridge.execute(command('end', { tidy: true }));
    expect(endResult).toEqual({ ended: true, closed: [scratchTabId] });
    expect(fake.tabsById.has(resultTabId)).toBe(true);
    expect(fake.groupsById.get(groupId).collapsed).toBe(true);
    expect(fake.attachedTabIds.size).toBe(0);
  });

  test('a keep lasts one turn: the next turn of the same owner clears it', async () => {
    const { bridge, fake } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/', 'job-1/1');
    await bridge.execute(command('keep', { tabId, why: 'waiting' }, 'job-1/1'));
    await bridge.execute(command('end', { tidy: true }, 'job-1/1'));
    expect(fake.tabsById.has(tabId)).toBe(true);
    // Turn 2 uses Chrome but does not renew the keep: its tidy end closes the tab.
    await bridge.execute(command('tabs', {}, 'job-1/2'));
    expect(bridge.keptTabs.has(tabId)).toBe(false);
    const endResult = await bridge.execute(command('end', { tidy: true }, 'job-1/2'));
    expect(endResult.closed).toEqual([tabId]);
  });

  test('another owner starting a turn does not clear this owner\'s keeps', async () => {
    const { bridge } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/', 'job-1/1');
    await bridge.execute(command('keep', { tabId, why: 'result' }, 'job-1/1'));
    await bridge.execute(command('tabs', {}, 'job-2/1'));
    expect(bridge.keptTabs.get(tabId).owner).toBe('job-1');
  });

  test('tidy never closes the tab the user is looking at or one dragged out of the group', async () => {
    const { bridge, fake } = createHarness();
    const watchedTabId = await openTab(bridge, 'https://a.example/');
    const draggedTabId = await openTab(bridge, 'https://b.example/');
    await fake.chrome.tabs.update(watchedTabId, { active: true });
    fake.tabsById.get(draggedTabId).groupId = -1;
    const endResult = await bridge.execute(command('end', { tidy: true }));
    expect(endResult.closed).toEqual([]);
    expect(fake.tabsById.has(watchedTabId)).toBe(true);
    expect(fake.tabsById.has(draggedTabId)).toBe(true);
    // Both are handed to the user.
    expect(bridge.ownedTabs.size).toBe(0);
  });

  test('a turn that never used Chrome closes nothing at its end', async () => {
    const { bridge, fake } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/', 'job-1/1');
    await bridge.execute(command('end', { tidy: false }, 'job-1/1'));
    // job-1/2 only staged a file chunk (bookkeeping, not "using Chrome").
    await bridge.execute(command('stage_file', { stageId: 's', fileIndex: 0, name: 'a.txt', mimeType: 'text/plain', size: 1, lastModified: 0, index: 0, total: 1, data: 'YQ==' }, 'job-1/2'));
    const endResult = await bridge.execute(command('end', { tidy: true }, 'job-1/2'));
    expect(endResult.closed).toEqual([]);
    expect(fake.tabsById.has(tabId)).toBe(true);
  });

  test('timeout end (tidy:false) only detaches: tabs stay owned for a later tidy', async () => {
    const { bridge, fake } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/');
    const endResult = await bridge.execute(command('end', { tidy: false }));
    expect(endResult).toEqual({ ended: true, closed: [] });
    expect(fake.tabsById.has(tabId)).toBe(true);
    expect(fake.attachedTabIds.has(tabId)).toBe(false);
    expect(bridge.ownedTabs.get(tabId)).toBe('job-1');
  });

  test('stop with hand-over disowns the tabs so nothing ever closes them', async () => {
    const { bridge, fake } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/');
    await bridge.execute(command('keep', { tabId, why: 'result' }));
    await bridge.stop('the user pressed Stop in the extension', { handOver: true });
    expect(bridge.ownedTabs.size).toBe(0);
    expect(bridge.keptTabs.size).toBe(0);
    const sweep = await bridge.execute({ operation: 'sweep', running: [] });
    expect(sweep.closed).toEqual([]);
    expect(fake.tabsById.has(tabId)).toBe(true);
  });

  test("the user dismissing Chrome's debugging bar ends the turn with hand-over", async () => {
    const { bridge, fake } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/');
    fake.attachedTabIds.delete(tabId);
    await bridge.handleDebuggerDetach({ tabId }, 'canceled_by_user');
    expect(bridge.tasks.size).toBe(0);
    expect(bridge.ownedTabs.size).toBe(0);
    expect((await captureError(bridge.execute(command('tabs')))).message).toContain("the user dismissed Chrome's debugging bar");
  });

  test('target_closed drops only the attachment until the third time', async () => {
    const { bridge, fake } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/');
    for (let drop = 1; drop <= 2; drop += 1) {
      fake.attachedTabIds.delete(tabId);
      await bridge.handleDebuggerDetach({ tabId }, 'target_closed');
      expect(bridge.tasks.has('job-1/1')).toBe(true);
      // The next call reattaches.
      await bridge.execute(command('snapshot', { tabId }));
      expect(fake.attachedTabIds.has(tabId)).toBe(true);
    }
    fake.attachedTabIds.delete(tabId);
    await bridge.handleDebuggerDetach({ tabId }, 'target_closed');
    expect(bridge.tasks.has('job-1/1')).toBe(false);
  });

  test('a claimed user tab goes back to its own group and place at a tidy end', async () => {
    const { bridge, fake } = createHarness();
    const firstTab = fake.addTab({ url: 'https://one.example/' });
    const usersTab = fake.addTab({ url: 'https://mail.example/', active: true });
    const usersGroupId = await fake.chrome.tabs.group({ tabIds: [firstTab.id, usersTab.id] });
    await fake.chrome.tabGroups.update(usersGroupId, { title: 'Work', color: 'green' });
    const originalIndex = fake.tabsById.get(usersTab.id).index;

    await bridge.execute(command('scroll', { tabId: usersTab.id, direction: 'down' }, 'job-1/1'));
    const claim = bridge.claims.get(usersTab.id);
    expect(claim.groupId).toBe(usersGroupId);
    expect(fake.tabsById.get(usersTab.id).groupId).toBe(claim.into);
    expect(claim.into).not.toBe(usersGroupId);

    await bridge.execute(command('end', { tidy: true }));
    expect(fake.tabsById.get(usersTab.id).groupId).toBe(usersGroupId);
    expect(fake.tabsById.get(usersTab.id).index).toBe(originalIndex);
    expect(bridge.claims.size).toBe(0);
  });

  test('only looking at a background user tab does not claim it', async () => {
    const { bridge, fake } = createHarness();
    fake.addTab({ url: 'https://current.example/', active: true });
    const backgroundTab = fake.addTab({ url: 'https://docs.example/' });
    await bridge.execute(command('snapshot', { tabId: backgroundTab.id }));
    await bridge.execute(command('screenshot', { tabId: backgroundTab.id }));
    fake.pagesByTab.get(backgroundTab.id).bodyText = 'Docs home';
    await bridge.execute(command('wait_for', { tabId: backgroundTab.id, text: 'docs' }));
    expect(bridge.claims.has(backgroundTab.id)).toBe(false);
    await bridge.execute(command('scroll', { tabId: backgroundTab.id, direction: 'down' }));
    expect(bridge.claims.has(backgroundTab.id)).toBe(true);
  });
});

describe('sweep', () => {
  test('ends turns the app no longer runs and tidies owners with no running turn', async () => {
    const { bridge, fake } = createHarness();
    const orphanTabId = await openTab(bridge, 'https://orphan.example/', 'job-1/1');
    const keptOrphanTabId = await openTab(bridge, 'https://kept.example/', 'job-1/1');
    await bridge.execute(command('keep', { tabId: keptOrphanTabId, why: 'result' }, 'job-1/1'));
    const liveTabId = await openTab(bridge, 'https://live.example/', 'job-2/4');

    const sweep = await bridge.execute({ operation: 'sweep', running: ['job-2/4'] });
    expect(sweep).toEqual({ swept: true, closed: [orphanTabId] });
    expect(bridge.tasks.has('job-1/1')).toBe(false);
    expect(bridge.tasks.has('job-2/4')).toBe(true);
    expect(fake.tabsById.has(keptOrphanTabId)).toBe(true);
    expect(fake.tabsById.has(liveTabId)).toBe(true);
    expect((await captureError(bridge.execute(command('tabs', {}, 'job-1/1')))).message).toContain('the Deskbuddy app restarted');
  });

  test('an owner with a different running turn keeps its tabs', async () => {
    const { bridge, fake } = createHarness();
    const tabId = await openTab(bridge, 'https://a.example/', 'job-1/1');
    const sweep = await bridge.execute({ operation: 'sweep', running: ['job-1/2'] });
    expect(sweep.closed).toEqual([]);
    expect(fake.tabsById.has(tabId)).toBe(true);
    expect(bridge.tasks.has('job-1/1')).toBe(false);
  });
});

describe('show', () => {
  test('prefers a kept waiting tab, then falls back to a matching URL', async () => {
    const { bridge, fake } = createHarness();
    const resultTabId = await openTab(bridge, 'https://result.example/');
    const waitingTabId = await openTab(bridge, 'https://login.example/');
    await bridge.execute(command('keep', { tabId: resultTabId, why: 'result' }));
    await bridge.execute(command('keep', { tabId: waitingTabId, why: 'waiting' }));
    expect(await bridge.execute({ operation: 'show', owner: 'job-1' })).toEqual({ shown: true, tabId: waitingTabId });
    expect(fake.tabsById.get(waitingTabId).active).toBe(true);

    const userTab = fake.addTab({ url: 'https://docs.example/page?id=7&lang=en' });
    expect(await bridge.execute({ operation: 'show', owner: 'nobody', url: 'https://docs.example/page?id=7' })).toEqual({ shown: true, tabId: userTab.id });
    expect(await bridge.execute({ operation: 'show', owner: 'nobody', url: 'https://docs.example/page?id=8' })).toEqual({ shown: false });
  });
});

describe('persistence', () => {
  test('restore merges session state and a recent across-update copy without overwriting', async () => {
    const { bridge, fake, clock } = createHarness();
    bridge.ownedTabs.set(1, 'live-owner');
    await fake.chrome.storage.session.set({ [STORAGE_KEYS.tabState]: { owned: [[1, 'old-owner'], [2, 'job-a']], homes: [['job-a', { groupId: 9, windowId: 1 }]], kept: [] } });
    await fake.chrome.storage.local.set({ [STORAGE_KEYS.tabStateAcrossUpdate]: { state: { owned: [[3, 'job-b']], homes: [], kept: [[3, { owner: 'job-b', why: 'result', at: 0 }]] }, at: clock.now() - 60_000 } });
    await bridge.restore();
    expect([...bridge.ownedTabs]).toEqual([[1, 'live-owner'], [2, 'job-a'], [3, 'job-b']]);
    expect(bridge.keptTabs.get(3).why).toBe('result');
    expect(fake.chrome.storage.local.values.has(STORAGE_KEYS.tabStateAcrossUpdate)).toBe(false);
  });

  test('an across-update copy older than 10 minutes is ignored', async () => {
    const { bridge, fake, clock } = createHarness();
    await fake.chrome.storage.local.set({ [STORAGE_KEYS.tabStateAcrossUpdate]: { state: { owned: [[3, 'job-b']] }, at: clock.now() - 11 * 60_000 } });
    await bridge.restore();
    expect(bridge.ownedTabs.size).toBe(0);
  });
});
