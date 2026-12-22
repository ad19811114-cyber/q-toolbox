import { createRequire } from 'node:module';
const {chromium}=createRequire(import.meta.url)('playwright');
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile, stat, mkdtemp, rm } from 'node:fs/promises';
import { resolve, extname, join } from 'node:path';
import { tmpdir } from 'node:os';
const root=resolve('invoice-offline'), mime={'.html':'text/html','.js':'text/javascript','.css':'text/css','.svg':'image/svg+xml','.webmanifest':'application/manifest+json'};
const server=createServer(async(req,res)=>{try{const p=new URL(req.url,'http://localhost').pathname;let path=resolve(root,'.'+p);if(!path.startsWith(root))throw Error();if((await stat(path)).isDirectory())path=join(path,'index.html');res.setHeader('Content-Type',mime[extname(path)]||'application/octet-stream');res.end(await readFile(path))}catch{res.statusCode=404;res.end()}});
await new Promise(r=>server.listen(0,'127.0.0.1',r));
const url='http://127.0.0.1:'+server.address().port+'/', pass='a-safe-test-passphrase', image=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X8WQAAAAASUVORK5CYII=','base64');
const file={name:'fictional.png',mimeType:'image/png',buffer:image};
const temp=await mkdtemp(join(tmpdir(),'q-invoice-'));
const browser=await chromium.launch({executablePath:process.env.CHROMIUM_EXECUTABLE||undefined,args:['--no-sandbox']});
try{
 const ctx=await browser.newContext({viewport:{width:390,height:844},acceptDownloads:true});const page=await ctx.newPage();page.on('pageerror',e=>console.error('PAGE ERROR',e.message));
 await page.goto(url);await page.waitForFunction(()=>!!navigator.serviceWorker.controller);await page.locator('details summary').click();await page.locator('#demo-pass').fill(pass);await page.locator('#demo-form button').click();await page.locator('#workspace').waitFor({state:'visible'});
 await ctx.setOffline(true);await page.waitForFunction(()=>document.querySelector('#network').textContent==='オフライン');
 await page.locator('#files').setInputFiles(file);await page.waitForFunction(()=>document.querySelector('#pending').textContent==='1');await page.locator('#files').setInputFiles(file);await page.getByText(/同じ画像 1枚/).waitFor();assert.equal(await page.locator('#pending').textContent(),'1');
 // Verify unencrypted PNG bytes are not stored in IndexedDB and duplicate is not inserted.
 assert.equal(await page.evaluate(async()=>{const {list}=await import('./vault.js');const rows=await list();const b=new Uint8Array(rows[0].cipher);return rows.length===1&&b[0]!==137&&rows[0].cipher.byteLength===rows[0].size+16}),true);
 await page.reload();await page.locator('#unlock').waitFor({state:'visible'});await page.locator('#unlock-pass').fill('wrong-password');await page.locator('#unlock-form button').click();await page.getByText(/パスフレーズが違う/).waitFor();await page.locator('#unlock-pass').fill(pass);await page.locator('#unlock-form button').click();await page.waitForFunction(()=>document.querySelector('#pending').textContent==='1'&&!document.querySelector('#workspace').hidden);
 await page.screenshot({path:join(temp,'offline.png')});
 const dl=page.waitForEvent('download');await page.locator('#backup').click();const d=await dl;const backupPath=join(temp,'backup.json');await d.saveAs(backupPath);
 const backup=JSON.parse(await readFile(backupPath,'utf8'));assert.equal(backup.photos.length,1);assert.notEqual(backup.photos[0].cipher,image.toString('base64'));
 await ctx.setOffline(false);await ctx.close();
 const restored=await browser.newContext();const p=await restored.newPage();await p.goto(url);await p.locator('details summary').click();await p.locator('#backup-file').setInputFiles(backupPath);await p.locator('#restore-pass').fill(pass);await p.locator('#restore-form button').click();await p.waitForFunction(()=>document.querySelector('#pending').textContent==='1'&&!document.querySelector('#workspace').hidden);
 assert.equal(await p.evaluate(async(pass)=>{const v=await import('./vault.js');const m=await v.getMeta();const key=await v.unlock(pass,m);const row=(await v.list())[0];const blob=await v.decryptPhoto(row,m,key);return await v.bytesHash(await blob.arrayBuffer())===row.hash},pass),true);
 await p.locator('#lock').click();await p.locator('#unlock').waitFor({state:'visible'});await restored.close();
 console.log('PASS: offline capture, exact duplicate, encrypted storage, offline restart, wrong passphrase, backup/restore and lock');
 // Online path uses stubbed Auth and upload responses. NO real accounts or cloud data.
 const cloud=await browser.newContext();const cp=await cloud.newPage();
 const store='11111111-1111-4111-8111-111111111111',user='22222222-2222-4222-8222-222222222222';let postCount=0,mode='success';
 await cloud.route('https://zqpqneoqwijjwyfujinn.supabase.co/**',async route=>{const req=route.request(),u=new URL(req.url());const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS'};if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});if(u.pathname.includes('/auth/v1/token'))return route.fulfill({status:200,headers,json:{access_token:'test-access-token',user:{id:user}}});if(u.pathname.includes('/rest/v1/stores'))return route.fulfill({status:200,headers,json:[{id:store,name:'架空クラウド店舗'}]});if(u.pathname.includes('/functions/v1/invoice-app-upload')){if(req.method()==='GET')return route.fulfill({status:200,headers,json:{eligible:true,store_id:store}});postCount++;return route.fulfill({status:mode==='fail'?503:200,headers,json:mode==='fail'?{error:'retry'}:{accepted:true,sha256:req.headers()['x-image-sha256'],store_id:store,disposition:'received'}})}return route.abort()});
 await cp.goto(url);await cp.waitForFunction(()=>!!navigator.serviceWorker.controller);await cp.locator('#email').fill('example@example.invalid');await cp.locator('#password').fill('not-a-real-password');await cp.locator('#login-form button').click();await cp.locator('#create-form').waitFor({state:'visible'});await cp.locator('#new-pass').fill(pass);await cp.locator('#create-form button').click();await cp.locator('#workspace').waitFor({state:'visible'});
 await cloud.setOffline(true);await cp.locator('#files').setInputFiles(file);await cp.waitForFunction(()=>document.querySelector('#pending').textContent==='1');assert.equal(postCount,0);
 mode='fail';await cloud.setOffline(false);await cp.getByText(/送信に失敗しました/).waitFor();assert.equal(await cp.locator('#pending').textContent(),'1');assert.equal(postCount,1);
 mode='success';await cp.locator('#sync').click();await cp.waitForFunction(()=>document.querySelector('#accepted').textContent==='1');assert.equal(await cp.locator('#pending').textContent(),'0');assert.equal(postCount,2);
 await cloud.close();console.log('PASS: mocked login, offline queue, reconnect upload failure retained, retry accepted with matching server receipt');
}finally{await browser.close();server.close();await rm(temp,{recursive:true,force:true})}
