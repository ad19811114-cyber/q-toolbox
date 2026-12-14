const base = 'https://zqpqneoqwijjwyfujinn.supabase.co';
const key = 'sb_publishable_d1_3PfjEdOo3rGnfQ9LBEw_0uXrTjtY';

export const el = id => document.getElementById(id);
export const status = message => { el('status').textContent = message; };
export const storeId = () => el('store').value;

let token = '', generation = 0, expiry, busy = false, clearPrivate;

function reset() {
  generation++;
  clearTimeout(expiry);
  token = '';
  clearPrivate?.();
  el('store').replaceChildren();
  el('login').reset();
  el('work').hidden = true;
  el('login').hidden = false;
}

export async function request(path, method = 'GET', body) {
  const current = generation;
  const response = await fetch(base + path, {
    method, cache: 'no-store', credentials: 'omit', referrerPolicy: 'no-referrer',
    headers: {apikey: key, 'Content-Type': 'application/json', ...(token && {Authorization: 'Bearer ' + token})},
    ...(body !== undefined && {body: JSON.stringify(body)})
  });
  const raw = await response.text();
  if (current !== generation) throw new Error('セッションが終了しました。');
  if (!response.ok) {
    if (response.status === 401 || response.status === 403) {
      reset();
      throw new Error('アクセスできません。所属店舗とログイン状態を確認してください。');
    }
    if (response.status === 409) throw new Error('記録が更新されました。再読み込みしてください。');
    if (path.startsWith('/auth/')) throw new Error('ログインできませんでした。登録メールとパスワードを確認してください。');
    throw new Error('データを処理できませんでした（HTTP ' + response.status + '）。');
  }
  return raw ? JSON.parse(raw) : null;
}

export const rpc = (name, params) => request('/rest/v1/rpc/' + name, 'POST', params);

export async function run(task) {
  if (busy) return;
  busy = true;
  el('loginFields').disabled = el('workFields').disabled = true;
  try { await task(); }
  catch (error) { status(error instanceof TypeError ? '通信できませんでした。再読み込みして保存状態を確認してください。' : error.message); }
  finally {
    busy = false;
    el('loginFields').disabled = el('workFields').disabled = false;
  }
}

export function startStaffApp(clear, load) {
  clearPrivate = clear;
  el('login').onsubmit = event => {
    event.preventDefault();
    run(async () => {
      const email = el('mail').value.trim(), password = el('pw').value;
      el('pw').value = '';
      try {
        const auth = await request('/auth/v1/token?grant_type=password', 'POST', {email, password});
        if (!auth.access_token) throw new Error('ログインできませんでした。');
        token = auth.access_token;
        expiry = setTimeout(() => { reset(); status('セッションが終了しました。再ログインしてください。'); }, auth.expires_in * 1000);
        const stores = await request('/rest/v1/stores?select=id,name&order=name.asc,id.asc');
        if (!stores.length) throw new Error('このアカウントには所属店舗がありません。');
        el('store').replaceChildren(...stores.map(s => new Option(s.name, s.id)));
      } catch (error) { reset(); throw error; }
      el('work').hidden = false;
      el('login').hidden = true;
      clear();
      await load();
    });
  };
  el('store').onchange = () => run(async () => { clear(); await load(); });
  el('logout').onclick = () => run(async () => {
    try { await request('/auth/v1/logout?scope=local', 'POST'); }
    finally { reset(); status('ログアウトしました。'); }
  });
  window.addEventListener('pagehide', () => { reset(); status(''); });
}
