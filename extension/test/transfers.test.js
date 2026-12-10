import { describe, test, expect } from 'bun:test';
import { createHarness, command, captureError, buildAXTree, FakeInputElement } from './fakeChrome.js';

function chunk(fields = {}) {
  return { stageId: 'stage-1', fileIndex: 0, name: 'report.pdf', mimeType: 'application/pdf', size: 3, lastModified: 1700000000000, index: 0, total: 1, data: 'YWJj', ...fields };
}

describe('downloads', () => {
  test('an explicit download is named into Deskbuddy/<job-slug>/ and reported when complete', async () => {
    const { bridge, fake } = createHarness();
    const result = await bridge.execute(command('download', { url: 'https://files.example/report.pdf', groupTitle: 'Q3 Café report' }));
    expect(result.downloaded).toBe(true);
    expect(result.state).toBe('complete');
    expect(result.url).toBe('https://files.example/report.pdf');
    const suggestions = [];
    bridge.downloads.handleDeterminingFilename({ id: 1, url: 'https://files.example/report.pdf', filename: 'report.pdf' }, (suggestion) => suggestions.push(suggestion));
    bridge.downloads.handleDeterminingFilename({ id: 2, url: 'https://other.example/x.zip', filename: 'x.zip' }, (suggestion) => suggestions.push(suggestion));
    expect(suggestions).toEqual([{ filename: 'Deskbuddy/q3-cafe-report/report.pdf', conflictAction: 'uniquify' }, undefined]);
    expect(fake.downloadsById.size).toBe(1);
  });

  test('an interrupted download fails with its reason', async () => {
    const { bridge, fake } = createHarness();
    fake.chrome.downloads.download = async ({ url }) => {
      fake.downloadsById.set(9, { id: 9, url, state: 'interrupted', error: 'NETWORK_FAILED', bytesReceived: 0 });
      return 9;
    };
    expect((await captureError(bridge.execute(command('download', { url: 'https://files.example/a.zip' })))).message).toBe('The download failed (NETWORK_FAILED).');
  });

  test('a download held as dangerous is returned as not downloaded with a note, then reported later', async () => {
    const { bridge, fake } = createHarness();
    fake.chrome.downloads.download = async ({ url }) => {
      fake.downloadsById.set(5, { id: 5, url, state: 'in_progress', danger: 'uncommon', bytesReceived: 10 });
      return 5;
    };
    const result = await bridge.execute(command('download', { url: 'https://files.example/tool.dmg' }));
    expect(result.downloaded).toBe(false);
    expect(result.note).toMatch(/only the user can keep it/);
    fake.downloadsById.get(5).state = 'complete';
    fake.downloadsById.get(5).danger = 'accepted';
    const next = await bridge.execute(command('tabs'));
    expect(next.downloads).toEqual([{ downloadId: 5, state: 'complete', bytes: 10, url: 'https://files.example/tool.dmg' }]);
    const after = await bridge.execute(command('tabs'));
    expect(after.downloads).toBeUndefined();
  });

  test('a download a page starts right after an input belongs to that turn; later ones do not', async () => {
    const { bridge, clock } = createHarness();
    await bridge.execute(command('tabs'));
    bridge.recordInput('job-1/1');
    const fakeChromeDownloads = bridge.chrome.downloads;
    fakeChromeDownloads.search = async ({ id }) => [{ id, url: `https://site.example/${id}.csv`, state: 'in_progress', bytesReceived: 1 }];
    bridge.downloads.handleCreated({ id: 70, url: 'https://site.example/70.csv' });
    clock.advance(11_000);
    bridge.downloads.handleCreated({ id: 71, url: 'https://site.example/71.csv' });
    const reports = [];
    for (let call = 0; call < 4; call += 1) reports.push((await bridge.execute(command('tabs'))).downloads?.map((report) => report.downloadId));
    // A running download is reported at most three times.
    expect(reports).toEqual([[70], [70], [70], undefined]);
  });
});

describe('upload staging', () => {
  test('chunks are validated and must arrive in order', async () => {
    const { bridge } = createHarness();
    expect(await bridge.execute(command('stage_file', chunk({ total: 2, data: 'YWJj' })))).toEqual({ stored: 1 });
    expect((await captureError(bridge.execute(command('stage_file', chunk({ total: 2, index: 0 }))))).message).toBe('This upload is too large or arrived out of order.');
    for (const badChunk of [chunk({ fileIndex: 10 }), chunk({ data: 'not base64!' }), chunk({ index: 1, total: 1 }), chunk({ stageId: '' }), chunk({ size: -1 })]) {
      expect((await captureError(bridge.execute(command('stage_file', badChunk)))).message).toBe('Bad file chunk.');
    }
  });

  test('a stage belongs to the turn that staged it', async () => {
    const { bridge } = createHarness();
    await bridge.execute(command('stage_file', chunk(), 'job-1/1'));
    expect((await captureError(bridge.execute(command('stage_file', chunk({ index: 0, fileIndex: 1 }), 'job-2/1')))).message).toBe('Bad file chunk.');
  });

  test('upload hands staged bytes to the file input and checks the sizes', async () => {
    const { bridge, fake } = createHarness();
    const fileInput = new FakeInputElement({ type: 'file' });
    fileInput.multiple = false;
    const givenChunks = [];
    const tab = fake.addTab({
      url: 'https://forms.example/apply',
      page: {
        axNodes: buildAXTree({ role: 'RootWebArea', name: 'Apply', backendId: 1, children: [{ role: 'button', name: 'Choose file', backendId: 2 }] }),
        elementsByBackendId: { 2: fileInput },
        pageFunctionHandlers: {
          stageChunkInPage: (element, fileIndex, chunkIndex, data) => {
            givenChunks.push([fileIndex, chunkIndex, data]);
            return true;
          },
          giveFilesInPage: () => [3],
        },
      },
    });
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    const ref = snapshot.nodes.find((node) => node.name === 'Choose file').ref;
    expect((await bridge.execute(command('page_site', { tabId: tab.id }))).site).toBe('forms.example');
    await bridge.execute(command('stage_file', chunk()));
    const result = await bridge.execute(command('upload', { tabId: tab.id, ref, stageId: 'stage-1', site: 'forms.example' }));
    expect(result.done).toBe(true);
    expect(result.uploaded).toEqual(['report.pdf']);
    expect(givenChunks).toEqual([[0, 0, 'YWJj']]);
    // A stage is used once.
    expect((await captureError(bridge.execute(command('upload', { tabId: tab.id, ref, stageId: 'stage-1' })))).message).toBe("The upload failed: its files didn't arrive. Try again.");
  });

  test('upload refuses when the page left the approved site, and a single-file field with two files', async () => {
    const { bridge, fake } = createHarness();
    const fileInput = new FakeInputElement({ type: 'file' });
    fileInput.multiple = false;
    const tab = fake.addTab({
      url: 'https://elsewhere.example/',
      page: { axNodes: buildAXTree({ role: 'RootWebArea', name: 'X', backendId: 1, children: [{ role: 'button', name: 'File', backendId: 2 }] }), elementsByBackendId: { 2: fileInput } },
    });
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    const ref = snapshot.nodes.find((node) => node.name === 'File').ref;
    await bridge.execute(command('stage_file', chunk()));
    await bridge.execute(command('stage_file', chunk({ fileIndex: 1, name: 'second.pdf' })));
    expect((await captureError(bridge.execute(command('upload', { tabId: tab.id, ref, stageId: 'stage-1', site: 'forms.example' })))).message).toMatch(/^The page is no longer on forms\.example/);
    expect((await captureError(bridge.execute(command('upload', { tabId: tab.id, ref, stageId: 'stage-1' })))).message).toBe('This file field takes one file.');
  });

  test('a stage still missing chunks is refused as incomplete', async () => {
    const { bridge, fake } = createHarness();
    const tab = fake.addTab();
    const snapshot = await bridge.execute(command('snapshot', { tabId: tab.id }));
    await bridge.execute(command('stage_file', chunk({ total: 3 })));
    const error = await captureError(bridge.execute(command('upload', { tabId: tab.id, ref: snapshot.nodes[1].ref, stageId: 'stage-1' })));
    expect(error.message).toBe("The upload failed: a file didn't arrive whole.");
  });
});
