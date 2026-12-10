// Time and sequencing helpers. Everything that waits goes through a clock
// object so tests can run the same code on virtual time.

import { fail } from './messages.js';

export const realClock = Object.freeze({
  now: () => Date.now(),
  sleep: (milliseconds) => new Promise((resolve) => setTimeout(resolve, Math.max(0, milliseconds))),
  setTimer: (callback, milliseconds) => {
    const timerHandle = setTimeout(callback, Math.max(0, milliseconds));
    return () => clearTimeout(timerHandle);
  },
});

// Races work against a timer. On expiry it fails with timeoutMessage; the
// work keeps running in the background but its outcome is ignored.
export function withTimeout(clock, workPromise, timeoutMilliseconds, timeoutMessage) {
  return new Promise((resolve, reject) => {
    let settled = false;
    const cancelTimer = clock.setTimer(() => {
      if (settled) return;
      settled = true;
      try {
        fail(timeoutMessage);
      } catch (timeoutError) {
        reject(timeoutError);
      }
    }, timeoutMilliseconds);
    Promise.resolve(workPromise).then(
      (value) => {
        if (settled) return;
        settled = true;
        cancelTimer();
        resolve(value);
      },
      (error) => {
        if (settled) return;
        settled = true;
        cancelTimer();
        reject(error);
      },
    );
  });
}

// One promise chain per key: work for the same key runs one at a time.
export class KeyedQueue {
  constructor() {
    this.tailByKey = new Map();
  }

  run(key, work) {
    const previousTail = this.tailByKey.get(key) ?? Promise.resolve();
    const result = previousTail.catch(() => {}).then(work);
    const newTail = result.catch(() => {});
    this.tailByKey.set(key, newTail);
    newTail.then(() => {
      if (this.tailByKey.get(key) === newTail) this.tailByKey.delete(key);
    });
    return result;
  }
}
