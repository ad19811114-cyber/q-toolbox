import * as v from './vault.js';
import {API_BASE,PUBLISHABLE_KEY,UPLOAD_URL} from './config.js';
const $=id=>document.getElementById(id);
let meta=null,key=null,session=null,stores=[],busy=false,reg=null,autoTimer=null,updating=false,lastActivity=Date.now();
const show=(id,on)=>$(id).hidden=!on;
function message(text,kind=''){const el=$('status');el.textContent=text;el.className=kind}
async function api(path,options={}){return fetch(API_BASE+path,{...options,headers:{apikey:PUBLISHABLE_KEY,...options.headers},signal:AbortSignal.timeout(20000),cache:'no-store'})}
async function signIn(email,password){
 if(!navigator.onLine)throw Error('ログインにはインターネット接続が必要です');
 const r=await api('/auth/v1/token?grant_type=password',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({email,password})});
 if(!r.ok)throw Error('ログインできません。メールアドレス・パスワードを確認してください');
 const x=await r.json();if(!x.access_token||!x.user?.id||x.user.is_anonymous)throw Error('認証に失敗しました');
 const auth={token:x.access_token,userId:x.user.id};
 const rs=await api('/rest/v1/stores?select=id,name&order=name',{headers:{Authorization:'Bearer '+auth.token}});
 if(!rs.ok)throw Error('店舗のアクセス権を確認できません');
 const rows=await rs.json();if(!Array.isArray(rows)||!rows.length)throw Error('利用許可された店舗がありません');
 const eligible=[];for(const row of rows){const e=await fetch(UPLOAD_URL+'?store='+encodeURIComponent(row.id),{headers:{apikey:PUBLISHABLE_KEY,Authorization:'Bearer '+auth.token},signal:AbortSignal.timeout(15000),cache:'no-store'});if(e.ok){const state=await e.json();if(state.eligible===true&&state.store_id===row.id)eligible.push(row)}}if(!eligible.length)throw Error('このアカウントは現在の伝票試験店舗に許可されていません');return {auth,rows:eligible};
}
function network(){const online=navigator.onLine;$('network').textContent=online?'オンライン':'オフライン';$('network').classList.toggle('off',!online);if(key)render().catch(()=>{});}
function identityMatches(){return session&&meta&&!meta.demo&&session.userId===meta.userId&&stores.some(s=>s.id===meta.storeId)}
function renderView(){show('setup',!meta);show('unlock',!!meta&&!key);show('workspace',!!key);if(meta)$('vault-name').textContent=meta.storeName+(meta.demo?'（試験モード）':'');if(key){$('store-name').textContent=meta.storeName+(meta.demo?'・試験モード':'');show('reset-demo',meta.demo);lastActivity=Date.now();}network()}
function btn(label,fn,klass='secondary'){const b=document.createElement('button');b.type='button';b.className=klass;b.textContent=label;b.onclick=fn;return b}
function download(blob,name){const url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download=name;a.click();setTimeout(()=>URL.revokeObjectURL(url),60000)}
const fmt=new Intl.DateTimeFormat('ja-JP',{dateStyle:'short',timeStyle:'short',timeZone:'Asia/Tokyo'});
async function render(){if(!key)return;const unlockKey=key,rows=await v.list();if(key!==unlockKey)return;rows.sort((a,b)=>b.capturedAt.localeCompare(a.capturedAt));const pending=rows.filter(r=>r.status!=='accepted').length;$('pending').textContent=pending;$('accepted').textContent=rows.length-pending;$('usage').textContent=(rows.reduce((s,r)=>s+r.size,0)/1048576).toFixed(1)+' / 60 MB';$('sync').disabled=busy||!navigator.onLine||!identityMatches()||!pending;for(const id of ['camera','files','backup','lock','reset-demo'])$(id).disabled=busy;show('reauth',!meta.demo&&navigator.onLine&&!identityMatches());$('sync-note').textContent=meta.demo?'試験用。撮影・保存・再起動・バックアップを確認できます。クラウド送信は行いません。':!navigator.onLine?'通信復旧後、ログイン中なら同期します。未送信写真は端末内に保存されています。':!identityMatches()?'写真は端末内に保存済み。同期するにはログインしてください。':'端末内に保存してからクラウドに送信します。';
 const list=$('photos');list.replaceChildren();if(!rows.length){const p=document.createElement('p');p.className='note';p.textContent='まだ伝票がありません。';list.append(p)}
 for(const row of rows){const el=document.createElement('div');el.className='entry';const info=document.createElement('div'),tag=document.createElement('span'),detail=document.createElement('small');tag.className='tag'+(row.status==='accepted'?' ok':'');tag.textContent=row.status==='accepted'?'受信確認済み':'送信待ち';detail.textContent=fmt.format(new Date(row.capturedAt))+' · '+Math.ceil(row.size/1024)+' KB';info.append(tag,detail);const controls=document.createElement('div');controls.className='flex';controls.append(btn('原本保存',async()=>{if(!confirm('暗号化されていない画像がダウンロード先に残ります。保存しますか？'))return;try{const blob=await v.decryptPhoto(row,meta,key);download(blob,'invoice-'+row.hash.slice(0,12)+'.'+(row.mime==='image/jpeg'?'jpg':row.mime.split('/')[1]))}catch{message('原本を開けませんでした','error')}}),btn('削除',async()=>{if(busy)return;if(!confirm(row.status==='accepted'?'端末から削除します。クラウド側の原本は削除されません。':'未送信写真を端末から削除します。バックアップがなければ復元できません。本当に削除しますか？'))return;try{await v.remove(row.hash);await render()}catch{message('削除に失敗','error')}}));el.append(info,controls);list.append(el)}
}
async function sync(){if(busy||!key||!navigator.onLine||!identityMatches())return;busy=true;let count=0;try{await render();
 for(const row of (await v.list()).filter(r=>r.status!=='accepted')){
 if(!navigator.onLine||!identityMatches())break;
 const blob=await v.decryptPhoto(row,meta,key);
 const r=await fetch(UPLOAD_URL+'?store='+encodeURIComponent(meta.storeId),{method:'POST',headers:{apikey:PUBLISHABLE_KEY,Authorization:'Bearer '+session.token,'Content-Type':row.mime,'X-Image-Sha256':row.hash},body:blob,signal:AbortSignal.timeout(45000),cache:'no-store'});
 if(r.status===401||r.status===403){session=null;stores=[];throw Error('認証が切れたか、店舗への許可がありません。写真は端末内に残っています。')}
 if(!r.ok)throw Error('送信に失敗しました。写真は端末内に残っています。');
 const result=await r.json();if(result.accepted!==true||result.sha256!==row.hash||result.store_id!==meta.storeId||!['received','already_received'].includes(result.disposition))throw Error('受信確認が取れません。再同期できます。');
 await v.markAccepted(row.hash);count++;
 }if(count)message(count+'枚のクラウド受信を確認しました（読み取り完了ではありません）','ok');
 }catch(e){message(e.message||'同期に失敗。写真は端末内に残っています','error')}finally{busy=false;await render()}
}
function scheduleSync(){clearTimeout(autoTimer);autoTimer=setTimeout(()=>sync().catch(()=>{}),100)}
async function capture(input){if(!key||busy){input.value='';message('処理中のため保存されていません。完了後に写真を選び直してください','error');return}busy=true;try{await render();let saved=0,duplicates=0,failed=0;const errs=new Set();for(const f of Array.from(input.files||[])){try{const s=await v.addPhoto(f,meta,key);s==='saved'?saved++:duplicates++}catch(e){failed++;errs.add(e.message)}}message('端末保存 '+saved+'枚／同じ画像 '+duplicates+'枚／失敗 '+failed+'枚'+(failed?'：'+[...errs].join('・'):''),failed?'error':'ok')}finally{input.value='';busy=false;await render();if(identityMatches()&&navigator.onLine)scheduleSync()}}
const handle=fn=>async e=>{e.preventDefault();try{await fn(e)}catch(err){message(err.message||'操作に失敗しました','error')}};
$('login-form').onsubmit=handle(async()=>{const email=$('email').value,pass=$('password').value;$('password').value='';const result=await signIn(email,pass);session=result.auth;stores=result.rows;const sel=$('stores');sel.replaceChildren();for(const store of stores){const option=document.createElement('option');option.value=store.id;option.textContent=store.name;sel.append(option)}show('create-form',true);message('ログインできました。店舗と端末パスフレーズを設定してください','ok')});
$('create-form').onsubmit=handle(async()=>{const store=stores.find(s=>s.id===$('stores').value);if(!store||!session)throw Error('ログインが必要です');const pass=$('new-pass').value;$('new-pass').value='';const out=await v.createVault(pass,{storeId:store.id,userId:session.userId,storeName:store.name,demo:false});meta=out.meta;key=out.key;renderView();await persist();});
$('demo-form').onsubmit=handle(async()=>{const pass=$('demo-pass').value;$('demo-pass').value='';const r=await v.createVault(pass,{storeId:'demo',userId:'demo',storeName:'架空の試験店舗',demo:true});meta=r.meta;key=r.key;session=null;stores=[];renderView();await persist();message('試験用保管庫を作成しました','ok')});
$('restore-form').onsubmit=handle(async()=>{const pass=$('restore-pass').value;$('restore-pass').value='';const r=await v.restore($('backup-file').files[0],pass);meta=r.meta;key=r.key;renderView();await persist();message('バックアップを復元しました。再同期で二重受信を防ぎます','ok')});
$('unlock-form').onsubmit=handle(async()=>{const p=$('unlock-pass').value;$('unlock-pass').value='';try{key=await v.unlock(p,meta)}catch{throw Error('パスフレーズが違うか、保管庫が破損しています')}renderView();message('保管庫を開きました','ok')});
$('reauth-form').onsubmit=handle(async()=>{const p=$('re-password').value;$('re-password').value='';const r=await signIn($('re-email').value,p);if(r.auth.userId!==meta.userId||!r.rows.some(s=>s.id===meta.storeId))throw Error('この端末の店舗・アカウントと一致しません');session=r.auth;stores=r.rows;await render();scheduleSync()});
$('camera').onchange=()=>capture($('camera'));$('files').onchange=()=>capture($('files'));$('sync').onclick=sync;
function lockVault(){if(busy)return false;key=null;session=null;stores=[];$('photos').replaceChildren();renderView();message('端末の保管庫をロックしました');return true}
$('lock').onclick=()=>{if(!lockVault())message('処理中です。完了後にロックしてください')};
for(const ev of ['pointerdown','keydown','change'])window.addEventListener(ev,()=>lastActivity=Date.now(),{passive:true});setInterval(()=>{if(key&&!busy&&Date.now()-lastActivity>600000)lockVault()},30000);
$('reset-demo').onclick=handle(async()=>{if(busy||!meta?.demo)return;if(!confirm('試験用保管庫と試験写真だけを削除します。本番データは対象外です。終了しますか？'))return;await v.resetDemo();meta=null;key=null;session=null;stores=[];show('create-form',false);renderView();message('試験用保管庫を削除しました','ok')});
$('backup').onclick=handle(async()=>{if(busy)return;const text=await v.backup();download(new Blob([text],{type:'application/json'}),'Q-invoice-encrypted-backup-'+new Date().toISOString().slice(0,10)+'.json');message('暗号化バックアップを作成しました。パスフレーズは別に保管してください','ok')});
async function persist(){let granted=false;try{granted=await navigator.storage.persist()}catch{}if(!granted)message('永続保存が端末から許可されていません。暗号化バックアップを定期的に作成してください')}
window.addEventListener('online',()=>{network();if(identityMatches())scheduleSync()});window.addEventListener('offline',network);
if('serviceWorker'in navigator){navigator.serviceWorker.register('./sw.js').then(r=>{reg=r;const waiting=()=>show('update',!!r.waiting);waiting();r.addEventListener('updatefound',()=>r.installing?.addEventListener('statechange',waiting));navigator.serviceWorker.addEventListener('controllerchange',()=>{if(updating&&!busy)location.reload()});$('update-button').onclick=()=>{if(busy){message('処理が完了してから更新してください');return}updating=true;reg?.waiting?.postMessage('activate-update')}}).catch(()=>message('オフライン起動用ファイルを準備できませんでした','error'))}
try{meta=await v.getMeta();renderView()}catch{message('端末内保管庫を利用できません。このブラウザでは試験できません','error')}
