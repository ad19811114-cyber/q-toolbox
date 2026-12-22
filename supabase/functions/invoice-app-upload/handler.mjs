const MAX = 10 * 1024 * 1024;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SHA = /^[0-9a-f]{64}$/;
const MIME = new Set(['image/jpeg','image/png','image/webp']);
const bytesHash = async bytes => Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)), b=>b.toString(16).padStart(2,'0')).join('');
export const validImage = (b,m) => m==='image/jpeg'?b.length>=4&&b[0]===255&&b[1]===216&&b[2]===255:
 m==='image/png'?b.length>=8&&[137,80,78,71,13,10,26,10].every((v,i)=>b[i]===v):
 m==='image/webp'?b.length>=12&&String.fromCharCode(...b.slice(0,4))==='RIFF'&&String.fromCharCode(...b.slice(8,12))==='WEBP':false;
async function boundedBody(req){
 const n=Number(req.headers.get('content-length')||0);
 if(n>MAX || !req.body) throw Error('size');
 const reader=req.body.getReader();let total=0;const chunks=[];
 try{for(;;){const {done,value}=await reader.read();if(done)break;total+=value.byteLength;if(total>MAX){await reader.cancel();throw Error('size')}chunks.push(value)}}finally{reader.releaseLock()}
 if(!total)throw Error('size');const b=new Uint8Array(total);let i=0;for(const c of chunks){b.set(c,i);i+=c.length}return b;
}
export function makeHandler({base,anon,service,allowedOrigin,allowedStore,fetcher=fetch}){
 return async req=>{
 const origin=req.headers.get('origin');
 const cors={'Access-Control-Allow-Origin':allowedOrigin,'Access-Control-Allow-Headers':'authorization, apikey, content-type, x-image-sha256','Access-Control-Allow-Methods':'GET, POST, OPTIONS','Vary':'Origin','Cache-Control':'no-store'};
 const res=(status,data)=>new Response(JSON.stringify(data),{status,headers:{...cors,'Content-Type':'application/json'}});
 if(origin&&origin!==allowedOrigin)return res(403,{error:'origin'});
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers:cors});
 if(!['GET','POST'].includes(req.method))return res(405,{error:'method'});
 if(!base||!anon||!service||!UUID.test(allowedStore||''))return res(503,{error:'configuration'});
 const auth=req.headers.get('authorization')||'';
 const store=new URL(req.url).searchParams.get('store');const hash=req.headers.get('x-image-sha256')||'';
 const mime=(req.headers.get('content-type')||'').split(';')[0].trim().toLowerCase();
 if(!/^Bearer [^\s]+$/.test(auth))return res(401,{error:'login_required'});
 if(!UUID.test(store||''))return res(400,{error:'invalid_input'});
 if(store!==allowedStore)return res(403,{error:'pilot_store_only'});
 if(req.method==='POST'&&(!SHA.test(hash)||!MIME.has(mime)))return res(400,{error:'invalid_input'});
 const get=(url,opts={})=>fetcher(base+url,{...opts,signal:AbortSignal.timeout(20000)});
 const userHeaders={apikey:anon,Authorization:auth};const admin={apikey:service,Authorization:'Bearer '+service};
 const member=async uid=>{const p=new URLSearchParams({select:'store_id',store_id:'eq.'+store,user_id:'eq.'+uid,limit:'1'});
 const r=await get('/rest/v1/staff?'+p,{headers:userHeaders});
 if(!r.ok)throw Error('membership');const a=await r.json();return Array.isArray(a)&&a.length===1&&a[0].store_id===store};
 const find=async()=>{const p=new URLSearchParams({select:'message_id,image_sha256,storage_path',store_id:'eq.'+store,image_sha256:'eq.'+hash,limit:'1'});
 const r=await get('/rest/v1/invoice_image_inbox?'+p,{headers:admin});if(!r.ok)throw Error('lookup');const a=await r.json();return a[0]||null};
 const path=store+'/'+hash;
 const checkObject=async()=>{const r=await get('/storage/v1/object/authenticated/invoice-private/'+path,{headers:admin});
 if(!r.ok)return false;const n=Number(r.headers.get('content-length')||0);if(n>MAX)return false;let b;try{b=await boundedBody(r)}catch{return false}return await bytesHash(b)===hash};
 try{
 const u=await get('/auth/v1/user',{headers:userHeaders});if(!u.ok)return res(u.status===401||u.status===403?401:503,{error:'login_required'});
 const user=await u.json();if(!UUID.test(user.id||'')||user.is_anonymous===true)return res(403,{error:'forbidden'});
 if(!await member(user.id))return res(403,{error:'forbidden'});
 if(req.method==='GET')return res(200,{eligible:true,store_id:store});
 let bytes;try{bytes=await boundedBody(req)}catch{return res(413,{error:'invalid_size'})}
 if(!validImage(bytes,mime)||await bytesHash(bytes)!==hash)return res(422,{error:'invalid_image'});
 // Reconfirm membership immediately before privileged storage/database IO.
 if(!await member(user.id))return res(403,{error:'forbidden'});
 const previous=await find();
 if(previous && previous.storage_path!==path)return res(409,{error:'conflicting_record'});
 // Exact content-addressed path: never overwrite an existing object.
 if(!previous||!await checkObject()){
 const up=await get('/storage/v1/object/invoice-private/'+path,{method:'POST',headers:{...admin,'Content-Type':mime,'x-upsert':'false'},body:bytes});
 if(!up.ok&&!await checkObject())return res(503,{error:'storage_retry'});
 // A verified existing object or successful upload is necessary before inserting an inbox row.
 if(up.ok&&!await checkObject())return res(503,{error:'storage_retry'});
 }
 if(!previous){
 const row={store_id:store,message_id:'app-'+hash,image_sha256:hash,storage_path:path,received_at:new Date().toISOString(),status:'received'};
 const p=new URLSearchParams({on_conflict:'store_id,image_sha256'});
 const ins=await get('/rest/v1/invoice_image_inbox?'+p,{method:'POST',headers:{...admin,'Content-Type':'application/json',Prefer:'resolution=ignore-duplicates,return=representation'},body:JSON.stringify(row)});
 if(!ins.ok)return res(503,{error:'inbox_retry'});
 }
 const confirmed=await find();
 if(!confirmed||confirmed.image_sha256!==hash||confirmed.storage_path!==path)return res(503,{error:'inbox_retry'});
 return res(200,{accepted:true,sha256:hash,store_id:store,disposition:previous?'already_received':'received'});
 }catch{return res(503,{error:'retry_later'})}
 };
}
