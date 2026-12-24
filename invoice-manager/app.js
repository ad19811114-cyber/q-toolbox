import {API_BASE,PUBLISHABLE_KEY} from '../invoice-offline/config.js';
import {validate,csv,demo,statementStatus,priceCsv,statementCsv} from './report-data.js';
import {direction,filterPrices} from './price-data.js';
const $=id=>document.getElementById(id), fmt=v=>v===null?'不明':String(v).split('.').map((x,i)=>i===0?x.replace(/\B(?=(\d{3})+(?!\d))/g,','):x).join('.'), status=(id,t)=>{$(id).textContent=t}, el=(tag,txt)=>{const e=document.createElement(tag);e.textContent=txt;return e};
let token=null, expires=0, list=[], current=null, generation=0, timer=null, demoMode=false;
const authHeaders=()=>({apikey:PUBLISHABLE_KEY,Authorization:'Bearer '+token});
async function request(path,opts={}){const res=await fetch(API_BASE+path,{cache:'no-store',signal:AbortSignal.timeout(18000),...opts});if(!res.ok)throw Error(res.status===401?'ログイン期限切れ':res.status===403?'閲覧権限がありません':'取得できません。接続または設定を確認してください');return await res.json()}
function clearPrices(){
 $('price-metrics').replaceChildren();$('prices').replaceChildren();status('price-note','');status('price-results','');
 $('price-filter').value='all';$('price-search').value='';$('price-filter').disabled=true;$('price-search').disabled=true;
 $('price-download').disabled=true;$('statement-download').disabled=true
}
function enableExports(){ $('download').disabled=!current;$('price-download').disabled=!current?.payload.price_changes;$('statement-download').disabled=!current?.payload.statement_close }
function clear(){clearPrices();generation++;token=null;expires=0;list=[];current=null;demoMode=false;clearTimeout(timer);$('metrics').replaceChildren();$('queue').replaceChildren();$('daily').replaceChildren();$('statements').replaceChildren();status('statement-note','');$('period').replaceChildren();status('authmsg','');status('fresh','');status('warning','');status('mode','未ログイン');$('report').hidden=true;$('login').hidden=false;$('password').value='';$('signin').disabled=false}
function session(){if(!token||Date.now()>=expires){clear();throw Error('再ログインしてください')}}
function lockLater(){clearTimeout(timer);if(token)timer=setTimeout(()=>{clear();status('authmsg','安全のためログアウトしました')},Math.max(0,Math.min(300000,expires-Date.now())))}
for(const ev of ['pointerdown','keydown'])document.addEventListener(ev,()=>{if(token)lockLater()},{passive:true});
function metric(title,value,detail=''){const node=el('div','');node.className='metric';node.append(el('span',title),el('strong',value),el('small',detail));return node}
function val(r,k){return r[k+'_known']===null?'不明':fmt(r[k+'_known'])+'円'+(r[k+'_complete']?'':'（一部）')}
function renderPriceRows(){
 const s=current?.payload.price_changes,tbody=$('prices');tbody.replaceChildren();
 if(!s){status('price-results','');return}
 const items=filterPrices(s,$('price-filter').value,$('price-search').value);
 status('price-results',items.length+'件表示'+(BigInt(s.total)>BigInt(s.items.length)?'（最大200件から絞り込み）':''));
 for(const x of items){
 const tr=el('tr',''),up=direction(x.price_delta)==='up', sign=up?'+':'', css=up?'price-up':'price-down';
 for(const [i,v] of [x.vendor+' · '+x.product_name+(x.product_code?' ['+x.product_code+']':'（品番なし）'),x.unit+' / '+(x.price_basis==='net'?'税抜':'税込')+' / 税率 '+(x.tax_rate==='unknown'?'不明':x.tax_rate),x.prior_date+' → '+x.delivery_date,fmt(x.previous_price)+'円',fmt(x.current_price)+'円',sign+fmt(x.price_delta)+'円',sign+fmt(x.change_pct)+'%'].entries()){const td=el('td',v);if(i>=5)td.className=css;tr.append(td)}tbody.append(tr)
 }
 if(!items.length){const td=el('td','条件に一致する候補はありません');td.colSpan=7;const tr=el('tr','');tr.append(td);tbody.append(tr)}
}
function renderPrices(p){
 const s=p.price_changes;
 $('price-metrics').replaceChildren();$('prices').replaceChildren();$('price-filter').disabled=!s;$('price-search').disabled=!s;
 if(!s){status('price-note','単価変動未更新。管理者による集計更新が必要です。');status('price-results','');return}
 $('price-metrics').replaceChildren(metric('変動候補',fmt(s.total)+'件'),metric('値上がり候補',fmt(s.increases)+'件','価格確認の対象'),metric('値下がり候補',fmt(s.decreases)+'件'));
 status('price-note',s.total==='0'?'同一条件で比較できた変動候補はありません。未読取や比較不能な商品は対象外です。':'確認済みデータから検出。'+(BigInt(s.total)>BigInt(s.items.length)?'上昇候補を優先して最大200件表示（率の絶対値順）。':'候補の確定には仕入条件の確認が必要です。'));
 renderPriceRows()
}
$('price-filter').onchange=renderPriceRows;$('price-search').oninput=renderPriceRows;
function renderStatements(p){
 const section=p.statement_close,tbody=$('statements');tbody.replaceChildren();
 if(section===undefined){status('statement-note','請求書照合未更新。管理者による集計更新が必要です。');return}
 if(!section.items.length){status('statement-note','この締め月の登録済み請求書はありません。未着・未登録の可能性があります。');return}
 status('statement-note','登録済み '+fmt(section.total)+'件'+(BigInt(section.total)>BigInt(section.items.length)?'（先頭'+section.items.length+'件のみ表示）':''));
 for(const x of section.items){
  const tr=el('tr','');
  const detail=[statementStatus[x.review_status],x.unknown_amount_documents!=='0'?'基準不明 '+fmt(x.unknown_amount_documents)+'件':'',x.pending_exceptions!=='0'?'例外 '+fmt(x.pending_exceptions)+'件':'',x.duplicate_or_missing_number_groups!=='0'?'番号確認 '+fmt(x.duplicate_or_missing_number_groups)+'件':'',x.unresolved_images!=='0'?'未確認画像 '+fmt(x.unresolved_images)+'枚':'','支払未承認'].filter(Boolean).join(' / ');
  for(const value of [x.vendor+' · '+x.document_number,x.period_start+' ～ '+x.period_end+'（発行 '+x.issue_day+'）',x.basis==='net'?'税抜':'税込',fmt(x.statement_amount)+'円',x.purchase_documents==='0'?'記録なし':fmt(x.known_adjusted)+'円'+(x.unknown_amount_documents!=='0'?'（一部）':''),x.difference===null?'未確定':fmt(x.difference)+'円',detail])tr.append(el('td',value));
  tbody.append(tr);
 }
}
function render(r){validate(r);current=r;const p=r.payload,s=p.summary;status('fresh','集計作成日時：'+new Date(r.refreshed_at).toLocaleString('ja-JP',{timeZone:'Asia/Tokyo'})+' JST'+(demoMode?'（架空）':''));const stale=!demoMode&&Date.now()-Date.parse(r.refreshed_at)>26*3600000;const outstanding=p.queue.received!=='0'||p.queue.review_unresolved!=='0';status('warning',[demoMode?'架空データです。実際の店舗金額ではありません。':'',stale?'集計が古い可能性があります。管理者による更新が必要です。':'',s===null?'対象月の確認済み記録がありません。':s.net_complete&&s.tax_complete&&s.gross_complete?'':'不明な金額が残っています。',outstanding?'全期間に未処理・要確認があります。確定した月締めとは限りません。':''].filter(Boolean).join(' '));$('metrics').replaceChildren(metric('納品書',s?fmt(s.purchase_documents)+'件':'記録なし'),metric('確定返品',s?fmt(s.return_documents)+'件':'記録なし'),...['net','tax','gross'].map((k,i)=>metric(['税抜確認額','税額確認額','税込確認額'][i],s?val(s,k):'不明',s&&!s[k+'_complete']?'完全な合計ではありません':'')));$('queue').replaceChildren(...Object.entries({received:'未処理',review_unresolved:'要確認',duplicate_marked:'重複候補',shortages:'欠品',other_exceptions:'その他例外'}).map(([k,v])=>metric(v,fmt(p.queue[k])+'件')));$('daily').replaceChildren(...p.days.map(x=>{const tr=el('tr','');for(const value of [x.day,fmt(x.purchase_documents),fmt(x.return_documents),val(x,'net'),val(x,'tax'),val(x,'gross')])tr.append(el('td',value));return tr}));if(!p.days.length){const td=el('td','日別の確認済み記録がありません');td.colSpan=6;$('daily').append(el('tr',''));$('daily').lastChild.append(td)}renderStatements(p);renderPrices(p);enableExports()}
function show(){ $('login').hidden=true;$('report').hidden=false;status('mode',demoMode?'架空データ・試験中':'店長・経理専用'); }
async function loadList(g){session();const rows=await request('/rest/v1/invoice_manager_report_v1?select=store_id,month,refreshed_at,stores(name)&order=month.desc&limit=1000',{headers:authHeaders()});if(g!==generation)return;const permitted=rows.filter(x=>typeof x.store_id==='string'&&/^\d{4}-\d{2}-01$/.test(x.month));if(!permitted.length)throw Error('閲覧できる集計がありません。店長・経理の管理者登録が必要です。');list=permitted;$('period').replaceChildren(...list.map((r,i)=>{const o=el('option',(r.stores?.name||'許可店舗')+' · '+r.month.slice(0,7));o.value=String(i);return o}));show();await loadRecord(g)}
async function loadRecord(g){session();const choice=list[Number($('period').value)];if(!choice)throw Error('対象月なし');current=null;clearPrices();$('download').disabled=true;$('metrics').replaceChildren();$('daily').replaceChildren();$('statements').replaceChildren();status('statement-note','');$('queue').replaceChildren();status('fresh','取得中');const params=new URLSearchParams({select:'month,refreshed_at,payload',store_id:'eq.'+choice.store_id,month:'eq.'+choice.month});const rows=await request('/rest/v1/invoice_manager_report_v1?'+params,{headers:authHeaders()});if(g!==generation)return null;if(rows.length!==1)throw Error('閲覧権限がありません');render(rows[0]);return rows[0]}
function failure(e,g){if(g!==generation)return;clear();status('authmsg',e.message||'エラー')}
$('login-form').addEventListener('submit',async e=>{e.preventDefault();clearTimeout(timer);const g=++generation;$('signin').disabled=true;status('authmsg','確認中…');try{const email=$('email').value,pw=$('password').value;$('password').value='';const a=await request('/auth/v1/token?grant_type=password',{method:'POST',headers:{apikey:PUBLISHABLE_KEY,'Content-Type':'application/json'},body:JSON.stringify({email,password:pw})});if(g!==generation)return;if(!a.access_token||a.user?.is_anonymous===true)throw Error('ログインできません');token=a.access_token;expires=Date.now()+Math.min(Number(a.expires_in||3600),3600)*1000;lockLater();demoMode=false;await loadList(g)}catch(e){failure(e,g)}finally{$('signin').disabled=false}});
$('demo').onclick=()=>{clear();demoMode=true;const o=el('option','架空店舗 · 2099-01');o.value='0';$('period').append(o);show();render(demo())};
$('period').onchange=async()=>{if(demoMode)return;const g=++generation;try{await loadRecord(g)}catch(e){failure(e,g)}};
$('refresh').onclick=async()=>{if(demoMode){render(demo());return}const g=++generation;try{await loadList(g)}catch(e){failure(e,g)}};
$('logout').onclick=clear;window.addEventListener('pagehide',clear);
async function downloadReport(make,label){
 const g=++generation;for(const id of ['download','price-download','statement-download'])$(id).disabled=true;
 try{const r=demoMode?current:await loadRecord(g);if(g!==generation||!r)return;const blob=new Blob([make(r)],{type:'text/csv;charset=utf-8'}),url=URL.createObjectURL(blob),a=el('a','');a.href=url;a.download=(demoMode?'DEMO-':'')+label+'-'+r.month.slice(0,7)+'.csv';document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000)}catch(e){failure(e,g)}finally{if(g===generation)enableExports()}
}
$('download').onclick=()=>downloadReport(csv,'Q仕入集計');
$('price-download').onclick=()=>downloadReport(priceCsv,'Q価格変動');
$('statement-download').onclick=()=>downloadReport(statementCsv,'Q請求書照合');

clear();

