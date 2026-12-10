// Error messages returned to the app. The app sorts errors by matching the
// lowercase phrases noted below, so keep those phrases when editing wording:
//   stale_ref        "stale or unknown reference"
//   read_timeout     "did not respond in time"
//   action_timeout   "ran out of time"
//   page_loading     "still loading", "is navigating"
//   not_clickable    "element is not clickable", "is obscured", "is not visible", "is off-screen"
//   access_stopped   "browser access stopped"
//   chrome_detached  "chrome detached"
//   tab_closed       "tab was closed"

export class BrowserOperationError extends Error {
  constructor(message) {
    super(message);
    this.name = 'BrowserOperationError';
  }
}

export function fail(message) {
  throw new BrowserOperationError(message);
}

export function messageOf(error) {
  if (error && typeof error.message === 'string') return error.message;
  return String(error);
}

export const MESSAGES = Object.freeze({
  missingTask: 'Missing app-issued turn identity.',
  accessStopped: (reason) => `Browser access stopped for this turn: ${reason}. Do not retry in this turn.`,
  unsupportedOperation: 'Unsupported browser operation.',
  tabIdRequired: 'A tabId from tabs/open is required.',
  onlyWebPages: 'Only HTTP(S) pages without URL credentials can be used.',
  privateBrowsing: 'Private browsing is not supported.',
  tabClosed: 'The tab was closed or does not exist. Call tabs to see what is open.',
  stillLoading: 'The page is still loading. Use wait_for, then try again.',
  navigating: 'The page is navigating. Take a new snapshot once it has loaded.',
  didNotRespond: 'The page did not respond in time (it may be a sleeping background tab). Nothing was changed; try again or take a screenshot.',
  chromeDetached: 'Chrome detached the debugger from this tab. Try once more.',
  otherExtensionFrame: 'Chrome detached the debugger because another extension\'s frame (often a password manager pop-up) is on this page. Close that pop-up and try again.',
  tabHeldByOtherJob: (label) => `This tab belongs to another running job ("${label}"). Leave it alone and open your own tab.`,
  staleReference: 'Stale or unknown reference. Take a new snapshot.',
  referenceRetiredInBatch: 'The page changed after an earlier step, so this reference no longer applies. Take a new snapshot.',
  elementDisappeared: 'Element disappeared from the page. Take a new snapshot.',
  pageChangedDuringObservation: 'Page changed during observation. Take a new snapshot.',
  dialogOpen: (type, message) => `A page dialog is open (${type}: "${message}"). Answer it with operation dialog before doing anything else.`,
  noDialog: 'No page dialog is open in this tab.',
  dialogNeedsAccept: 'dialog needs accept: true or false.',
  obscured: (description) => `Element is obscured by ${description}. Retry the click with dismiss:true, or scroll first.`,
  obscuredWithoutCloseButton: (description) => `Element is obscured by ${description}, which has no close or decline button. Answer that layer first.`,
  stillObscured: (description) => `Element is still obscured by ${description}. Deal with that layer first.`,
  notVisible: 'Element is not visible. Scroll or open the section that holds it.',
  offScreen: (detail) => `Element is off-screen: ${detail}. Scroll toward it first.`,
  outsidePage: 'Element is outside the visible page. Scroll or resize the page area that holds it.',
  noVisibleArea: 'The tab has no visible area. Bring its window forward and try again.',
  notClickable: 'Element is not clickable.',
  elementActionFailed: (detail) => `Element action failed: ${detail}`,
  fillTooLong: 'Fill requires text of at most 20,000 characters.',
  fieldUnavailable: 'Field is unavailable.',
  sensitiveField: 'Enter passwords, verification codes and payment details yourself.',
  noOptionMatches: (options) => `No option matches. Options: ${options.join(' | ')}`,
  unsupportedInputType: 'Unsupported input type.',
  notEditable: 'Element is not an editable field.',
  textNotRetained: 'The page did not retain the entered text. Take a new snapshot and check the field.',
  editorRejectedText: 'The editor did not take the text. Try clicking the field and using type.',
  unsupportedKey: 'Unsupported key.',
  snapshotBeforeKey: 'Take a snapshot of this page before pressing a key.',
  scrollDirection: 'Scroll direction must be up or down.',
  waitForNeedsTarget: 'wait_for needs text or url.',
  waitForTimedOut: (seconds, what, gone, url) => `Waited ${seconds} s, but ${what} ${gone ? 'is still there' : 'did not appear'}. The page is at ${url}. Take a snapshot to see what it shows.`,
  noEarlierPage: 'There is no earlier page in this tab.',
  screenshotTooLarge: 'Screenshot exceeds the transport limit. Use snapshot.',
  screenshotFirst: 'Take a screenshot of this page first; coordinates come from the latest screenshot.',
  coordinatesNeeded: (operation) => `${operation} needs x and y from the latest screenshot.`,
  dragNeedsTarget: 'drag_at needs toX and toY from the latest screenshot.',
  typeNeedsText: 'type needs text of 1 to 20,000 characters.',
  typePasswordField: 'The focused field is a password field. Ask the user to type it.',
  nothingFocused: 'Nothing editable has focus. Click the field first.',
  javascriptNeedsCode: 'javascript needs code of at most 20,000 characters.',
  codeThrew: (description) => `The code threw: ${description}`,
  pageNotReadable: 'The page could not be read as text. Try snapshot or screenshot.',
  batchStepCount: 'batch needs 1 to 20 steps.',
  batchStepOperation: (stepNumber) => `Step ${stepNumber}: a batch step can be open, click, fill, press, scroll, wait_for, back or upload. Nothing ran.`,
  batchStepTab: (stepNumber, tabId) => `Step ${stepNumber}: steps run in the batch's tab, so leave tabId out${tabId === undefined ? '' : ` or use ${tabId}`}. Nothing ran.`,
  batchOpenOnlyFirst: (stepNumber) => `Step ${stepNumber}: only the first step can open a new tab, and only when the batch has no tabId. Nothing ran.`,
  batchNeedsTab: 'batch needs a tabId, or an open step first.',
  batchOutOfTime: (stepNumber) => `The batch ran out of time before step ${stepNumber}.`,
  actionOutOfTime: 'The action ran out of time. It may or may not have happened; take a snapshot before repeating it.',
  navigateOnlyOwnTabs: 'Only a tab this Deskbuddy job opened or is working in can be navigated. Open a new tab instead.',
  windowWithoutTab: 'Chrome opened the window without a tab result. Try again.',
  keepNeedsWhy: 'keep needs why: "result" or "waiting".',
  keepOnlyOwnTabs: 'Only a tab you opened can be kept.',
  keepUsersTab: 'This is the user\'s own tab: it always stays open.',
  closeOnlyOwnTabs: 'Only a tab this Deskbuddy job opened can be closed.',
  downloadOnlyWeb: 'Only http(s) links can be downloaded. Click the element instead and the page download will be reported.',
  downloadNeedsTarget: 'download needs url, or tabId with url or ref.',
  downloadCouldNotStart: (detail) => `Chrome could not start the download: ${detail}`,
  downloadFailed: (detail) => `The download failed (${detail}).`,
  downloadDisappeared: 'The download disappeared from Chrome\'s list. Check the Downloads folder.',
  downloadsUnavailable: 'Downloads are not available in this browser.',
  badFileChunk: 'Bad file chunk.',
  stageTooLargeOrOutOfOrder: 'This upload is too large or arrived out of order.',
  uploadFilesMissing: 'The upload failed: its files didn\'t arrive. Try again.',
  uploadWrongTurn: 'The upload failed: its files were staged for a different turn.',
  uploadSiteChanged: (site) => `The page is no longer on ${site}, so the file wasn't added. Check the page and ask again.`,
  uploadNotFileField: 'This is not a file field, and clicking it did not open a file chooser. Use the file input or its label.',
  uploadNoChooser: 'No file chooser opened. Use a different ref: the file input or its label.',
  uploadSingleFile: 'This file field takes one file.',
  uploadUnreachable: 'The upload failed: Deskbuddy couldn\'t reach this page.',
  uploadIncompleteFile: 'The upload failed: a file didn\'t arrive whole.',
  uploadRejected: 'The upload failed: the page wouldn\'t take the file.',
  uploadSizeMismatch: 'The upload failed: the page didn\'t get the whole file.',
  uploadNeedsFiles: 'upload needs stageId, or 1 to 10 absolute paths.',
  uploadLegacyRefused: 'Chrome refused to give the file to the page. Update Deskbuddy, or ask the user to add this file themselves.',
});
