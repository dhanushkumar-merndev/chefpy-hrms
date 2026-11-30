import { rpc } from './api.js';
const $ = s => document.querySelector(s);

async function show() {
  const { token, state } = await chrome.storage.local.get(['token', 'state']);
  $('#signin').hidden = !!token; $('#on').hidden = !token;
  if (!token) { if (state && state.status === 'signed_out' && state.error) $('#err').textContent = state.error; return; }
  const s = state || {};
  $('#who').textContent = s.name ? `Signed in as ${s.name}` : 'Signed in';
  const box = $('#status');
  const txt = { tracking: ['Tracking: you are checked in', 'ok'], not_checked_in: ['Not tracking: check in on Chefpy HRMS to start', 'off'],
    checked_out: ['Not tracking: you have checked out for today', 'off'], error: ['Could not reach Chefpy HRMS. Retrying every minute.', 'bad'] }[s.status] || ['Starting…', 'off'];
  box.textContent = txt[0]; box.className = 'status ' + txt[1];
  const l = s.last;
  $('#now').innerHTML = s.status === 'tracking' && l ? `Last recorded: <b>${esc(l.domain)}</b>${l.title ? ' · ' + esc(l.title) : ''}${l.active ? '' : ' (idle)'}` : '';
}
const esc = t => String(t).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

$('#f').addEventListener('submit', async e => {
  e.preventDefault();
  const b = $('#f button'); b.disabled = true; b.textContent = 'Signing in…'; $('#err').textContent = '';
  try {
    const r = await rpc('hrms_login', { p_id: $('#uid').value.trim().toUpperCase(), p_pw: $('#pw').value });
    await chrome.storage.local.set({ token: r.token, state: { status: 'starting', name: r.name } });
    await chrome.runtime.sendMessage('sample-now');
  } catch (err) { $('#err').textContent = err.message; }
  b.disabled = false; b.textContent = 'Sign in'; $('#pw').value = ''; show();
});
$('#out').addEventListener('click', async () => {
  const { token } = await chrome.storage.local.get('token');
  if (token) rpc('hrms_logout', { p_token: token }).catch(() => {});
  await chrome.storage.local.remove(['token', 'state']); chrome.action.setBadgeText({ text: '' }); show();
});
chrome.storage.onChanged.addListener(show);
show();
