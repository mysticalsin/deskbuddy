// The operations that can run as batch steps: open, click, fill, press,
// scroll, wait_for, back, upload. Each returns its own result without a
// snapshot; the batch runner adds one snapshot at the end.

import { LIMITS } from './limits.js';
import { MESSAGES, fail, messageOf } from './messages.js';
import { isAllowedWebURL, collapseWhitespace } from './textRules.js';
import {
  resolveReferenceToObject,
  callFunctionOnObject,
  sendPageCommand,
  sendInputCommand,
  settleAfterAction,
  waitForQuietDom,
  waitForTabLoad,
  invalidateTabState,
  evaluateInPage,
  getTabOrNull,
} from './tabSession.js';
import {
  ALLOWED_KEYS,
  KEYS_NEEDING_SNAPSHOT,
  pressKey,
  clickMouseAt,
  mouseWheel,
  moveMouse,
  clickTargetOf,
  failForClickTargetError,
  describeObscuringLayer,
} from './inputDevices.js';
import {
  dismissTargetInPage,
  fillFieldInPage,
  editorTextInPage,
  editorExecCommandInPage,
  textPresentInPage,
  expressionCalling,
} from './pageFunctions.js';
import { showPresence } from './presence.js';
import { uploadToElement } from './uploads.js';

export function assertNoDialog(tabState) {
  if (tabState.dialog) fail(MESSAGES.dialogOpen(tabState.dialog.type, tabState.dialog.message));
}

async function clickStep(bridge, taskRecord, tabState, step, context) {
  const objectId = await resolveReferenceToObject(bridge, tabState, step.ref, { treatRetiredAsChangedPage: context.inBatchAfterFirstStep });
  let clickTarget = await clickTargetOf(bridge, tabState, objectId);
  let dismissedWith;
  if (clickTarget.obscured) {
    const firstDescription = describeObscuringLayer(clickTarget.obscured);
    if (step.dismiss !== true) fail(MESSAGES.obscured(firstDescription));
    // First try: Escape closes most pop-ups without choosing anything.
    await pressKey(bridge, tabState, 'Escape', tabState.epoch);
    await waitForQuietDom(bridge, tabState, 200, 600);
    clickTarget = await clickTargetOf(bridge, tabState, objectId);
    dismissedWith = 'Escape';
    if (clickTarget.obscured) {
      const dismissal = await callFunctionOnObject(bridge, tabState, objectId, dismissTargetInPage);
      if (!dismissal || dismissal.none !== undefined) fail(MESSAGES.obscuredWithoutCloseButton(dismissal?.none ?? firstDescription));
      await showPresence(bridge, taskRecord, tabState, { operation: 'click', point: { x: dismissal.x, y: dismissal.y }, click: true });
      await clickMouseAt(bridge, tabState, dismissal.x, dismissal.y, tabState.epoch);
      await waitForQuietDom(bridge, tabState, LIMITS.quietIdleMs, LIMITS.quietCapMs);
      dismissedWith = dismissal.label;
      clickTarget = await clickTargetOf(bridge, tabState, objectId);
      if (clickTarget.obscured) fail(MESSAGES.stillObscured(describeObscuringLayer(clickTarget.obscured)));
    }
  }
  if (clickTarget.error) failForClickTargetError(clickTarget);

  await showPresence(bridge, taskRecord, tabState, { operation: 'click', point: { x: clickTarget.x, y: clickTarget.y }, click: true });
  const epochBeforeAction = tabState.epoch;
  const inputAt = bridge.clock.now();
  await clickMouseAt(bridge, tabState, clickTarget.x, clickTarget.y, epochBeforeAction);
  const settleReport = await settleAfterAction(bridge, tabState, { epochBeforeAction, inputAt, deadline: context.deadline });
  const stepResult = { done: true, ...settleReport };
  if (dismissedWith) stepResult.dismissed = dismissedWith;
  return stepResult;
}

async function fillStep(bridge, taskRecord, tabState, step, context) {
  const text = step.text;
  if (typeof text !== 'string' || text.length > LIMITS.textInputMaximumChars) fail(MESSAGES.fillTooLong);
  const objectId = await resolveReferenceToObject(bridge, tabState, step.ref, { treatRetiredAsChangedPage: context.inBatchAfterFirstStep });

  // Move the cursor to the field first (the move also scrolls it into view).
  const fieldTarget = await clickTargetOf(bridge, tabState, objectId);
  if (Number.isFinite(fieldTarget.x)) await showPresence(bridge, taskRecord, tabState, { operation: 'fill', point: { x: fieldTarget.x, y: fieldTarget.y } });

  bridge.recordInput(taskRecord.task);
  const fillOutcome = (await callFunctionOnObject(bridge, tabState, objectId, fillFieldInPage, [text])) ?? { error: 'unavailable' };
  switch (fillOutcome.error) {
    case undefined:
      break;
    case 'sensitive':
      fail(MESSAGES.sensitiveField);
      break;
    case 'noOption':
      fail(MESSAGES.noOptionMatches(fillOutcome.options ?? []));
      break;
    case 'unsupportedType':
      fail(MESSAGES.unsupportedInputType);
      break;
    case 'notEditable':
      fail(MESSAGES.notEditable);
      break;
    case 'notRetained':
      fail(MESSAGES.textNotRetained);
      break;
    default:
      fail(MESSAGES.fieldUnavailable);
  }

  if (fillOutcome.contentEditable) {
    const wantedText = collapseWhitespace(text);
    const editorHasText = async () => collapseWhitespace((await callFunctionOnObject(bridge, tabState, objectId, editorTextInPage)) ?? '') === wantedText;
    if (text === '') await pressKey(bridge, tabState, 'Backspace', tabState.epoch);
    else await sendInputCommand(bridge, tabState, 'Input.insertText', { text }, tabState.epoch);
    if (!(await editorHasText())) {
      await callFunctionOnObject(bridge, tabState, objectId, editorExecCommandInPage, [text]);
      if (!(await editorHasText())) fail(MESSAGES.editorRejectedText);
    }
  }
  await waitForQuietDom(bridge, tabState, 200, 600);
  return { done: true };
}

async function pressStep(bridge, taskRecord, tabState, step, context) {
  const keyName = step.key;
  if (typeof keyName !== 'string' || !Object.hasOwn(ALLOWED_KEYS, keyName)) fail(MESSAGES.unsupportedKey);
  if (KEYS_NEEDING_SNAPSHOT.has(keyName) && tabState.observedEpoch !== tabState.epoch) fail(MESSAGES.snapshotBeforeKey);
  await showPresence(bridge, taskRecord, tabState, { operation: 'press' });
  const epochBeforeAction = tabState.epoch;
  const inputAt = bridge.clock.now();
  await pressKey(bridge, tabState, keyName, epochBeforeAction);
  const settleReport = await settleAfterAction(bridge, tabState, { epochBeforeAction, inputAt, deadline: context.deadline });
  return { done: true, ...settleReport };
}

async function scrollStep(bridge, taskRecord, tabState, step) {
  if (step.direction !== 'up' && step.direction !== 'down') fail(MESSAGES.scrollDirection);
  const wheelPoint = { x: 200, y: 200 };
  await showPresence(bridge, taskRecord, tabState, { operation: 'scroll', point: wheelPoint });
  await moveMouse(bridge, tabState, wheelPoint.x, wheelPoint.y, tabState.epoch);
  await mouseWheel(bridge, tabState, wheelPoint.x, wheelPoint.y, step.direction === 'down' ? 550 : -550, tabState.epoch);
  await waitForQuietDom(bridge, tabState, 200, 800);
  return { done: true };
}

export async function waitForStep(bridge, taskRecord, tabState, step, context) {
  const wantedText = typeof step.text === 'string' && step.text.trim() !== '' ? step.text.trim() : undefined;
  const wantedUrlPart = typeof step.url === 'string' && step.url !== '' ? step.url : undefined;
  if (!wantedText && !wantedUrlPart) fail(MESSAGES.waitForNeedsTarget);
  const waitForGone = step.gone === true;
  const requestedMs = Number.isFinite(step.timeout) && step.timeout > 0 ? step.timeout * 1000 : LIMITS.waitForDefaultMs;
  const startedAt = bridge.clock.now();
  const limitMs = Math.max(0, Math.min(requestedMs, LIMITS.waitForMaximumMs, (context.deadline ?? Infinity) - startedAt));
  const textExpression = wantedText ? expressionCalling(textPresentInPage, wantedText.toLowerCase()) : null;

  for (;;) {
    bridge.assertTaskRunning(taskRecord.task);
    const tab = await getTabOrNull(bridge.chrome, tabState.tabId);
    if (!tab) fail(MESSAGES.tabClosed);
    if (tab.pendingUrl && !isAllowedWebURL(tab.pendingUrl)) fail(MESSAGES.onlyWebPages);
    const pageIsLoading = tab.status !== 'complete' || Boolean(tab.pendingUrl);
    if (!pageIsLoading) {
      const urlPresent = wantedUrlPart ? String(tab.url).includes(wantedUrlPart) : undefined;
      let textPresent;
      if (textExpression) {
        try {
          textPresent = (await evaluateInPage(bridge, tabState, textExpression, { timeoutMs: LIMITS.locateMs })) === true;
        } catch (error) {
          if (/browser access stopped/i.test(messageOf(error))) throw error;
          textPresent = undefined;
        }
      }
      const checks = [urlPresent, textPresent].filter((check) => check !== undefined);
      const expectedChecks = (wantedUrlPart ? 1 : 0) + (wantedText ? 1 : 0);
      const satisfied = checks.length === expectedChecks && (waitForGone ? checks.every((present) => !present) : checks.every((present) => present));
      if (satisfied) {
        return { [waitForGone ? 'gone' : 'found']: true, waitedMs: bridge.clock.now() - startedAt, url: tab.url };
      }
    }
    if (bridge.clock.now() - startedAt >= limitMs) {
      const what = [wantedText ? `"${wantedText}"` : null, wantedUrlPart ? `a URL containing "${wantedUrlPart}"` : null].filter(Boolean).join(' and ');
      fail(MESSAGES.waitForTimedOut(Math.round(limitMs / 1000), what, waitForGone, tab.url));
    }
    await bridge.clock.sleep(LIMITS.waitForPollIntervalMs);
  }
}

async function backStep(bridge, taskRecord, tabState, step, context) {
  await showPresence(bridge, taskRecord, tabState, { operation: 'back' });
  const epochBeforeAction = tabState.epoch;
  const inputAt = bridge.clock.now();
  try {
    await bridge.chrome.tabs.goBack(tabState.tabId);
  } catch {
    fail(MESSAGES.noEarlierPage);
  }
  invalidateTabState(bridge, tabState);
  const settleReport = await settleAfterAction(bridge, tabState, { epochBeforeAction, inputAt, deadline: context.deadline });
  return { tabId: tabState.tabId, ...settleReport };
}

// open with a tabId: navigate a tab this owner opened or was already working
// in before this call. Uses tabs.update rather than CDP Page.navigate.
async function navigateStep(bridge, taskRecord, tabState, step, context) {
  if (!context.tabWasOwnedOrClaimedBeforeCall) fail(MESSAGES.navigateOnlyOwnTabs);
  if (!isAllowedWebURL(step.url)) fail(MESSAGES.onlyWebPages);
  await showPresence(bridge, taskRecord, tabState, { operation: 'open' });
  await bridge.chrome.tabs.update(tabState.tabId, { url: step.url });
  invalidateTabState(bridge, tabState);
  await bridge.clock.sleep(LIMITS.settleInitialDelayMs);
  const loadState = await waitForTabLoad(bridge, tabState.tabId, context.deadline);
  const stepResult = { tabId: tabState.tabId, url: loadState.tab.url, title: loadState.tab.title ?? '' };
  if (!loadState.loaded) stepResult.loading = true;
  return stepResult;
}

// Runs one step in an attached tab. `context` carries the deadline, whether
// this is a later batch step, and whether the tab was ours before the call.
export async function runStepInTab(bridge, taskRecord, tabState, step, context) {
  assertNoDialog(tabState);
  bridge.assertTaskRunning(taskRecord.task);
  switch (step.operation) {
    case 'open':
      return navigateStep(bridge, taskRecord, tabState, step, context);
    case 'click':
      return clickStep(bridge, taskRecord, tabState, step, context);
    case 'fill':
      return fillStep(bridge, taskRecord, tabState, step, context);
    case 'press':
      return pressStep(bridge, taskRecord, tabState, step, context);
    case 'scroll':
      return scrollStep(bridge, taskRecord, tabState, step, context);
    case 'wait_for':
      await showPresence(bridge, taskRecord, tabState, { operation: 'wait_for' });
      return waitForStep(bridge, taskRecord, tabState, step, context);
    case 'back':
      return backStep(bridge, taskRecord, tabState, step, context);
    case 'upload':
      return uploadToElement(bridge, taskRecord, tabState, step, context);
    default:
      fail(MESSAGES.unsupportedOperation);
  }
}

// Exposed for the dialog operation, which answers without the attach path.
export async function answerDialog(bridge, tabState, accept, promptText) {
  const dialogParams = { accept };
  if (tabState.dialog?.type === 'prompt' && typeof promptText === 'string') dialogParams.promptText = promptText;
  await sendPageCommand(bridge, tabState, 'Page.handleJavaScriptDialog', dialogParams);
  tabState.dialog = null;
}
