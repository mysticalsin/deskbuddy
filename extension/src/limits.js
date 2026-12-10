// Every time budget and size cap the extension enforces, in one place.
// The app's own per-call timeouts are 25 s by default, 45 s for batch and
// wait_for, and 60 s for download; ours stay below those so the extension
// always answers before the app gives up.

export const LIMITS = Object.freeze({
  pageLoadWaitMs: 8000,
  savingRequestWaitMs: 3000,
  batchBudgetMs: 30000,
  singleActionBudgetMs: 20000,
  batchStepReserveMs: 3000,
  batchFinalSnapshotMinimumMs: 1500,
  batchMaximumSteps: 20,
  waitForDefaultMs: 10000,
  waitForMaximumMs: 20000,
  waitForPollIntervalMs: 250,
  observeMs: 12000,
  locateMs: 1500,
  downloadWaitMs: 45000,
  downloadPollIntervalMs: 250,
  fileChooserWaitMs: 4000,
  cursorGlideMs: 240,
  javascriptRunMs: 15000,
  settleInitialDelayMs: 150,
  quietIdleMs: 250,
  quietCapMs: 1000,
  quietCapAfterNavigationMs: 1500,
  loadPollIntervalMs: 100,

  snapshotMaximumNodes: 600,
  snapshotMaximumBytes: 640000,
  snapshotNameMaximumChars: 1200,
  snapshotQueryMaximumChars: 200,
  locateMaximumNodes: 600,
  locateMaximumNodesWhenOverBudget: 1500,

  tabsMaximumItems: 500,
  tabsMaximumBytes: 650000,
  screenshotMaximumChars: 750000,
  javascriptResultMaximumChars: 20000,
  textInputMaximumChars: 20000,
  javascriptCodeMaximumChars: 20000,

  extractMaximumTextChars: 40000,
  extractMaximumTables: 20,
  extractMaximumRowsPerTable: 200,
  extractMaximumTableChars: 60000,

  groupTitleMaximumChars: 32,
  sayMaximumChars: 160,

  stageMaximumBase64Chars: 140 * 1024 * 1024,
  stageMaximumFiles: 10,
  uploadMaximumLegacyPaths: 10,
  fileNameMaximumChars: 120,

  downloadNamingLifetimeMs: 120000,
  pageDownloadAttributionMs: 10000,
  runningDownloadReportLimit: 3,

  updateStateMaximumAgeMs: 10 * 60 * 1000,
  tabEditRetries: 4,
  tabEditRetryDelayMs: 200,
  rememberedStoppedTasks: 500,
  targetClosedDropsBeforeEnd: 3,
});

export const BATCH_STEP_OPERATIONS = Object.freeze(['open', 'click', 'fill', 'press', 'scroll', 'wait_for', 'back', 'upload']);

// Operations that only read a tab. Using them on a background tab the user is
// not looking at does not pull that tab into the job's group.
export const LOOK_ONLY_OPERATIONS = Object.freeze(['snapshot', 'extract', 'screenshot', 'wait_for', 'download']);

export const DEFAULT_GROUP_TITLE = 'Deskbuddy';
export const DEFAULT_CURSOR_COLOR = '#3380FF';
export const GROUP_COLOR = 'blue';
export const ISOLATED_WORLD_NAME = 'Deskbuddy';
export const DOWNLOAD_FOLDER_NAME = 'Deskbuddy';
export const NATIVE_HOST_NAME = 'com.deskbuddy.browser';
export const PROTOCOL_VERSION = 1;
export const APP_SETTINGS_URL = 'deskbuddy://settings/browser';

export const STORAGE_KEYS = Object.freeze({
  profileId: 'deskbuddyProfileId',
  cursorOverlay: 'deskbuddyCursorOverlay',
  tabState: 'deskbuddyTabState',
  tabStateAcrossUpdate: 'deskbuddyTabStateAcrossUpdate',
});
