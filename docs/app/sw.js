'use strict';
const CACHE_NAME='english-diploma-shell-v9';
const AUDIO_CACHE='english-diploma-audio-v1';
const APP_SHELL=['./','./index.html','./manifest.webmanifest','./icon-192.png','./icon-512.png'];
self.addEventListener('install',function(e){e.waitUntil(caches.open(CACHE_NAME).then(function(c){return c.addAll(APP_SHELL).catch(function(){});}).then(function(){return self.skipWaiting();}));});
self.addEventListener('activate',function(e){e.waitUntil(caches.keys().then(function(ks){return Promise.all(ks.filter(function(k){return k!==CACHE_NAME&&k!==AUDIO_CACHE;}).map(function(k){return caches.delete(k);}));}).then(function(){return self.clients.claim();}));});
self.addEventListener('fetch',function(e){var req=e.request;if(req.method!=='GET')return;var url=new URL(req.url);
 if(url.pathname.indexOf('/functions/v1/tts')>=0){e.respondWith(caches.open(AUDIO_CACHE).then(function(c){return c.match(req).then(function(hit){if(hit)return hit;return fetch(req).then(function(res){if(res&&res.ok)c.put(req,res.clone());return res;});});}));return;}
 if(url.origin!==self.location.origin)return;
 e.respondWith(fetch(req).then(function(res){if(res&&res.ok&&(req.mode==='navigate'||/\.(js|css|webmanifest|png)$/.test(url.pathname))){var copy=res.clone();caches.open(CACHE_NAME).then(function(c){c.put(req,copy);});}return res;}).catch(function(){return caches.match(req).then(function(hit){return hit||caches.match('./index.html');});}));});
