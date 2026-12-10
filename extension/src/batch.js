// Batch: 1 to 20 steps in one tab, validated before anything runs, stopped
// at the first error (or a step that leaves the page loading or opens a
// dialog), always ending with one snapshot. Single actions run through the
// same path as a one-step batch.

import { LIMITS, BATCH_STEP_OPERATIONS, LOOK_ONLY_OPERATIONS } from './limits.js';
import { MESSAGES, BrowserOperationError, fail, messageOf } from './messages.js';
import { withTimeout } from './clock.js';
import { attachToTab, waitForTabLoad } from './tabSession.js';
import { takeSnapshot } from './snapshot.js';
import { runStepInTab, assertNoDialog } from './steps.js';

// Throws the first rule a batch breaks. Nothing runs when this throws.
export function validateBatch(batchTabId, steps) {
  if (!Array.isArray(steps) || steps.length < 1 || steps.length > LIMITS.batchMaximumSteps) fail(MESSAGES.batchStepCount);
  steps.forEach((step, stepIndex) => {
    const stepNumber = stepIndex + 1;
    if (!step || typeof step !== 'object' || !BATCH_STEP_OPERATIONS.includes(step.operation)) fail(MESSAGES.batchStepOperation(stepNumber));
    if (step.tabId !== undefined && step.tabId !== batchTabId) fail(MESSAGES.batchStepTab(stepNumber, batchTabId));
    // Without a batch tabId an open step opens a new tab, which only step 1 may do.
    if (step.operation === 'open' && batchTabId === undefined && stepIndex > 0) fail(MESSAGES.batchOpenOnlyFirst(stepNumber));
  });
  if (batchTabId === undefined && steps[0].operation !== 'open') fail(MESSAGES.batchNeedsTab);
}

export function stepsNotRunSuffix(firstNotRunNumber, totalSteps) {
  if (firstNotRunNumber > totalSteps) return '';
  if (firstNotRunNumber === totalSteps) return ` Step ${totalSteps} did not run.`;
  return ` Steps ${firstNotRunNumber}-${totalSteps} did not run.`;
}

function stepOutcome(operation, stepResult) {
  const { tabState, ...visibleResult } = stepResult;
  return { operation, ...visibleResult };
}

// open without a tabId: a new unfocused tab in the owner's group.
async function openNewTabStep(bridge, taskRecord, step, deadline) {
  const openedTab = await bridge.tabPolicy.openNewTab(taskRecord, step.url);
  const loadState = await waitForTabLoad(bridge, openedTab.id, deadline);
  const stepResult = { tabId: openedTab.id, url: loadState.tab.url || step.url, title: loadState.tab.title ?? '' };
  if (!loadState.loaded) {
    stepResult.loading = true;
    return stepResult;
  }
  stepResult.tabState = await attachToTab(bridge, taskRecord, openedTab.id, { looksOnly: true, deadline });
  return stepResult;
}

export async function runBatch(bridge, taskRecord, request, { single = false } = {}) {
  const { clock } = bridge;
  const batchTabId = request.tabId;
  if (batchTabId !== undefined && !Number.isInteger(batchTabId)) fail(MESSAGES.tabIdRequired);
  const steps = request.steps;
  validateBatch(batchTabId, steps);

  const deadline = clock.now() + (single ? LIMITS.singleActionBudgetMs : LIMITS.batchBudgetMs);
  const tabWasOwnedOrClaimedBeforeCall =
    batchTabId !== undefined && (bridge.ownedTabs.get(batchTabId) === taskRecord.owner || bridge.claims.get(batchTabId)?.owner === taskRecord.owner);

  const stepResults = [];
  let tabState = null;
  let errorText;
  let firstError;
  let stoppedNote;
  let nextStepIndex = 0;

  const failStep = (stepIndex, error) => {
    firstError = error;
    errorText = `Step ${stepIndex + 1} (${steps[stepIndex].operation}) failed: ${messageOf(error)}${stepsNotRunSuffix(stepIndex + 2, steps.length)}`;
  };

  if (batchTabId === undefined) {
    try {
      const openResult = await withTimeout(clock, openNewTabStep(bridge, taskRecord, steps[0], deadline - LIMITS.batchStepReserveMs), deadline - clock.now(), MESSAGES.actionOutOfTime);
      tabState = openResult.tabState ?? null;
      stepResults.push(stepOutcome('open', openResult));
      if (openResult.loading) stoppedNote = `Stopped after step 1 because the page is still loading.${stepsNotRunSuffix(2, steps.length)}`;
    } catch (error) {
      failStep(0, error);
    }
    nextStepIndex = 1;
  } else {
    // Claim the tab before step 1 unless every step only looks.
    const looksOnly = steps.every((step) => LOOK_ONLY_OPERATIONS.includes(step.operation));
    tabState = await attachToTab(bridge, taskRecord, batchTabId, { looksOnly, deadline });
    assertNoDialog(tabState);
  }

  for (let stepIndex = nextStepIndex; stepIndex < steps.length && !errorText && !stoppedNote; stepIndex += 1) {
    const step = steps[stepIndex];
    const timeLeft = deadline - clock.now();
    if (timeLeft < LIMITS.batchStepReserveMs) {
      firstError = new BrowserOperationError(MESSAGES.batchOutOfTime(stepIndex + 1));
      errorText = `${MESSAGES.batchOutOfTime(stepIndex + 1)}${stepsNotRunSuffix(stepIndex + 1, steps.length)}`;
      break;
    }
    const stepDeadline = deadline - LIMITS.batchStepReserveMs;
    const stepContext = { deadline: stepDeadline, inBatchAfterFirstStep: stepIndex > 0, tabWasOwnedOrClaimedBeforeCall };
    try {
      const stepResult = await withTimeout(clock, runStepInTab(bridge, taskRecord, tabState, step, stepContext), stepDeadline - clock.now(), MESSAGES.actionOutOfTime);
      stepResults.push(stepOutcome(step.operation, stepResult));
      if (stepResult.loading) stoppedNote = `Stopped after step ${stepIndex + 1} because the page is still loading.${stepsNotRunSuffix(stepIndex + 2, steps.length)}`;
      else if (stepResult.dialog) stoppedNote = `Stopped after step ${stepIndex + 1} because a page dialog opened.${stepsNotRunSuffix(stepIndex + 2, steps.length)}`;
    } catch (error) {
      failStep(stepIndex, error);
    }
  }

  if (/browser access stopped/i.test(messageOf(firstError ?? ''))) throw firstError;
  // A failed single action reports only its error. Taking a snapshot the
  // model never sees would also wrongly count as "looked at this page".
  if (single && firstError) throw firstError;

  // One closing snapshot with the rest of the budget, and at least 1.5 s.
  let snapshot;
  let snapshotError;
  const snapshotDeadline = Math.max(deadline, clock.now() + LIMITS.batchFinalSnapshotMinimumMs);
  if (tabState && bridge.attachedTabs.get(tabState.tabId) === tabState) {
    try {
      snapshot = await withTimeout(clock, takeSnapshot(bridge, tabState, { deadline: snapshotDeadline }), snapshotDeadline - clock.now(), MESSAGES.didNotRespond);
    } catch (error) {
      if (/browser access stopped/i.test(messageOf(error))) throw error;
      snapshotError = messageOf(error);
    }
  } else {
    snapshotError = stepResults.some((stepResult) => stepResult.loading) ? MESSAGES.stillLoading : MESSAGES.chromeDetached;
  }

  if (single) {
    const flattened = { ...stepResults[0] };
    delete flattened.operation;
    if (snapshot) flattened.snapshot = snapshot;
    else flattened.snapshotError = snapshotError;
    return flattened;
  }

  const batchResult = { steps: stepResults };
  if (errorText) batchResult.error = errorText;
  if (stoppedNote) batchResult.note = stoppedNote;
  if (snapshot) batchResult.snapshot = snapshot;
  else batchResult.snapshotError = snapshotError;
  const resultTabId = tabState?.tabId ?? stepResults[0]?.tabId;
  if (resultTabId !== undefined) batchResult.tabId = resultTabId;
  return batchResult;
}
