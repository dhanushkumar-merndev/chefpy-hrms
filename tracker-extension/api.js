import { SUPABASE_URL, SUPABASE_KEY } from './config.js';

export async function rpc(fn, args) {
  const headers = { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' };
  if (!/^sb_/.test(SUPABASE_KEY)) headers.Authorization = 'Bearer ' + SUPABASE_KEY;
  let r;
  try {
    r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${fn}`, { method: 'POST', headers, body: JSON.stringify(args || {}) });
  } catch (e) {
    const err = new Error('No internet connection'); err.offline = true; throw err;
  }
  const text = await r.text();
  let j = null; try { j = text ? JSON.parse(text) : null; } catch (e) {}
  if (!r.ok) {
    const err = new Error((j && j.message) || `Server error ${r.status}`);
    err.signedOut = (j && j.code === '28000') || /session has ended/i.test(err.message);
    throw err;
  }
  return j;
}
