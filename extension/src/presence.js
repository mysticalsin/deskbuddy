// The presence overlay: glow, cursor and speech bubble drawn in the
// isolated world while a job works in a tab. Always best effort: a failure
// to draw never fails the operation.

import { LIMITS, DEFAULT_CURSOR_COLOR } from './limits.js';
import { messageOf } from './messages.js';
import { ensureIsolatedWorld, evaluateInPage } from './tabSession.js';
import { presenceInPage, expressionCalling, REMOVE_PRESENCE_EXPRESSION } from './pageFunctions.js';

// Short default lines when the app sent no progress line for this turn.
const DEFAULT_LINES = Object.freeze({
  look: 'looking at the page',
  click: 'clicking',
  type: 'typing',
});

function defaultLineFor(operation) {
  if (['fill', 'type', 'press'].includes(operation)) return DEFAULT_LINES.type;
  if (['click', 'click_at', 'drag_at', 'hover_at', 'dialog', 'upload'].includes(operation)) return DEFAULT_LINES.click;
  return DEFAULT_LINES.look;
}

async function runPresence(bridge, tabState, presenceOptions) {
  try {
    const contextId = await ensureIsolatedWorld(bridge, tabState);
    await evaluateInPage(bridge, tabState, expressionCalling(presenceInPage, presenceOptions), { contextId, timeoutMs: LIMITS.locateMs });
  } catch (error) {
    if (/browser access stopped/i.test(messageOf(error))) throw error;
  }
}

export async function showPresence(bridge, taskRecord, tabState, { operation, point, click = false } = {}) {
  if (tabState.dialog) return;
  const presenceOptions = {
    action: 'show',
    color: taskRecord.cursorColor ?? DEFAULT_CURSOR_COLOR,
    // With the popup toggle off only the glow is drawn: no cursor, no bubble.
    cursor: bridge.cursorOverlayEnabled,
    say: taskRecord.say ?? defaultLineFor(operation),
    point: bridge.cursorOverlayEnabled && point ? point : null,
    click: bridge.cursorOverlayEnabled && click,
    glideMs: LIMITS.cursorGlideMs,
  };
  await runPresence(bridge, tabState, presenceOptions);
}

export async function hidePresenceForScreenshot(bridge, tabState) {
  await runPresence(bridge, tabState, { action: 'hide' });
}

export async function unhidePresenceAfterScreenshot(bridge, tabState) {
  await runPresence(bridge, tabState, { action: 'unhide' });
}

// At the end of a turn. Uses the main world so it works even if the
// isolated world went away with a navigation.
export async function removePresence(bridge, tabState) {
  if (tabState.dialog) return;
  try {
    await bridge.chrome.debugger.sendCommand({ tabId: tabState.tabId }, 'Runtime.evaluate', { expression: REMOVE_PRESENCE_EXPRESSION, returnByValue: true });
  } catch {
    // The tab may already be gone.
  }
}
