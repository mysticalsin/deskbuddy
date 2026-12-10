import { describeConnection } from './statusCopy.js';

const connectStep = document.getElementById('connect-step');
const connectLine = document.getElementById('connect-line');
const openAppButton = document.getElementById('open-app');
const pinStep = document.getElementById('pin-step');
const pinLine = document.getElementById('pin-line');
const mark = document.getElementById('mark');

// Name the browser the page runs in (Edge and Brave also load Chrome extensions).
function browserName() {
  const brands = navigator.userAgentData?.brands?.map((brand) => brand.brand) ?? [];
  if (brands.some((brand) => /Edge/i.test(brand))) return 'Edge';
  if (navigator.brave) return 'Brave';
  return 'Chrome';
}
for (const label of document.querySelectorAll('#browser-name, .browser-label')) label.textContent = browserName();

async function refreshConnection() {
  let status = null;
  try {
    status = await chrome.runtime.sendMessage({ type: 'status' });
  } catch {
    status = null;
  }
  const copy = describeConnection(status);
  const connected = status?.state === 'connected' || status?.state === 'working';
  connectStep.classList.toggle('done', connected);
  connectStep.querySelector('.badge').textContent = connected ? '✓' : '2';
  connectLine.textContent = connected ? 'Connected. Deskbuddy can use this browser when you ask it to.' : copy.line;
  connectLine.classList.toggle('breathing', copy.breathing);
  openAppButton.classList.toggle('hidden', copy.action !== 'openApp' && copy.action !== 'openSettings');
  openAppButton.textContent = copy.action === 'openSettings' ? 'Open Deskbuddy settings' : 'Open Deskbuddy';
  mark.className = `mark ${copy.markLook === 'working' ? 'working' : copy.markLook === 'on' ? '' : 'off'}`;
}

async function refreshPin() {
  try {
    const settings = await chrome.action.getUserSettings();
    const pinned = settings.isOnToolbar === true;
    pinStep.classList.toggle('done', pinned);
    pinStep.querySelector('.badge').textContent = pinned ? '✓' : '3';
    if (pinned) pinLine.textContent = 'Pinned. The dot turns blue while Deskbuddy works.';
  } catch {
    // Older browsers cannot tell; keep the instructions.
  }
}

openAppButton.addEventListener('click', () => chrome.runtime.sendMessage({ type: 'openApp' }));
chrome.runtime.sendMessage({ type: 'connect' }).catch(() => {});
refreshConnection();
refreshPin();
setInterval(() => {
  refreshConnection();
  refreshPin();
}, 1000);
