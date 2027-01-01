'use strict';
/* Phase D (item 7): audio cache is a single LRU store capped at
   50MB. The cache key drops the rate parameter, matching the page
   fetch wrapper, so page + service worker never keep two copies of
   the same clip and slow/normal playback share one entry. */
const CACHE_NAME='english-diploma-shell-v81';
const AUDIO_CACHE='english-diploma-audio-v1';
const AUDIO_META='english-diploma-audio-meta-v1';
const AUDIO_CAP=50*1024*1024;
const META_KEY='./__audio_lru_index__';
const PIN_KEY='./__audio_pinned__';
function pinHash(k){let h=0x811c9dc5;for(let i=0;i<k.length;i++){h^=k.charCodeAt(i);h=Math.imul(h,0x01000193)>>>0;}let s=h.toString(16);while(s.length<8)s='0'+s;return s;}
async function loadPinned(){try{const c=await caches.open(AUDIO_META);const hit=await c.match(PIN_KEY);if(hit){const arr=await hit.json();const set={};(arr||[]).forEach(function(x){set[x]=1;});return set;}}catch(e){}return {};}
const APP_SHELL=['./','./index.html','./manifest.webmanifest','./icon-192.png','./icon-512.png'];
function audioKey(url){
  const u=new URL(url);
  u.searchParams.delete('rate');
  // P0-5: the short-lived TTS ticket (?tk=) is never part of the cache key,
  // so one stored clip keeps a single entry and tickets never pile up.
  u.searchParams.delete('tk');
  return u.toString();
}
async function loadIndex(){
  try{
    const c=await caches.open(AUDIO_META);
    const hit=await c.match(META_KEY);
    if(hit)return await hit.json();
  }catch(e){}
  return {};
}
async function saveIndex(idx){
  try{
    const c=await caches.open(AUDIO_META);
    await c.put(META_KEY,new Response(JSON.stringify(idx),
      {headers:{'Content-Type':'application/json'}}));
  }catch(e){}
}
async function pruneAudio(cache,idx){
  const pinned=await loadPinned();
  let total=0;
  for(const k in idx){if(pinned[pinHash(k)]){delete idx[k];continue;}total+=idx[k].s||0;}
  if(total<=AUDIO_CAP)return;
  const keys=Object.keys(idx).sort((a,b)=>(idx[a].at||0)-(idx[b].at||0));
  for(const k of keys){
    if(total<=AUDIO_CAP)break;
    total-=idx[k].s||0;
    delete idx[k];
    try{await cache.delete(k);}catch(e){}
  }
}
async function storeAudio(cache,key,res){
  let size=parseInt(res.headers.get('content-length')||'0',10)||0;
  if(!size){
    try{size=(await res.clone().blob()).size;}catch(e){}
  }
  if(size>AUDIO_CAP)return;
  await cache.put(key,res);
  const pinned=await loadPinned();
  if(pinned[pinHash(key)])return;
  const idx=await loadIndex();
  idx[key]={s:size,at:Date.now()};
  await pruneAudio(cache,idx);
  await saveIndex(idx);
}
self.addEventListener('install',function(e){e.waitUntil(caches.open(CACHE_NAME).then(function(c){return c.addAll(APP_SHELL).catch(function(){});}).then(function(){return self.skipWaiting();}));});
self.addEventListener('activate',function(e){e.waitUntil(caches.keys().then(function(ks){return Promise.all(ks.filter(function(k){return k!==CACHE_NAME&&k!==AUDIO_CACHE&&k!==AUDIO_META&&k!=='english-diploma-audio-packs-partial-v1';}).map(function(k){return caches.delete(k);}));}).then(function(){return self.clients.claim();}));});
self.addEventListener('fetch',function(e){var req=e.request;if(req.method!=='GET')return;var url=new URL(req.url);
 if(url.pathname.indexOf('/functions/v1/tts')>=0){
  var key=audioKey(req.url);
  e.respondWith(caches.open(AUDIO_CACHE).then(function(c){
   return c.match(key).then(function(hit){
    if(hit){
     e.waitUntil(loadIndex().then(function(idx){
      if(idx[key]){idx[key].at=Date.now();return saveIndex(idx);}
     }).catch(function(){}));
     return hit;
    }
    return fetch(req).then(function(res){
     if(res&&res.ok)e.waitUntil(storeAudio(c,key,res.clone()).catch(function(){}));
     return res;
    });
   });
  }));
  return;
 }
 if(url.origin!==self.location.origin)return;
 e.respondWith(fetch(req).then(function(res){if(res&&res.ok&&(req.mode==='navigate'||/\.(js|css|webmanifest|png)$/.test(url.pathname))){var copy=res.clone();caches.open(CACHE_NAME).then(function(c){c.put(req,copy);});}return res;}).catch(function(){return caches.match(req).then(function(hit){return hit||caches.match('./index.html');});}));});
