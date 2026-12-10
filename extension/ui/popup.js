import { describeConnection, STOPPED_LINE } from './statusCopy.js';
import { STORAGE_KEYS } from '../src/limits.js';

const CURSOR_OVERLAY_KEY = STORAGE_KEYS.cursorOverlay;
const STATUS_TIMEOUT_MS = 1500;

const elements = {
  mark: document.getElementById('mark'),
  pill: document.getElementById('pill'),
  line: document.getElementById('line'),
  jobs: document.getElementById('jobs'),
  stop: document.getElementById('stop'),
  openApp: document.getElementById('open-app'),
  restart: document.getElementById('restart'),
  diagnostics: document.getElementById('diagnostics'),
  cursorToggle: document.getElementById('cursor-toggle'),
};

let unansweredStatusRequests = 0;
let stoppedMessageUntil = 0;
let diagnosticsShown = false;

function sendToWorker(message, timeoutMs = STATUS_TIMEOUT_MS) {
  return new Promise((resolve) => {
    const timer = setTimeout(() => resolve(null), timeoutMs);
    chrome.runtime.sendMessage(message).then(
      (response) => {
        clearTimeout(timer);
        resolve(response ?? null);
      },
      () => {
        clearTimeout(timer);
        resolve(null);
      },
    );
  });
}

function renderJobs(jobs) {
  elements.jobs.replaceChildren();
  for (const job of (jobs ?? []).slice(0, 3)) {
    const card = document.createElement('div');
    card.className = 'job';
    const name = document.createElement('div');
    name.className = 'job-name';
    name.textContent = job.name;
    card.append(name);
    if (job.doing) {
      const doing = document.createElement('div');
      doing.className = 'job-doing';
      doing.textContent = job.doing;
      card.append(doing);
    }
    for (const tab of job.tabs.slice(0, 3)) {
      const row = document.createElement('div');
      row.className = 'job-tab';
      const dot = document.createElement('span');
      dot.className = 'tab-dot';
      const title = document.createElement('span');
      title.className = 'tab-title';
      title.textContent = tab.title || tab.url;
      title.title = tab.url;
      const showButton = document.createElement('button');
      showButton.className = 'quiet small';
      showButton.textContent = 'Show';
      showButton.addEventListener('click', () => sendToWorker({ type: 'focusTab', tabId: tab.id }));
      row.append(dot, title, showButton);
      card.append(row);
    }
    const hiddenTabCount = Math.max(0, job.tabs.length - 3) + (job.moreTabs ?? 0);
    if (hiddenTabCount > 0) {
      const more = document.createElement('div');
      more.className = 'job-more';
      more.textContent = `+${hiddenTabCount} more`;
      card.append(more);
    }
    elements.jobs.append(card);
  }
}

function render(status, stalled) {
  const copy = describeConnection(status, { stalled });
  elements.mark.className = `mark ${copy.markLook === 'working' ? 'working' : copy.markLook === 'on' ? '' : 'off'}`;
  const showingStopped = Date.now() < stoppedMessageUntil;
  elements.line.textContent = showingStopped ? STOPPED_LINE : copy.line;
  elements.line.classList.toggle('breathing', copy.breathing && !showingStopped);
  elements.line.classList.toggle('hidden', !showingStopped && copy.line === '');
  elements.pill.classList.toggle('hidden', !copy.pill);
  if (copy.pill) {
    elements.pill.textContent = copy.pill.text;
    elements.pill.className = `pill ${copy.pill.look}`;
  }
  elements.stop.classList.toggle('hidden', copy.action !== 'stop');
  if (copy.stopLabel) elements.stop.textContent = copy.stopLabel;
  elements.openApp.classList.toggle('hidden', copy.action !== 'openApp' && copy.action !== 'openSettings');
  elements.openApp.textContent = copy.action === 'openSettings' ? 'Open Deskbuddy settings' : 'Open Deskbuddy';
  elements.restart.classList.toggle('hidden', copy.action !== 'restart');
  renderJobs(status?.state === 'working' ? status.jobs : []);
  const problems = status?.startupProblems ?? [];
  if (problems.length > 0 && !diagnosticsShown) {
    elements.diagnostics.textContent = `Startup problems:\n${problems.join('\n')}`;
    elements.diagnostics.classList.remove('hidden');
  }
}

// When the worker stops answering, show what we can find out locally.
async function showDiagnostics() {
  if (diagnosticsShown) return;
  diagnosticsShown = true;
  const findings = [];
  try {
    const registration = await navigator.serviceWorker?.getRegistration?.();
    findings.push(`service worker: ${registration?.active ? registration.active.state : 'not registered'}`);
  } catch (error) {
    findings.push(`service worker: ${error.message}`);
  }
  try {
    const response = await fetch(chrome.runtime.getURL('background.js'));
    findings.push(`background.js: ${response.ok ? 'present' : `HTTP ${response.status}`}`);
  } catch (error) {
    findings.push(`background.js: ${error.message}`);
  }
  try {
    await import('../src/bridge.js');
    findings.push('modules: load fine');
  } catch (error) {
    findings.push(`modules: ${error.message}`);
  }
  elements.diagnostics.textContent = findings.join('\n');
  elements.diagnostics.classList.remove('hidden');
}

async function refresh() {
  const status = await sendToWorker({ type: 'status' });
  if (status) unansweredStatusRequests = 0;
  else unansweredStatusRequests += 1;
  const stalled = unansweredStatusRequests >= 2;
  render(status, stalled);
  if (stalled) showDiagnostics();
}

elements.stop.addEventListener('click', async () => {
  elements.stop.disabled = true;
  await sendToWorker({ type: 'stop' }, 10000);
  elements.stop.disabled = false;
  stoppedMessageUntil = Date.now() + 4000;
  refresh();
});
elements.openApp.addEventListener('click', () => sendToWorker({ type: 'openApp' }));
elements.restart.addEventListener('click', () => chrome.runtime.reload());
elements.cursorToggle.addEventListener('change', () => {
  chrome.storage.local.set({ [CURSOR_OVERLAY_KEY]: elements.cursorToggle.checked });
});

chrome.storage.local.get(CURSOR_OVERLAY_KEY).then((stored) => {
  elements.cursorToggle.checked = stored[CURSOR_OVERLAY_KEY] !== false;
});
sendToWorker({ type: 'connect' });
refresh();
setInterval(refresh, 1000);
