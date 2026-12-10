// Downloads: the explicit download operation, naming our own downloads into
// ~/Downloads/Deskbuddy/<job-slug>/, and reporting downloads a page started
// after one of the job's inputs.

import { LIMITS, DOWNLOAD_FOLDER_NAME } from './limits.js';
import { MESSAGES, fail, messageOf } from './messages.js';
import { isAllowedWebURL, slugifyForFolder, sanitizeFileName } from './textRules.js';

const SAFE_DANGER_TYPES = new Set(['safe', 'accepted', 'allowlistedByPolicy', 'deepScannedSafe']);

function isHeldForDanger(downloadItem) {
  return downloadItem.state === 'in_progress' && typeof downloadItem.danger === 'string' && !SAFE_DANGER_TYPES.has(downloadItem.danger);
}

export function downloadReportOf(downloadItem) {
  const report = {
    downloadId: downloadItem.id,
    state: downloadItem.state,
    bytes: downloadItem.bytesReceived ?? 0,
    url: downloadItem.finalUrl || downloadItem.url,
  };
  if (downloadItem.filename) report.path = downloadItem.filename;
  if (downloadItem.totalBytes > 0) report.totalBytes = downloadItem.totalBytes;
  if (downloadItem.mime) report.mime = downloadItem.mime;
  if (downloadItem.error) report.error = downloadItem.error;
  if (isHeldForDanger(downloadItem)) report.note = 'Chrome is holding this file as possibly unsafe; only the user can keep it from the downloads bar.';
  return report;
}

export class DownloadTracker {
  constructor(bridge) {
    this.bridge = bridge;
    this.namingByUrl = new Map(); // url → { slug, at }
    this.ownDownloadIds = new Set();
    this.watches = new Map(); // downloadId → { task, timesReported }
  }

  get chrome() {
    return this.bridge.chrome;
  }

  pruneExpiredNaming() {
    const now = this.bridge.clock.now();
    for (const [url, naming] of this.namingByUrl) {
      if (now - naming.at > LIMITS.downloadNamingLifetimeMs) this.namingByUrl.delete(url);
    }
  }

  async findDownload(downloadId) {
    const [downloadItem] = await this.chrome.downloads.search({ id: downloadId });
    return downloadItem ?? null;
  }

  async downloadUrl(taskRecord, url, deadline) {
    const { bridge, chrome } = this;
    if (!chrome.downloads) fail(MESSAGES.downloadsUnavailable);
    if (!isAllowedWebURL(url)) fail(MESSAGES.downloadOnlyWeb);
    this.pruneExpiredNaming();
    this.namingByUrl.set(url, { slug: slugifyForFolder(taskRecord.groupTitle), at: bridge.clock.now() });

    let downloadId;
    try {
      downloadId = await chrome.downloads.download({ url, conflictAction: 'uniquify', saveAs: false });
    } catch (error) {
      fail(MESSAGES.downloadCouldNotStart(messageOf(error)));
    }
    if (downloadId === undefined || downloadId === null) fail(MESSAGES.downloadCouldNotStart('Chrome returned no download'));
    this.ownDownloadIds.add(downloadId);

    const giveUpAt = Math.min(bridge.clock.now() + LIMITS.downloadWaitMs, deadline ?? Infinity);
    for (;;) {
      bridge.assertTaskRunning(taskRecord.task);
      const downloadItem = await this.findDownload(downloadId);
      if (!downloadItem) fail(MESSAGES.downloadDisappeared);
      if (downloadItem.state === 'complete') return { downloaded: true, ...downloadReportOf(downloadItem) };
      if (downloadItem.state === 'interrupted') fail(MESSAGES.downloadFailed(downloadItem.error ?? 'interrupted'));
      if (isHeldForDanger(downloadItem)) {
        this.watches.set(downloadId, { task: taskRecord.task, timesReported: 0 });
        return { downloaded: false, ...downloadReportOf(downloadItem) };
      }
      if (bridge.clock.now() >= giveUpAt) {
        this.watches.set(downloadId, { task: taskRecord.task, timesReported: 0 });
        return { downloaded: false, ...downloadReportOf(downloadItem), note: 'Still downloading; its outcome will be reported with a later result.' };
      }
      await bridge.clock.sleep(LIMITS.downloadPollIntervalMs);
    }
  }

  // downloads.onDeterminingFilename. Only downloads we started are renamed.
  handleDeterminingFilename(downloadItem, suggest) {
    this.pruneExpiredNaming();
    const naming = this.namingByUrl.get(downloadItem.url) ?? this.namingByUrl.get(downloadItem.finalUrl);
    if (!naming) {
      suggest();
      return;
    }
    const baseName = sanitizeFileName(downloadItem.filename);
    suggest({ filename: `${DOWNLOAD_FOLDER_NAME}/${naming.slug}/${baseName}`, conflictAction: 'uniquify' });
  }

  // downloads.onCreated. A page download right after a job's input belongs to that job.
  handleCreated(downloadItem) {
    if (this.ownDownloadIds.has(downloadItem.id)) return;
    if (this.namingByUrl.has(downloadItem.url) || this.namingByUrl.has(downloadItem.finalUrl)) return;
    const lastInput = this.bridge.lastInput;
    if (!lastInput) return;
    if (this.bridge.clock.now() - lastInput.at >= LIMITS.pageDownloadAttributionMs) return;
    if (!this.bridge.tasks.has(lastInput.task)) return;
    this.watches.set(downloadItem.id, { task: lastInput.task, timesReported: 0 });
  }

  // Reports to attach to the task's next result. A finished download is
  // reported once; a running one at most three times.
  async reportsForTask(task) {
    const reports = [];
    for (const [downloadId, watch] of [...this.watches]) {
      if (watch.task !== task) continue;
      let downloadItem = null;
      try {
        downloadItem = await this.findDownload(downloadId);
      } catch {
        downloadItem = null;
      }
      if (!downloadItem) {
        this.watches.delete(downloadId);
        continue;
      }
      reports.push(downloadReportOf(downloadItem));
      watch.timesReported += 1;
      const finished = downloadItem.state === 'complete' || downloadItem.state === 'interrupted';
      if (finished || watch.timesReported >= LIMITS.runningDownloadReportLimit) this.watches.delete(downloadId);
    }
    return reports;
  }

  forgetTask(task) {
    for (const [downloadId, watch] of this.watches) {
      if (watch.task === task) this.watches.delete(downloadId);
    }
  }
}
