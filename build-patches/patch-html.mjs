import fs from 'node:fs';
const file = 'www/index.html';
let html = fs.readFileSync(file, 'utf8');
const start = html.indexOf('<script id="english-diploma-native-tts">');
const close = '</script>';
const end = start >= 0 ? html.indexOf(close, start) : -1;
const hasBridge = start >= 0 && end >= 0;
const bridge = `<script id="english-diploma-native-tts">
/* Native Android speech bridge with fallback and asynchronous voice discovery. */
(function () {
  var cap = window.Capacitor, plugin = null;
  try {
    if (cap && cap.Plugins) plugin = cap.Plugins.NativeTextToSpeech || null;
    if (!plugin && cap && typeof cap.registerPlugin === 'function') plugin = cap.registerPlugin('NativeTextToSpeech');
  } catch (e) {}
  var nativeReady = !!(cap && typeof cap.isNativePlatform === 'function' && cap.isNativePlatform() && plugin);
  window.__nativeTTSAvailable = nativeReady;
  window.NativeTextToSpeech = nativeReady ? {
    speak: function (text, slow, extra) {
      return plugin.speak(Object.assign({text:String(text||''),lang:(window.S&&window.S.accent==='UK')?'en-GB':'en-US',rate:slow?.6:.9,pitch:1,volume:1},extra||{}));
    },
    stop: function () { return plugin.stop(); },
    getVoices: function () { return plugin.getVoices(); }
  } : null;
  window.__speakWithNative = function (u) {
    u = u || {};
    if (nativeReady && plugin) {
      try {
        Promise.resolve(plugin.speak({text:String(u.text||''),lang:String(u.lang||'en-US'),rate:Number(u.rate||.9),pitch:Number(u.pitch||1),volume:1,voiceName:(u.voice&&u.voice.name)?String(u.voice.name):''}))
          .then(function(){try{if(typeof u.onend==='function')u.onend({type:'end'});}catch(e){}})
          .catch(function(err){
            if(window.speechSynthesis&&window.SpeechSynthesisUtterance){try{window.speechSynthesis.speak(u);return;}catch(e){}}
            try{if(typeof u.onerror==='function')u.onerror({type:'error',error:String(err||'native-tts-error')});}catch(e){}
          });
        return;
      } catch(e) {}
    }
    if(window.speechSynthesis){try{return window.speechSynthesis.speak(u);}catch(e){}}
    try{if(typeof u.onerror==='function')u.onerror({type:'error',error:'speech-unavailable'});}catch(e){}
  };
  window.__cancelSpeech = function () {
    if(nativeReady&&plugin){try{var p=plugin.stop();if(p&&p.catch)p.catch(function(){});}catch(e){}}
    if(window.speechSynthesis){try{window.speechSynthesis.cancel();}catch(e){}}
  };
  window.__englishDiplomaVoicesReady = new Promise(function(resolve){
    if(!window.speechSynthesis||!window.speechSynthesis.getVoices){resolve([]);return;}
    var done=false;
    function collect(){var list=[];try{list=window.speechSynthesis.getVoices()||[];}catch(e){}
      if(list.length&&!done){done=true;resolve(list);}}
    collect();
    if(!done){try{window.speechSynthesis.addEventListener('voiceschanged',collect);}catch(e){}
      setTimeout(function(){collect();if(!done){done=true;resolve([]);}},3000);}
  });
})();
</script>`;
if (hasBridge) html = html.slice(0, start) + bridge + html.slice(end + close.length);\nelse html = html.replace('</body>', bridge + '</body>');
const icons = '<link rel="icon" type="image/png" sizes="192x192" href="./icon-192.png"><link rel="icon" type="image/png" sizes="512x512" href="./icon-512.png"><link rel="apple-touch-icon" sizes="192x192" href="./icon-192.png">';
if (/<link[^>]+rel=["'](?:icon|apple-touch-icon)/i.test(html)) {
  html = html.replace(/<link[^>]+rel=["'](?:icon|apple-touch-icon)[^>]*>/i, icons);
} else {
  html = html.replace('</head>', icons + '</head>');
}
fs.writeFileSync(file, html, 'utf8');
console.log('Patched native speech bridge and PWA icon declarations.');
