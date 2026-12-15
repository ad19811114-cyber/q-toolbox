import {el, status, storeId, rpc, run, startStaffApp} from './staff.js';

const states = {unknown:'同意未確認',declined:'連絡停止',no_visits:'来店記録なし',waiting:'次回の目安まで待機',due:'フォロー候補',snoozed:'保留中',handled:'対応済み'};
let page = 0, search = '';
function clear() {
  page = 0; search = '';
  el('search').value = ''; el('view').value = 'due';
  el('list').replaceChildren();
}
function paragraph(parent, value) {
  const p = document.createElement('p'); p.textContent = value; parent.append(p);
}
function button(parent, label, action) {
  const b = document.createElement('button'); b.type = 'button'; b.textContent = label;
  b.onclick = () => run(action); parent.append(b);
}
async function change(row, action) {
  const prompts = {granted:'ご本人から再来店案内の連絡同意を得たことを記録しますか？',declined:'この方への再来店案内を停止しますか？',handled:'実際に対応したことを記録しますか？ 次の来店まで候補から外れます。'};
  if (prompts[action] && !confirm(prompts[action])) return;
  const saved = await rpc('q_revisit_apply',{p_store_id:storeId(),p_customer_id:row.customer_id,p_action:action,p_revision:row.revision,p_last_visit:row.last_visit});
  await load();
  status(saved ? '更新した一覧を読み込みました。' : '来店履歴または対応状況が変わりました。最新の一覧をご確認ください。');
}
function render(row) {
  const card = document.createElement('article'), title = document.createElement('h2');
  title.textContent = row.full_name; card.append(title);
  paragraph(card,states[row.state] || '状況未確認');
  if (row.last_visit) { const today=new Intl.DateTimeFormat('sv-SE',{timeZone:'Asia/Tokyo',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date()); const elapsed=(Date.parse(today)-Date.parse(row.last_visit))/86400000; paragraph(card,'最終来店 '+row.last_visit+' · 経過 '+elapsed+'日 · 来店 '+row.visit_days+'日 · 次回目安 '+row.due_on); if(elapsed>=90)paragraph(card,'長期未訪問（90日以上）'); if(row.visit_days>=2)paragraph(card,'フォロー周期 '+row.cycle_days+'日（平均間隔を7〜90日に調整）'); }
  if (row.state === 'snoozed') paragraph(card,'保留期限 '+row.snooze_until);
  if (row.handled_on) paragraph(card,'対応日 '+row.handled_on+(row.returned_after?' · 対応後の来店記録あり':''));
  const bar = document.createElement('div'); bar.className = 'actions'; card.append(bar);
  if (el('view').value === 'settings') {
    if (row.consent_on) paragraph(card,'同意設定の更新日 '+row.consent_on);
    if (row.consent !== 'granted') button(bar,'連絡同意を記録',()=>change(row,'granted'));
    if (row.consent !== 'declined') button(bar,'連絡を停止',()=>change(row,'declined'));
  } else if (row.state === 'due') {
    const draft = document.createElement('p'); card.append(draft);
    button(bar,'ご案内の文案例',()=>{ draft.textContent='先日はご来店ありがとうございました。またお近くにお越しの際は、ぜひお立ち寄りください。'; });
    button(bar,'対応済みにする',()=>change(row,'handled'));
    button(bar,'7日保留',()=>change(row,'snooze'));
  }
  el('list').append(card);
}
async function load() {
  el('list').replaceChildren(); el('prev').disabled=el('next').disabled=true;
  const rows=await rpc('q_revisit_list',{p_store_id:storeId(),p_view:el('view').value,p_search:search,p_skip:page*30});
  rows.slice(0,30).forEach(render);
  el('prev').disabled=page===0; el('next').disabled=rows.length<=30;
  status(rows.length ? (page+1)+'ページ目 · '+Math.min(rows.length,30)+'件' : '該当する顧客はありません。');
}
el('lookup').onsubmit=event=>{event.preventDefault();run(()=>{page=0;search=el('search').value.trim();return load();});};
el('view').onchange=()=>run(()=>{page=0;return load();});
el('prev').onclick=()=>run(()=>{page--;return load();});
el('next').onclick=()=>run(()=>{page++;return load();});
startStaffApp(clear,load);
