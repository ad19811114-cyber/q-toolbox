const VERSION='q-invoice-offline-shell-v2';
const SHELL=['./','./index.html','./app.js','./vault.js','./config.js','./style.css','./manifest.webmanifest','./icon.svg'];
self.addEventListener('install',e=>e.waitUntil(caches.open(VERSION).then(c=>c.addAll(SHELL))));
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(k=>k.startsWith('q-invoice-offline-shell-')&&k!==VERSION).map(k=>caches.delete(k)))).then(()=>self.clients.claim())));
self.addEventListener('fetch',e=>{
 const u=new URL(e.request.url);
 if(e.request.method!=='GET'||u.origin!==self.location.origin||!u.pathname.startsWith(new URL(self.registration.scope).pathname))return;
 // Only exact app shell URLs. Never cache auth, customer documents, or cross-origin calls.
 const allowed=SHELL.map(x=>new URL(x,self.registration.scope).href);
 if(!allowed.includes(u.href))return;
 e.respondWith(caches.open(VERSION).then(async c=>await c.match(e.request)||fetch(e.request)));
});
self.addEventListener('message',e=>{if(e.data==='activate-update')self.skipWaiting()});
