// Uploads: the app stages file bytes in chunks (stage_file), then upload
// hands them to the page's file input from the isolated world, without
// DOM.setFileInputFiles (which needs file-URL access a store install lacks).

import { LIMITS } from './limits.js';
import { MESSAGES, BrowserOperationError, fail } from './messages.js';
import { sanitizeFileName, hostnameOfWebURL } from './textRules.js';
import {
  sendPageCommand,
  callFunctionOnObject,
  resolveReferenceToObject,
  ensureIsolatedWorld,
  settleAfterAction,
  getTabOrNull,
} from './tabSession.js';
import { clickTargetOf, clickMouseAt, failForClickTargetError, describeObscuringLayer } from './inputDevices.js';
import { fileTargetInPage, fileInputOfInPage, stageChunkInPage, giveFilesInPage } from './pageFunctions.js';
import { showPresence } from './presence.js';

const BASE64_PATTERN = /^[A-Za-z0-9+/]*={0,2}$/;

function isWholeNumber(value) {
  return Number.isInteger(value) && value >= 0;
}

export class UploadStager {
  constructor() {
    // stageId → { task, totalChars, files: Map<fileIndex, file> }
    this.stages = new Map();
  }

  stageChunk(taskRecord, request) {
    const { stageId, fileIndex, name, mimeType, size, lastModified, index, total, data } = request;
    const wellFormed =
      typeof stageId === 'string' && stageId.length > 0 &&
      isWholeNumber(fileIndex) && fileIndex < LIMITS.stageMaximumFiles &&
      typeof name === 'string' && typeof mimeType === 'string' &&
      isWholeNumber(size) && typeof lastModified === 'number' &&
      isWholeNumber(index) && Number.isInteger(total) && total >= 1 && index < total &&
      typeof data === 'string' && data.length % 4 === 0 && BASE64_PATTERN.test(data);
    if (!wellFormed) fail(MESSAGES.badFileChunk);

    let stage = this.stages.get(stageId);
    if (stage && stage.task !== taskRecord.task) fail(MESSAGES.badFileChunk);
    if (!stage) {
      stage = { task: taskRecord.task, totalChars: 0, files: new Map() };
      this.stages.set(stageId, stage);
    }
    let stagedFile = stage.files.get(fileIndex);
    if (!stagedFile) {
      if (index !== 0) fail(MESSAGES.stageTooLargeOrOutOfOrder);
      stagedFile = { fileIndex, name: sanitizeFileName(name), mimeType, size, lastModified, total, chunks: [] };
      stage.files.set(fileIndex, stagedFile);
    }
    const outOfOrder = stagedFile.total !== total || stagedFile.chunks.length !== index;
    const tooLarge = stage.totalChars + data.length > LIMITS.stageMaximumBase64Chars;
    if (outOfOrder || tooLarge) {
      this.stages.delete(stageId);
      fail(MESSAGES.stageTooLargeOrOutOfOrder);
    }
    stagedFile.chunks.push(data);
    stage.totalChars += data.length;
    return { stored: index + 1 };
  }

  // Checks a stage before use. The caller removes it (removeStage) once the
  // files are being handed over, so a stage is used at most once.
  completeStageFor(taskRecord, stageId) {
    const stage = this.stages.get(stageId);
    if (!stage || stage.files.size === 0) fail(MESSAGES.uploadFilesMissing);
    if (stage.task !== taskRecord.task) fail(MESSAGES.uploadWrongTurn);
    for (const stagedFile of stage.files.values()) {
      if (stagedFile.chunks.length !== stagedFile.total) fail(MESSAGES.uploadIncompleteFile);
    }
    return stage;
  }

  removeStage(stageId) {
    this.stages.delete(stageId);
  }

  forgetTask(task) {
    for (const [stageId, stage] of this.stages) {
      if (stage.task === task) this.stages.delete(stageId);
    }
  }
}

function validLegacyPaths(paths) {
  if (!Array.isArray(paths) || paths.length < 1 || paths.length > LIMITS.uploadMaximumLegacyPaths) return false;
  return paths.every((path) => typeof path === 'string' && (path.startsWith('/') || /^[A-Za-z]:[\\/]/.test(path)));
}

async function backendNodeIdOfObject(bridge, tabState, objectId) {
  const description = await sendPageCommand(bridge, tabState, 'DOM.describeNode', { objectId });
  const backendNodeId = description?.node?.backendNodeId;
  if (!backendNodeId) fail(MESSAGES.elementDisappeared);
  return backendNodeId;
}

// Clicks the element with Chrome's file chooser intercepted, so the user never
// sees a dialog; returns the input Chrome would have filled.
async function interceptFileChooser(bridge, tabState, objectId, expectedEpoch) {
  const clickTarget = await clickTargetOf(bridge, tabState, objectId);
  if (clickTarget.obscured) fail(MESSAGES.obscured(describeObscuringLayer(clickTarget.obscured)));
  if (clickTarget.error) failForClickTargetError(clickTarget);
  let removeListener = () => {};
  const chooserOpened = new Promise((resolve) => {
    const listener = (chooserEvent) => resolve(chooserEvent);
    tabState.fileChooserListeners.add(listener);
    removeListener = () => tabState.fileChooserListeners.delete(listener);
  });
  let cancelTimer = () => {};
  const chooserTimeout = new Promise((resolve) => {
    cancelTimer = bridge.clock.setTimer(() => resolve(null), LIMITS.fileChooserWaitMs);
  });
  await sendPageCommand(bridge, tabState, 'Page.setInterceptFileChooserDialog', { enabled: true });
  try {
    await clickMouseAt(bridge, tabState, clickTarget.x, clickTarget.y, expectedEpoch);
    return await Promise.race([chooserOpened, chooserTimeout]);
  } finally {
    removeListener();
    cancelTimer();
    try {
      await sendPageCommand(bridge, tabState, 'Page.setInterceptFileChooserDialog', { enabled: false });
    } catch {
      // The page may have navigated; interception ends with it.
    }
  }
}

export async function uploadToElement(bridge, taskRecord, tabState, request, { inBatchAfterFirstStep, deadline }) {
  const { stageId, site, paths, ref } = request;
  const usesStage = typeof stageId === 'string' && stageId.length > 0;
  if (!usesStage && !validLegacyPaths(paths)) fail(MESSAGES.uploadNeedsFiles);

  if (typeof site === 'string' && site.length > 0) {
    const tab = await getTabOrNull(bridge.chrome, tabState.tabId);
    if (!tab) fail(MESSAGES.tabClosed);
    if (hostnameOfWebURL(tab.pendingUrl || tab.url) !== site) fail(MESSAGES.uploadSiteChanged(site));
  }
  const stage = usesStage ? bridge.uploadStager.completeStageFor(taskRecord, stageId) : null;
  const stagedFiles = stage ? [...stage.files.values()].sort((left, right) => left.fileIndex - right.fileIndex) : [];
  const fileCount = stage ? stagedFiles.length : paths.length;

  const epochBeforeAction = tabState.epoch;
  const objectId = await resolveReferenceToObject(bridge, tabState, ref, { treatRetiredAsChangedPage: inBatchAfterFirstStep });
  const fileTarget = (await callFunctionOnObject(bridge, tabState, objectId, fileTargetInPage)) ?? { kind: 'gone' };
  if (fileTarget.kind === 'gone') fail(MESSAGES.elementDisappeared);

  const inputAt = bridge.clock.now();
  let backendNodeId;
  let acceptsMultiple;
  if (fileTarget.kind === 'input') {
    backendNodeId = await backendNodeIdOfObject(bridge, tabState, objectId);
    acceptsMultiple = fileTarget.multiple;
  } else if (fileTarget.kind === 'inner') {
    const innerInput = await callFunctionOnObject(bridge, tabState, objectId, fileInputOfInPage, [], { returnByValue: false });
    if (!innerInput?.objectId) fail(MESSAGES.uploadNotFileField);
    backendNodeId = await backendNodeIdOfObject(bridge, tabState, innerInput.objectId);
    acceptsMultiple = fileTarget.multiple;
  } else {
    await showPresence(bridge, taskRecord, tabState, { operation: 'upload' });
    const chooserEvent = await interceptFileChooser(bridge, tabState, objectId, epochBeforeAction);
    if (!chooserEvent) fail(MESSAGES.uploadNoChooser);
    backendNodeId = chooserEvent.backendNodeId;
    acceptsMultiple = chooserEvent.mode === 'selectMultiple';
  }
  if (!acceptsMultiple && fileCount > 1) fail(MESSAGES.uploadSingleFile);
  bridge.recordInput(taskRecord.task);

  if (stage) {
    bridge.uploadStager.removeStage(stageId);
    let isolatedObjectId;
    try {
      const contextId = await ensureIsolatedWorld(bridge, tabState);
      const resolved = await sendPageCommand(bridge, tabState, 'DOM.resolveNode', { backendNodeId, executionContextId: contextId });
      isolatedObjectId = resolved?.object?.objectId;
    } catch (error) {
      if (error instanceof BrowserOperationError && /browser access stopped/i.test(error.message)) throw error;
      fail(MESSAGES.uploadUnreachable);
    }
    if (!isolatedObjectId) fail(MESSAGES.uploadUnreachable);
    for (const stagedFile of stagedFiles) {
      for (let chunkIndex = 0; chunkIndex < stagedFile.chunks.length; chunkIndex += 1) {
        const accepted = await callFunctionOnObject(bridge, tabState, isolatedObjectId, stageChunkInPage, [stagedFile.fileIndex, chunkIndex, stagedFile.chunks[chunkIndex]]);
        if (accepted !== true) fail(MESSAGES.uploadIncompleteFile);
      }
    }
    let receivedSizes;
    try {
      receivedSizes = await callFunctionOnObject(bridge, tabState, isolatedObjectId, giveFilesInPage, [
        stagedFiles.map((stagedFile) => ({ fileIndex: stagedFile.fileIndex, name: stagedFile.name, mimeType: stagedFile.mimeType, lastModified: stagedFile.lastModified })),
      ]);
    } catch (error) {
      if (error instanceof BrowserOperationError && /browser access stopped/i.test(error.message)) throw error;
      fail(MESSAGES.uploadRejected);
    }
    const sizesMatch = Array.isArray(receivedSizes) && receivedSizes.length === stagedFiles.length && stagedFiles.every((stagedFile, fileIndex) => receivedSizes[fileIndex] === stagedFile.size);
    if (!sizesMatch) fail(MESSAGES.uploadSizeMismatch);
  } else {
    try {
      await sendPageCommand(bridge, tabState, 'DOM.setFileInputFiles', { files: paths, backendNodeId });
    } catch (error) {
      if (error instanceof BrowserOperationError) throw error;
      fail(MESSAGES.uploadLegacyRefused);
    }
  }

  const settleReport = await settleAfterAction(bridge, tabState, { epochBeforeAction, inputAt, deadline });
  const uploadedNames = stage ? stagedFiles.map((stagedFile) => stagedFile.name) : paths.map((path) => sanitizeFileName(path));
  return { done: true, uploaded: uploadedNames, ...settleReport };
}
