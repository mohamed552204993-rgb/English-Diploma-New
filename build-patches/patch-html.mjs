import fs from 'node:fs';
const file = 'www/index.html';
let html = fs.readFileSync(file, 'utf8');
const start = html.indexOf('<script id="english-diploma-native-tts">');
const close = '</script>';
const end = start >= 0 ? html.indexOf(close, start) : -1;
const bridge = `<script id="english-diploma-native-tts">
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
      return plugin.speak(Object.assign({text:String(text||''),lang:'en-US',rate:slow?.6:.9,pitch:1,volume:1},extra||{}));
    },
    stop: function () { return plugin.stop(); },
    getVoices: function () { return plugin.getVoices(); }
  } : null;
  window.__cancelSpeech = function () {
    if(nativeReady&&plugin){try{var p=plugin.stop();if(p&&p.catch)p.catch(function(){});}catch(e){}}
    if(window.speechSynthesis){try{window.speechSynthesis.cancel();}catch(e){}}
  };
})();
</script>`;
if (start >= 0 && end >= 0) html = html.slice(0, start) + bridge + html.slice(end + close.length);
else html = html.replace('</body>', bridge + '</body>');

/* Always ask through getUserMedia on the first tap. Do not let a stale
   Permissions-API "denied" result suppress the native/browser permission prompt. */
const micFix = `async function micEnsure(){micErr=null;
  if(!window.isSecureContext){micErr={code:'insecure'};return false;}
  if(!navigator.mediaDevices||typeof navigator.mediaDevices.getUserMedia!=='function'){micErr={code:'unsupported'};return false;}
  let stream=null,timer=null;
  try{
    stream=await Promise.race([
      navigator.mediaDevices.getUserMedia({audio:{echoCancellation:true,noiseSuppression:true}}),
      new Promise((_,rej)=>{timer=setTimeout(()=>rej({name:'MicTimeout'}),30000);})]);
    clearTimeout(timer);
    stream.getTracks().forEach(t=>t.stop());
    try{localStorage.setItem('eb-mic','1');}catch(x){}
    await new Promise(r=>setTimeout(r,300));
    return true;
  }catch(e){clearTimeout(timer);try{localStorage.removeItem('eb-mic');}catch(x){}
    const n=(e&&e.name)||'',msg=(e&&e.message)||'';
    let code;
    if(n==='MicTimeout')code='timeout';
    else if(n==='SecurityError')code='insecure';
    else if(/NotAllowed|PermissionDenied/.test(n))code=/dismiss/i.test(msg)?'dismissed':'denied';
    else if(/NotFound|DevicesNotFound|Overconstrained/.test(n))code='notfound';
    else if(/NotReadable|TrackStart|Abort/.test(n))code='busy';
    else if(n==='TypeError')code='unsupported';
    else code='other';
    micErr={code,detail:n};return false;}}
`;
const micPattern = /async function micEnsure\(\)\s*\{[\s\S]*?\nasync function micDiag\(\)/;
if (micPattern.test(html)) html = html.replace(micPattern, micFix + '\nasync function micDiag()');
else console.warn('micEnsure not found; microphone patch skipped');

/* Prefer embedded clips; if a clip fails, or is absent, use native Android
   TextToSpeech, then the browser engine as a final fallback. */
const speechFix = `<script id="english-diploma-speech-fallback">
(function(){
  function browserSpeak(text, slow){
    try {
      if(!('speechSynthesis' in window) || !window.SpeechSynthesisUtterance) return false;
      window.speechSynthesis.cancel();
      var u=new SpeechSynthesisUtterance(text);
      u.lang=(window.S&&window.S.accent==='UK')?'en-GB':'en-US';
      u.rate=slow?0.6:0.9;
      try{if(typeof voiceFor==='function'){var v=voiceFor();if(v)u.voice=v;}}catch(e){}
      window.speechSynthesis.speak(u); return true;
    } catch(e){return false;}
  }
  function nativeSpeak(text, slow, quiet){
    if(window.NativeTextToSpeech){
      try{
        var lang=(window.S&&window.S.accent==='UK')?'en-GB':'en-US';
        Promise.resolve(window.NativeTextToSpeech.speak(text,!!slow,{lang:lang,rate:slow?0.6:0.9}))
          .catch(function(){if(!browserSpeak(text,slow)&&!quiet&&typeof toast==='function')toast('تعذر تشغيل الصوت. تحقق من تثبيت محرك تحويل النص إلى كلام.');});
        return true;
      }catch(e){}
    }
    if(!browserSpeak(text,slow)&&!quiet&&typeof toast==='function')toast('الصوت غير متاح على هذا الجهاز.');
    return false;
  }
  window.speak=function(value, slow, quiet){
    var text=String(value==null?'':value).trim(); if(!text)return;
    var isSlow=slow===true || !!(window.S&&window.S.slow);
    try{if(window.__cancelSpeech)window.__cancelSpeech();}catch(e){}
    try{if(typeof CUR!=='undefined'&&CUR)CUR.pause();}catch(e){}
    var clip=null;
    try{if(typeof AN!=='undefined'&&typeof norm==='function')clip=AN[norm(text)];}catch(e){}
    if(clip){
      try{
        var a=new Audio('data:audio/mpeg;base64,'+clip); a.playbackRate=isSlow?0.7:1;
        a.onended=function(){};
        var p=a.play();
        if(p&&typeof p.then==='function'){
          p.then(function(){try{CUR=a;}catch(e){}}).catch(function(){nativeSpeak(text,isSlow,quiet);});
        } else {try{CUR=a;}catch(e){}}
        return;
      }catch(e){}
    }
    nativeSpeak(text,isSlow,quiet);
  };
})();
</script>`;
if (!html.includes('id="english-diploma-speech-fallback"')) html = html.replace('</body>', speechFix + '</body>');

const icons = '<link rel="icon" type="image/png" sizes="192x192" href="./icon-192.png"><link rel="icon" type="image/png" sizes="512x512" href="./icon-512.png"><link rel="apple-touch-icon" sizes="192x192" href="./icon-192.png">';
if (/<link[^>]+rel=["'](?:icon|apple-touch-icon)/i.test(html)) html = html.replace(/<link[^>]+rel=["'](?:icon|apple-touch-icon)[^>]*>/i, icons);
else html = html.replace('</head>', icons + '</head>');
fs.writeFileSync(file, html, 'utf8');
console.log('Patched Android/browser speech fallback, first-tap microphone permission flow, and PWA icons.');
