import { rpc } from './api.js';

const EVERY_MIN = 1;          // one sample a minute
const IDLE_AFTER_SEC = 300;   // no keyboard/mouse for 5 minutes = idle

chrome.runtime.onInstalled.addListener(start);
chrome.runtime.onStartup.addListener(start);
function start() {
  chrome.alarms.create('sample', { periodInMinutes: EVERY_MIN });
  chrome.idle.setDetectionInterval(IDLE_AFTER_SEC);
  refreshBadge();
}
chrome.alarms.onAlarm.addListener(a => { if (a.name === 'sample') sample(); });
chrome.runtime.onMessage.addListener((msg, _s, reply) => {
  if (msg === 'sample-now') { sample(true).then(reply); return true; }
});

function siteOf(url) {
  try {
    const u = new URL(url);
    if (u.protocol === 'http:' || u.protocol === 'https:') return u.hostname.replace(/^www\./, '');
    if (u.protocol === 'file:') return 'local file';
    if (u.protocol === 'chrome:' || u.protocol === 'edge:') return 'browser page';
    return u.protocol.replace(':', '');
  } catch (e) { return 'unknown'; }
}

async function currentTab() {
  const win = await chrome.windows.getLastFocused({ populate: false }).catch(() => null);
  if (!win || !win.focused) return { domain: 'outside browser', title: 'Another app or the desktop' };
  const [tab] = await chrome.tabs.query({ active: true, windowId: win.id });
  if (!tab) return { domain: 'outside browser', title: '' };
  if (tab.incognito) return { domain: 'private window', title: '' };
  return { domain: siteOf(tab.url || tab.pendingUrl || ''), title: (tab.title || '').slice(0, 150) };
}

async function sample(force) {
  const { token } = await chrome.storage.local.get('token');
  if (!token) { await setState({ status: 'signed_out' }); return; }
  const state = await chrome.idle.queryState(IDLE_AFTER_SEC);
  const active = state === 'active';
  const tab = state === 'locked' ? { domain: 'screen locked', title: '' } : await currentTab();
  try {
    const r = await rpc('hrms_track', { p_token: token, p_domain: tab.domain, p_title: tab.title, p_secs: 60, p_active: active && state !== 'locked' });
    await setState({ status: r.tracking ? 'tracking' : r.reason, name: r.name, last: { ...tab, active, at: Date.now() } });
  } catch (e) {
    if (e.signedOut) { await chrome.storage.local.remove('token'); await setState({ status: 'signed_out', error: e.message }); }
    else await setState({ status: 'error', error: e.message });
  }
}

async function setState(s) {
  await chrome.storage.local.set({ state: { ...s, checked: Date.now() } });
  refreshBadge();
}

async function refreshBadge() {
  const { state } = await chrome.storage.local.get('state');
  const st = state && state.status;
  const map = { tracking: ['ON', '#1f9d55'], not_checked_in: ['OFF', '#8a8a8a'], checked_out: ['OFF', '#8a8a8a'], signed_out: ['!', '#e05500'], error: ['!', '#c0392b'] };
  const [text, color] = map[st] || ['', '#8a8a8a'];
  chrome.action.setBadgeText({ text });
  chrome.action.setBadgeBackgroundColor({ color });
}
