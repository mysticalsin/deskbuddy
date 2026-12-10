// What the popup and welcome page say for each connection state. Pure, so it
// can be tested without a browser.

export function describeConnection(status, { stalled = false } = {}) {
  if (stalled) {
    return {
      line: "The extension isn't answering. Restarting it usually fixes this.",
      pill: null,
      action: 'restart',
      breathing: false,
      markLook: 'off',
    };
  }
  const state = status?.state ?? 'checking';
  switch (state) {
    case 'setup':
      return { line: 'Deskbuddy is not set up for this browser yet. Open Deskbuddy and turn on the browser connection.', pill: null, action: 'openApp', breathing: false, markLook: 'off' };
    case 'offline':
      return { line: 'Deskbuddy is not running. Open it to let it use this browser.', pill: null, action: 'openApp', breathing: false, markLook: 'off' };
    case 'profile':
      return { line: 'Deskbuddy is using another Chrome profile. To use this one, pick it in Deskbuddy under Settings → Browser.', pill: { text: 'Paused', look: 'paused' }, action: 'openSettings', breathing: false, markLook: 'off' };
    case 'connected':
      return { line: 'Ready. Ask Deskbuddy to do something in your browser.', pill: null, action: null, breathing: false, markLook: 'on' };
    case 'working': {
      const jobCount = status?.jobs?.length ?? status?.active ?? 1;
      return { line: '', pill: { text: jobCount > 1 ? `${jobCount} working` : 'Working', look: 'working' }, action: 'stop', stopLabel: jobCount > 1 ? 'Stop all jobs' : 'Stop the job', breathing: false, markLook: 'working' };
    }
    default:
      return { line: 'Looking for Deskbuddy…', pill: null, action: null, breathing: true, markLook: 'off' };
  }
}

export const STOPPED_LINE = "Stopped. Deskbuddy won't use your browser again until you ask it to.";
