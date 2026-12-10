// Mouse and keyboard through CDP Input.* events, plus turning an element
// into a safe click point.

import { MESSAGES, fail } from './messages.js';
import { sendInputCommand, callFunctionOnObject } from './tabSession.js';
import { clickTargetInPage } from './pageFunctions.js';

// The only keys the model may press, with what Chrome needs to synthesise them.
export const ALLOWED_KEYS = Object.freeze({
  Enter: { key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13, text: '\r' },
  Tab: { key: 'Tab', code: 'Tab', windowsVirtualKeyCode: 9 },
  Escape: { key: 'Escape', code: 'Escape', windowsVirtualKeyCode: 27 },
  ArrowUp: { key: 'ArrowUp', code: 'ArrowUp', windowsVirtualKeyCode: 38 },
  ArrowDown: { key: 'ArrowDown', code: 'ArrowDown', windowsVirtualKeyCode: 40 },
  ArrowLeft: { key: 'ArrowLeft', code: 'ArrowLeft', windowsVirtualKeyCode: 37 },
  ArrowRight: { key: 'ArrowRight', code: 'ArrowRight', windowsVirtualKeyCode: 39 },
  Backspace: { key: 'Backspace', code: 'Backspace', windowsVirtualKeyCode: 8 },
  Delete: { key: 'Delete', code: 'Delete', windowsVirtualKeyCode: 46 },
  PageDown: { key: 'PageDown', code: 'PageDown', windowsVirtualKeyCode: 34 },
  PageUp: { key: 'PageUp', code: 'PageUp', windowsVirtualKeyCode: 33 },
  Home: { key: 'Home', code: 'Home', windowsVirtualKeyCode: 36 },
  End: { key: 'End', code: 'End', windowsVirtualKeyCode: 35 },
});

// Keys that change content or submit: only allowed after the model has
// looked at this exact page with a full snapshot.
export const KEYS_NEEDING_SNAPSHOT = new Set(['Enter', 'Backspace', 'Delete']);

export async function pressKey(bridge, tabState, keyName, expectedEpoch) {
  const keyDefinition = ALLOWED_KEYS[keyName];
  if (!keyDefinition) fail(MESSAGES.unsupportedKey);
  const downParams = {
    type: keyDefinition.text ? 'keyDown' : 'rawKeyDown',
    key: keyDefinition.key,
    code: keyDefinition.code,
    windowsVirtualKeyCode: keyDefinition.windowsVirtualKeyCode,
    nativeVirtualKeyCode: keyDefinition.windowsVirtualKeyCode,
  };
  if (keyDefinition.text) {
    downParams.text = keyDefinition.text;
    downParams.unmodifiedText = keyDefinition.text;
  }
  const downResult = await sendInputCommand(bridge, tabState, 'Input.dispatchKeyEvent', downParams, expectedEpoch);
  if (downResult?.dialogOpened) return;
  await sendInputCommand(bridge, tabState, 'Input.dispatchKeyEvent', {
    type: 'keyUp',
    key: keyDefinition.key,
    code: keyDefinition.code,
    windowsVirtualKeyCode: keyDefinition.windowsVirtualKeyCode,
    nativeVirtualKeyCode: keyDefinition.windowsVirtualKeyCode,
  }, undefined);
}

export async function moveMouse(bridge, tabState, x, y, expectedEpoch) {
  return sendInputCommand(bridge, tabState, 'Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, button: 'none' }, expectedEpoch);
}

export async function clickMouseAt(bridge, tabState, x, y, expectedEpoch) {
  const moveResult = await moveMouse(bridge, tabState, x, y, expectedEpoch);
  if (moveResult?.dialogOpened) return;
  const pressResult = await sendInputCommand(bridge, tabState, 'Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', buttons: 1, clickCount: 1 }, expectedEpoch);
  if (pressResult?.dialogOpened) return;
  // The release must follow the press even if the press started a navigation.
  await sendInputCommand(bridge, tabState, 'Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', buttons: 0, clickCount: 1 }, undefined);
}

export async function dragMouse(bridge, tabState, fromX, fromY, toX, toY, expectedEpoch) {
  const moveResult = await moveMouse(bridge, tabState, fromX, fromY, expectedEpoch);
  if (moveResult?.dialogOpened) return;
  await sendInputCommand(bridge, tabState, 'Input.dispatchMouseEvent', { type: 'mousePressed', x: fromX, y: fromY, button: 'left', buttons: 1, clickCount: 1 }, expectedEpoch);
  const stepCount = 12;
  for (let stepIndex = 1; stepIndex <= stepCount; stepIndex += 1) {
    const stepX = fromX + ((toX - fromX) * stepIndex) / stepCount;
    const stepY = fromY + ((toY - fromY) * stepIndex) / stepCount;
    const stepResult = await sendInputCommand(bridge, tabState, 'Input.dispatchMouseEvent', { type: 'mouseMoved', x: stepX, y: stepY, button: 'left', buttons: 1 }, undefined);
    if (stepResult?.dialogOpened) return;
    await bridge.clock.sleep(16);
  }
  await sendInputCommand(bridge, tabState, 'Input.dispatchMouseEvent', { type: 'mouseReleased', x: toX, y: toY, button: 'left', buttons: 0, clickCount: 1 }, undefined);
}

export async function mouseWheel(bridge, tabState, x, y, deltaY, expectedEpoch) {
  return sendInputCommand(bridge, tabState, 'Input.dispatchMouseEvent', { type: 'mouseWheel', x, y, deltaX: 0, deltaY }, expectedEpoch);
}

export async function clickTargetOf(bridge, tabState, objectId) {
  return (await callFunctionOnObject(bridge, tabState, objectId, clickTargetInPage)) ?? { error: 'notClickable' };
}

// Turns a click-target error code from the page into the app-facing message.
export function failForClickTargetError(clickTarget) {
  switch (clickTarget.error) {
    case 'gone':
      fail(MESSAGES.elementDisappeared);
      break;
    case 'invisible':
      fail(MESSAGES.notVisible);
      break;
    case 'offScreen':
      fail(MESSAGES.offScreen(clickTarget.detail ?? 'outside the viewport'));
      break;
    case 'outsidePage':
      fail(MESSAGES.outsidePage);
      break;
    case 'noArea':
      fail(MESSAGES.noVisibleArea);
      break;
    default:
      fail(MESSAGES.notClickable);
  }
}

export function describeObscuringLayer(obscured) {
  return `${obscured.role} "${obscured.name}"`;
}
