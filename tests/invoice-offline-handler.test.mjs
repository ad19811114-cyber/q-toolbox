import test from 'node:test';
import assert from 'node:assert/strict';
import {makeHandler} from '../supabase/functions/invoice-app-upload/handler.mjs';
const store='11111111-1111-4111-8111-111111111111', user='22222222-2222-4222-8222-222222222222',other='33333333-3333-4333-8333-333333333333',origin='https://test.example';
const image=Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X8WQAAAAASUVORK5CYII=','base64'));
const hash=Buffer.from(await crypto.subtle.digest('SHA-256',image)).toString('hex');
function harness({allow=true,auth=true,storageFail=false,insertFail=false}={}){
 const objects=new Map(),rows=new Map();let writes=0;
 const fetcher=async(url,opts)=>{
 const u=new URL(url),p=u.pathname;
 if(p==='/auth/v1/user')return Response.json({id:user,is_anonymous:false},{status:auth?200:401});
 if(p==='/rest/v1/staff')return Response.json(allow&&u.searchParams.get('store_id')==='eq.'+store?[{store_id:store}]:[]);
 if(p==='/rest/v1/invoice_image_inbox'){
 assert.equal(opts.headers.Authorization,'Bearer ADMIN');
 if(opts.method==='POST'){writes++;if(insertFail)return new Response('',{status:503});const row=JSON.parse(opts.body);const k=row.store_id+'/'+row.image_sha256;if(!rows.has(k))rows.set(k,row);return Response.json([])}
 const k=u.searchParams.get('store_id').slice(3)+'/'+u.searchParams.get('image_sha256').slice(3);return Response.json(rows.has(k)?[rows.get(k)]:[]);
 }
 if(p.startsWith('/storage/')){assert.equal(opts.headers.Authorization,'Bearer ADMIN');let path=p.split('invoice-private/')[1];if(opts.method==='POST'){assert.equal(opts.headers['x-upsert'],'false');if(storageFail||objects.has(path))return new Response('',{status:409});objects.set(path,new Uint8Array(opts.body));return Response.json({})}
 return objects.has(path)?new Response(objects.get(path)):new Response('',{status:404});}
 throw Error('unexpected '+url)
 };
 return {handler:makeHandler({base:'https://fake.test',anon:'ANON',service:'ADMIN',allowedOrigin:origin,allowedStore:store,fetcher}),objects,rows,writes:()=>writes,allowInsert:()=>{insertFail=false}};
}
const request=(o={})=>new Request('https://fake.test/upload?store='+(o.store||store),{method:'POST',headers:{Origin:o.origin||origin,Authorization:o.auth??'Bearer USER','Content-Type':o.mime||'image/png','X-Image-Sha256':o.hash||hash},body:o.body||image});
test('unauthenticated and cross-store writes blocked',async()=>{let h=harness();assert.equal((await h.handler(request({auth:''}))).status,401);assert.equal((await h.handler(request({store:other}))).status,403);assert.equal(h.objects.size,0);assert.equal(h.rows.size,0)});
test('wrong origin blocked',async()=>{const h=harness();assert.equal((await h.handler(request({origin:'https://bad.test'}))).status,403);assert.equal(h.objects.size,0)});
test('invalid token blocked',async()=>{const h=harness({auth:false});assert.equal((await h.handler(request())).status,401);assert.equal(h.rows.size,0)});
test('hash mismatch and non-image rejected',async()=>{const h=harness();assert.equal((await h.handler(request({hash:'a'.repeat(64)}))).status,422);assert.equal((await h.handler(request({body:new Uint8Array([1,2,3])}))).status,422);assert.equal(h.rows.size,0)});
test('success confirmed, retry deduplicated',async()=>{const h=harness();const r=await h.handler(request());assert.equal(r.status,200);assert.equal((await r.json()).accepted,true);assert.equal(h.rows.size,1);assert.equal(h.objects.size,1);const r2=await h.handler(request());assert.equal((await r2.json()).disposition,'already_received');assert.equal(h.writes(),1)});
test('existing LINE inbox image deduplicated',async()=>{const h=harness();h.objects.set(store+'/'+hash,image);h.rows.set(store+'/'+hash,{message_id:'line-existing',image_sha256:hash,storage_path:store+'/'+hash});assert.equal((await (await h.handler(request())).json()).disposition,'already_received');assert.equal(h.writes(),0)});
test('storage failure does not create inbox or accept',async()=>{const h=harness({storageFail:true});assert.equal((await h.handler(request())).status,503);assert.equal(h.rows.size,0)});
test('orphaned upload safely retried after failed insert',async()=>{const h=harness({insertFail:true});assert.equal((await h.handler(request())).status,503);assert.equal(h.objects.size,1);assert.equal(h.rows.size,0);h.allowInsert();assert.equal((await h.handler(request())).status,200);assert.equal(h.rows.size,1)});
test('oversize blocked',async()=>{const h=harness();assert.equal((await h.handler(request({body:new Uint8Array(10*1024*1024+1)}))).status,413);assert.equal(h.rows.size,0)});

test('authenticated eligible-store lookup is read-only',async()=>{const h=harness();const r=await h.handler(new Request('https://fake.test/upload?store='+store,{headers:{Authorization:'Bearer USER',Origin:origin}}));assert.equal(r.status,200);assert.equal((await r.json()).eligible,true);assert.equal(h.rows.size,0);assert.equal(h.objects.size,0)});
