import {el, status, storeId, request, rpc, run, startStaffApp} from './staff.js';

const fields = {type: 'タイプ', grape: '品種・産地', food: '料理', budget: 'グラス予算（円）'};
const prefix = '【接客】';
const types = {
  赤: '軽めならピノ・ノワール、しっかりした味ならシラーのグラスを候補に。',
  白: '爽やかならソーヴィニヨン・ブラン、コクがお好みならシャルドネを候補に。',
  泡: '辛口と果実味のあるスパークリングのどちらがお好みか伺う。',
  ロゼ: 'ロゼの甘辛と、お料理に合わせたいかを伺う。',
  オレンジ: 'オレンジワインの渋みの強さを確認してからご案内。'
};
let page = 0, search = '', profile, stats;

export function readTaste(memo) {
  const empty = {type: '', grape: '', food: '', budget: ''};
  for (const line of (memo || '').split('\n').reverse()) {
    const tagged = line.startsWith(prefix);
    const parts = (tagged ? line.slice(prefix.length) : line).split(' / ');
    const result = {...empty};
    let valid = true;
    for (const part of parts) {
      const field = Object.keys(fields).find(k => part.startsWith(fields[k] + ': '));
      if (!field) { valid = false; break; }
      const value = part.slice(fields[field].length + 2);
      result[field] = tagged ? value.replace(/\\([\\/])/g, '$1') : value;
    }
    if (valid) return result;
  }
  return empty;
}

function tasteValues() {
  const data = Object.fromEntries(Object.keys(fields).map(k => [k, el(k).value.trim()]));
  if (el('budget').validity.badInput || (data.budget && (!/^\d+$/.test(data.budget) || Number(data.budget) > 1000000))) {
    throw new Error('グラス予算は0〜1,000,000円の整数で入力してください。');
  }
  if (data.budget) data.budget = String(Number(data.budget));
  return data;
}

function clearProfile() {
  profile = stats = null;
  el('detail').hidden = true;
  el('existing').textContent = el('proposal').textContent = '';
  el('visitStats').replaceChildren();
  for (const key of Object.keys(fields)) el(key).value = '';
}

function clearPage() {
  clearProfile();
  page = 0; search = '';
  el('search').value = '';
  el('customer').replaceChildren();
}

async function load() {
  clearProfile();
  el('customer').replaceChildren();
  el('prev').disabled = el('next').disabled = true;
  const rows = await rpc('q_find_crm_customers', {p_store_id: storeId(), p_search: search, p_skip: page * 100});
  const visible = rows.slice(0, 100);
  el('customer').replaceChildren(new Option('選択してください', ''), ...visible.map(row => new Option(row.full_name, row.id)));
  el('prev').disabled = page === 0; el('next').disabled = rows.length <= 100;
  status(visible.length ? (page + 1) + 'ページ目 · ' + visible.length + '件' : '該当する顧客はありません。');
}

async function openProfile() {
  clearProfile();
  const id = el('customer').value;
  if (!id) { status('顧客を選択してください。'); return; }
  const [rows, metrics] = await Promise.all([
    request('/rest/v1/customers?select=id,preferences&store_id=eq.' + encodeURIComponent(storeId()) + '&id=eq.' + encodeURIComponent(id)),
    rpc('q_customer_visit_stats', {p_store_id: storeId(), p_customer_id: id})
  ]);
  if (rows.length !== 1 || metrics.length !== 1) throw new Error('顧客を読み込めません。再検索してください。');
  profile = rows[0]; stats = metrics[0];
  const stored = readTaste(profile.preferences);
  for (const key of Object.keys(fields)) el(key).value = stored[key];
  el('existing').textContent = profile.preferences || '記録はまだありません。';
  const yen = n => n == null ? '未入力' : '¥' + Math.round(n).toLocaleString('ja-JP');
  const values = [
    ['来店記録', stats.visits + '回'], ['最終来店', stats.last_visit || '記録なし'],
    ['累計利用額', yen(stats.total)], ['来店あたり平均', yen(stats.average)],
    ['金額入力', stats.priced + '件'], ['平均来店間隔', stats.mean_gap == null ? '記録不足' : Number(stats.mean_gap).toFixed(1) + '日']
  ];
  for (const [label,value] of values) {
    const box = document.createElement('div'), term = document.createElement('dt'), detail = document.createElement('dd');
    term.textContent = label; detail.textContent = value; box.append(term,detail); el('visitStats').append(box);
  }
  el('detail').hidden = false;
  status('台帳と全期間の来店履歴を読み込みました。');
}

function suggest() {
  const {type, grape, food, budget} = tasteValues();
  const lines = [stats.visits > 1 ? '前回の一杯の感想を伺う。' : '最初に今日の気分を伺う。',
    types[type] || '赤・白・泡のどれがお好みか尋ねる。'];
  if (grape) lines.push('「' + grape + '」の在庫を確認する。');
  if (food) {
    const pairing = /生ハム|チーズ/.test(food) ? '塩味に合う酸のあるワイン' :
      /魚|刺身|牡蠣/.test(food) ? '魚介に合う爽やかな白や泡' :
      /牛|ステーキ/.test(food) ? 'ソースの濃さに合う赤' : '料理の味の強さに合う一杯';
    lines.push('「' + food + '」には' + pairing + 'も候補に。');
  }
  lines.push(budget ? 'グラスは' + Number(budget).toLocaleString('ja-JP') + '円以内で、当日の価格を確認する。' : 'グラスの希望予算を伺う。');
  if (profile.preferences && !Object.values(readTaste(profile.preferences)).some(Boolean)) lines.push('台帳の自由記述も接客前に確認する。');
  el('proposal').textContent = lines.join(' ');
}

async function save() {
  const values = tasteValues();
  if (!Object.values(values).some(Boolean)) throw new Error('好みを1項目以上入力してください。');
  const old = profile.preferences;
  if (JSON.stringify(values) === JSON.stringify(readTaste(old))) { status('同じ好みが既に保存されています。'); return; }
  const escape = s => s.replaceAll('\\', '\\\\').replaceAll(' / ', ' \\/ ');
  const entry = prefix + Object.entries(values).filter(([,v]) => v).map(([k,v]) => fields[k] + ': ' + escape(v)).join(' / ');
  const next = old ? old + '\n' + entry : entry;
  if (Array.from(next).length > 2000) throw new Error('台帳の好み欄の上限は2,000文字です。台帳で過去の記録を整理してください。');
  const id = await rpc('q_crm_save_customer', {p_store_id: storeId(), p_customer_id: profile.id, p_before: {preferences: old}, p_changes: {preferences: next}});
  if (!id) throw new Error('別の編集または削除を検出しました。保存内容を再読込してください。');
  await openProfile();
  if (profile.preferences !== next) throw new Error('保存後に内容が変わりました。最新の記録を確認してください。');
  status('好みを台帳に追記し、再読み込みで確認しました。');
}

el('lookup').onsubmit = event => { event.preventDefault(); run(() => { page = 0; search = el('search').value.trim(); return load(); }); };
el('prev').onclick = () => run(() => { page--; return load(); });
el('next').onclick = () => run(() => { page++; return load(); });
el('customer').onchange = el('refresh').onclick = () => run(openProfile);
el('suggest').onclick = () => run(suggest);
el('save').onclick = () => run(save);
for (const key of Object.keys(fields)) el(key).oninput = () => { el('proposal').textContent = ''; };
startStaffApp(clearPage, load);
