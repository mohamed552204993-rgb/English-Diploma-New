import fs from 'node:fs';

const file = 'www/index.html';
let html = fs.readFileSync(file, 'utf8');

// Point every embedded Supabase client configuration at the project the
// owner actually controls (seerwlfzfbiunhghynch, verified 2026-12-20).
// The whhztpxodjwdbhbtixzb project is not accessible from the owner's
// Supabase account, so builds must not depend on it.
const ownedSupabaseUrl = 'https://seerwlfzfbiunhghynch.supabase.co';
const otherSupabaseUrl = 'https://whhztpxodjwdbhbtixzb.supabase.co';
const ownedPublishableKey = 'sb_publishable_5rLCTydWUpI7uNQo5nRQbA_4k90yixl';
const otherPublishableKey = 'sb_publishable_zSH4mWOusoqyNfAa5JIcmg_hNXpd7IE';
const hasOwned = html.includes(ownedSupabaseUrl) && html.includes(ownedPublishableKey);
const hasOther = html.includes(otherSupabaseUrl) && html.includes(otherPublishableKey);
if (!hasOwned && !hasOther) {
  throw new Error('No known Supabase client configuration was found; refusing to build with an unknown backend.');
}
html = html.replaceAll(otherSupabaseUrl, ownedSupabaseUrl).replaceAll(otherPublishableKey, ownedPublishableKey);
if (html.includes(otherSupabaseUrl) || html.includes(otherPublishableKey) || !html.includes(ownedSupabaseUrl)) {
  throw new Error('Supabase client configuration replacement was incomplete.');
}

function replaceRequired(pattern, replacement, label) {
  if (!pattern.test(html)) throw new Error('Required source not found: ' + label);
  html = html.replace(pattern, replacement);
}

// 1) Keep the embedded MP3 clips, but reliably fall back when a clip cannot play.
const speakReplacement = String.raw`function speak(t){
  const fallback = () => {
    try {
      if (window.NativeTextToSpeech) {
        const lang = (typeof S !== 'undefined' && S.accent === 'UK') ? 'en-GB' : 'en-US';
        Promise.resolve(window.NativeTextToSpeech.speak(String(t || ''), false, {lang:lang, rate:.85}))
          .catch(() => onlineSpeakFallback(t));
        return;
      }
    } catch (e) {}
    browserSpeakFallback(t);
  };
  try { if (CUR) CUR.pause(); } catch (e) {}
  const clip = (typeof AUDIO !== 'undefined' && AUDIO) ? AUDIO[t] : null;
  if (clip) {
    let usedFallback = false;
    const useFallback = () => { if (!usedFallback) { usedFallback = true; fallback(); } };
    try {
      const audio = new Audio('data:audio/mpeg;base64,' + clip);
      audio.preload = 'auto';
      audio.playbackRate = 1;
      audio.onerror = useFallback;
      CUR = audio;
      const result = audio.play();
      if (result && typeof result.catch === 'function') result.catch(useFallback);
      return;
    } catch (e) { useFallback(); return; }
  }
  fallback();
}
function onlineSpeakFallback(t, rate) {
  const text = String(t || '').trim();
  if (!text) return;
  try {
    if (CUR) { try { CUR.pause(); } catch (e) {} }
    const lang = (typeof S !== 'undefined' && S.accent === 'UK') ? 'en-GB' : 'en-US';
    const url = 'https://translate.google.com/translate_tts?ie=UTF-8&client=tw-ob&tl=' + lang + '&q=' + encodeURIComponent(text);
    const audio = new Audio(url);
    audio.preload = 'auto';
    audio.playbackRate = rate || .85;
    let settled = false;
    const fail = () => {
      if (settled) return;
      settled = true;
      browserSpeakFallbackLastResort(text);
    };
    audio.onerror = fail;
    CUR = audio;
    const p = audio.play();
    if (p && typeof p.catch === 'function') p.catch(fail);
    audio.onended = () => { settled = true; };
  } catch (e) { browserSpeakFallbackLastResort(text); }
}
function browserSpeakFallbackLastResort(t) {
  try {
    if (!('speechSynthesis' in window) || !window.SpeechSynthesisUtterance) {
      toast('تعذر الاتصال بخدمة الصوت؛ تحقق من الإنترنت');
      return;
    }
    window.speechSynthesis.cancel();
    const u = new SpeechSynthesisUtterance(String(t || ''));
    u.lang = (typeof S !== 'undefined' && S.accent === 'UK') ? 'en-GB' : 'en-US';
    u.rate = .85;
    window.speechSynthesis.speak(u);
  } catch (e) { toast('تعذر تشغيل الصوت؛ تحقق من الإنترنت وإعدادات الصوت'); }
}
function browserSpeakFallback(t) {
  try {
    if (!('speechSynthesis' in window) || !window.SpeechSynthesisUtterance) {
      onlineSpeakFallback(t);
      return;
    }
    window.speechSynthesis.cancel();
    const utterance = new SpeechSynthesisUtterance(String(t || ''));
    utterance.lang = (typeof S !== 'undefined' && S.accent === 'UK') ? 'en-GB' : 'en-US';
    utterance.rate = .85;
    try { if (typeof VOICE !== 'undefined' && VOICE) utterance.voice = VOICE; } catch (e) {}
    window.speechSynthesis.speak(utterance);
  } catch (e) { toast('تعذر تشغيل الصوت على هذا الجهاز'); }
}
function beep()`;
replaceRequired(/function speak\(t\)\s*\{[\s\S]*?\n\}\nfunction beep\(\)/, speakReplacement, 'original speak(t) function');

// 2) Patch the later speech override used by vocabulary and the separate listening player.
// The original project reassigns speak() after the first function, which bypassed
// the native bridge installed above. Keep working embedded clips, then use native TTS.
const overriddenSpeak = String.raw`speak=function(t,slow,quiet){
  const sl=slow===true||S.slow;
  try{if('speechSynthesis' in window)speechSynthesis.cancel();}catch(x){}
  const d=AN[norm(t)];
  if(d&&S.accent!=='UK'&&playClip(d,sl,quiet))return;
  const text=String(t||'').trim();
  if(!text)return;
  const lang=S.accent==='UK'?'en-GB':'en-US';
  if(window.NativeTextToSpeech){
    window.NativeTextToSpeech.speak(text,sl,{lang:lang,rate:sl?.6:.9})
      .catch(()=>onlineSpeakFallback(text));
    return;
  }
  if('speechSynthesis' in window&&window.SpeechSynthesisUtterance){
    try{
      const u=new SpeechSynthesisUtterance(text);u.lang=lang;u.rate=sl?.6:.9;
      const v=voiceFor();if(v)u.voice=v;speechSynthesis.speak(u);return;
    }catch(x){}
  }
  onlineSpeakFallback(text);
};`;
replaceRequired(/speak=function\(t,slow,quiet\)\s*\{[\s\S]*?\};/, overriddenSpeak, 'later speak reassignment');

const stopListening = "function stopL(){tok++;try{speechSynthesis.cancel();}catch(x){}}";
const stopListeningFixed = "function stopL(){tok++;try{speechSynthesis.cancel();}catch(x){}try{if(window.NativeTextToSpeech)window.NativeTextToSpeech.stop();}catch(x){}}";
if (html.includes(stopListening)) html = html.replace(stopListening, stopListeningFixed);

const listeningPlayer = String.raw`function play(lines,slow){
  stopL();const my=tok;plays++;
  const go=async i=>{
    if(my!==tok||i>=lines.length)return;
    const text=String(lines[i][1]||'');const lang=S.accent==='UK'?'en-GB':'en-US';
    const pitch=lines[i][0]==='B'?1.35:1;
    if(window.NativeTextToSpeech){
      try{await window.NativeTextToSpeech.speak(text,slow===true,{lang:lang,rate:slow?.6:.9,pitch:pitch});}
      catch(e){onlineSpeakFallback(text);await new Promise(resolve=>setTimeout(resolve,Math.max(1200,text.length*75)));}
      if(my===tok)setTimeout(()=>go(i+1),180);
      return;
    }
    if('speechSynthesis' in window&&window.SpeechSynthesisUtterance){
      const u=new SpeechSynthesisUtterance(text);u.lang=lang;u.rate=slow?.6:.9;u.pitch=pitch;
      try{const vs=speechSynthesis.getVoices(),w=u.lang.toLowerCase();const v=vs.find(x=>x.lang.replace('_','-').toLowerCase()===w);if(v)u.voice=v;}catch(x){}
      u.onend=()=>{if(my===tok)setTimeout(()=>go(i+1),250);};
      u.onerror=()=>{if(my===tok){onlineSpeakFallback(text);setTimeout(()=>go(i+1),Math.max(1200,text.length*75));}};
      speechSynthesis.speak(u);return;
    }
    onlineSpeakFallback(text);
    if(my===tok)setTimeout(()=>go(i+1),Math.max(1200,text.length*75));
  };
  go(0);
}`;
replaceRequired(/function play\(lines,slow\)\s*\{[\s\S]*?\n\s*go\(0\);\n\}/, listeningPlayer, 'listening lesson player');

// 2) Ask for the microphone only when the learner presses the microphone button.
// Capacitor's BridgeWebChromeClient displays Android's runtime permission dialog
// for AUDIO_CAPTURE when RECORD_AUDIO and MODIFY_AUDIO_SETTINGS are declared.
const micReplacement = String.raw`async function micEnsure(){
  micErr = null;
  if (!window.isSecureContext) { micErr = {code:'insecure'}; return false; }
  if (!navigator.mediaDevices || typeof navigator.mediaDevices.getUserMedia !== 'function') {
    micErr = {code:'unsupported'}; return false;
  }
  let stream = null, timer = null;
  try {
    stream = await Promise.race([
      navigator.mediaDevices.getUserMedia({audio:true}),
      new Promise((_, reject) => { timer = setTimeout(() => reject({name:'MicTimeout'}), 30000); })
    ]);
    clearTimeout(timer);
    stream.getTracks().forEach(track => track.stop());
    await new Promise(resolve => setTimeout(resolve, 250));
    return true;
  } catch (e) {
    clearTimeout(timer);
    const name = (e && e.name) || '';
    let code = 'other';
    if (name === 'MicTimeout') code = 'timeout';
    else if (name === 'SecurityError') code = 'insecure';
    else if (/NotAllowed|PermissionDenied/.test(name)) code = 'denied';
    else if (/NotFound|DevicesNotFound|Overconstrained/.test(name)) code = 'notfound';
    else if (/NotReadable|TrackStart|Abort/.test(name)) code = 'busy';
    else if (name === 'TypeError') code = 'unsupported';
    micErr = {code:code, detail:name};
    return false;
  }
}
async function micDiag()`;
replaceRequired(/async function micEnsure\(\)\s*\{[\s\S]*?\nasync function micDiag\(\)/, micReplacement, 'micEnsure function');

// 3) Remove the earlier ineffective global speech override, if it exists.
html = html.replace(/<script id="english-diploma-speech-fallback">[\s\S]*?<\/script>/g, '');

// 4) Register the native TTS bridge after the app's own script has loaded.
const bridge = String.raw`<script id="english-diploma-native-tts">
(function () {
  var cap = window.Capacitor, plugin = null;
  try {
    if (cap && cap.Plugins) plugin = cap.Plugins.NativeTextToSpeech || null;
    if (!plugin && cap && typeof cap.registerPlugin === 'function') plugin = cap.registerPlugin('NativeTextToSpeech');
  } catch (e) {}
  var nativeReady = !!(cap && typeof cap.isNativePlatform === 'function' && cap.isNativePlatform() && plugin);
  window.NativeTextToSpeech = nativeReady ? {
    speak: function (text, slow, extra) {
      var args = Object.assign({text:String(text || ''), lang:'en-US', rate:slow ? .6 : .9, pitch:1, volume:1}, extra || {});
      return plugin.speak(args);
    },
    stop: function () { return plugin.stop(); },
    getVoices: function () { return plugin.getVoices(); }
  } : null;
})();
</script>`;
const bridgePattern = /<script id="english-diploma-native-tts">[\s\S]*?<\/script>/;
if (bridgePattern.test(html)) html = html.replace(bridgePattern, bridge);
else html = html.replace('</body>', bridge + '\n</body>');

// 5) Ensure browser/PWA icon links point at the icon files already bundled by the project.
const iconLinks = '<link rel="icon" type="image/png" sizes="192x192" href="./icon-192.png"><link rel="icon" type="image/png" sizes="512x512" href="./icon-512.png"><link rel="apple-touch-icon" sizes="192x192" href="./icon-192.png">';
if (/<link[^>]+rel=["'](?:icon|apple-touch-icon)/i.test(html)) {
  html = html.replace(/<link[^>]+rel=["'](?:icon|apple-touch-icon)[^>]*>/i, iconLinks);
} else {
  html = html.replace('</head>', iconLinks + '\n</head>');
}
// Link the PWA manifest that already ships in www/ (it was never referenced).
if (!/<link[^>]+rel=["']manifest["']/i.test(html)) {
  html = html.replace('</head>', '<link rel="manifest" href="./manifest.webmanifest">\n</head>');
}

// 6) Repair the separate dialogue/listening player. Embedded-clip failures
// previously returned immediately without trying any speech fallback.
const clipFailure = "a.addEventListener('ended',()=>{if(aud===a)clearHL();});";
const clipRecovery = "a.addEventListener('ended',()=>{if(aud===a)clearHL();});\n      a.addEventListener('error',()=>{if(aud===a){clearHL();onlineSpeakFallback(spoken);fallback(total/(14*(slow?.6:.9))*1000);}});";
if (html.includes(clipFailure)) html = html.replace(clipFailure, clipRecovery);
const playFailure = "if(pr&&pr.catch)pr.catch(()=>toast('تعذر تشغيل الصوت. تأكد أن الجهاز ليس في الوضع الصامت.'));";
const playRecovery = "if(pr&&pr.catch)pr.catch(()=>{if(aud===a){clearHL();onlineSpeakFallback(spoken);fallback(total/(14*(slow?.6:.9))*1000);}});";
if (html.includes(playFailure)) html = html.replace(playFailure, playRecovery);
const noEngine = "if(!('speechSynthesis' in window)){toast('الصوت غير متاح على جهازك');return;}";
const noEngineRecovery = "if(!('speechSynthesis' in window)){onlineSpeakFallback(spoken);fallback(total/(14*(slow?.6:.9))*1000);return;}";
if (html.includes(noEngine)) html = html.replace(noEngine, noEngineRecovery);
html = html.replace('</head>', '<style id="toast-zfix">#toast{z-index:100001!important}</style></head>');
// Paint the current background from the very first frame. The legacy wood
// background style sits in <head>, while the current theme style is millions
// of characters later in this single-file app, so browsers showed the old
// brown background for seconds before parsing the new one. Injecting the
// current colours right after <head> (respecting the saved theme) removes
// that flash without changing the design.
const earlyBackground = '<style id="early-background">'
  + 'html,html body{background:#F7F8FC!important;background-image:none!important}'
  + '@media (prefers-color-scheme:dark){html:not([data-theme="light"]),html:not([data-theme="light"]) body{background:#0B1120!important;background-image:none!important}}'
  + 'html[data-theme="dark"],html[data-theme="dark"] body{background:#0B1120!important;background-image:none!important}'
  + 'html[data-theme="light"],html[data-theme="light"] body{background:#F7F8FC!important;background-image:none!important}'
  // Never reveal the legacy home (green/cream cover) while the rest of this
  // single file is still downloading/parsing: the old home renders from an
  // early script, the current UI only replaces it millions of characters
  // later, and the splash used to auto-hide after 4s regardless. Keep #app
  // hidden and the splash pinned until the current UI signals readiness
  // (window.__ds); the early script below reveals as a fallback if that
  // signal never arrives, so the app can never stay blank.
  + 'html:not(.ds-ready) #app{visibility:hidden!important}'
  + '#dsSplash{position:fixed!important;inset:0!important;z-index:100000!important;background:#101B33!important;display:flex!important;flex-direction:column;align-items:center;justify-content:center;gap:6px;color:#F1F5F9;animation:none!important}'
  + '#dsSplash.out{opacity:0!important;pointer-events:none!important}'
  + '</style>'
  + '<script id="early-theme">(function(){try{var s=JSON.parse(localStorage.getItem("dipl-en-v1")||"{}");'
  + 'if(s&&(s.theme==="dark"||s.theme==="light"))document.documentElement.setAttribute("data-theme",s.theme);}catch(e){}'
  + 'var t0=Date.now();var iv=setInterval(function(){'
  + 'if(window.__ds){document.documentElement.classList.add("ds-ready");clearInterval(iv);}'
  + 'else if(Date.now()-t0>15000){document.documentElement.classList.add("ds-ready");'
  + 'var sp=document.getElementById("dsSplash");if(sp)sp.remove();clearInterval(iv);}},100);})();</script>';
if (!html.includes('id="early-background"')) {
  if (!html.includes('<head>')) throw new Error('Could not find <head> for early background');
  html = html.replace('<head>', '<head>' + earlyBackground);
}
// Delete the legacy interface's cover/logo entirely (owner request): the
// green/cream diploma cover JPEG in the old home template, the same cover
// as og:image, the old home title/subtitle/continue card, and their CSS.
// The current UI (splash/gate/nav logo PNG, new Home, Learn header) and the
// curriculum level/unit list that the Learn tab still uses are untouched.
{
  const before = html.length;
  html = html.replace(/<meta property="og:image" content="data:image\/[^"]*">/, '');
  html = html.replace(/<meta property="og:image:(?:width|height)" content="[^"]*">/g, '');
  html = html.replace(/<meta name="twitter:image" content="data:image\/[^"]*">/, '');
  html = html.replace(/<img class="cover-img" src="data:image\/[^"]*" alt="غلاف دبلوم إنجليزي"[^>]*><h1>دبلوم إنجليزي<\/h1>\s*<p class="cover-sub">[^<]*<\/p>/, '');
  html = html.replace(/\s*<div class="cont"><div class="t">[\s\S]*?<\/button><\/div>/, '');
  html = html.replace(/\.cover-img,\.cover-sub,#page>\.cont\{display:none\}\n?/g, '');
  html = html.replace(/\.cover-img\{[^}]*\}\n?/g, '');
  html = html.replace(/\.cover-sub\{[^}]*\}\n?/g, '');
  html = html.replace(/\.cont\{[^}]*\}\n?/g, '');
  html = html.replace(/\.cont \.t\{[^}]*\}\n?/g, '');
  html = html.replace(/\.cont small\{[^}]*\}\n?/g, '');
  html = html.replace(/body\[data-view=index\] #page>h1\{display:none\}\n?/g, '');
  html = html.replace(/page\.querySelectorAll\('\.cover-img,\.cover-sub,\.cont,\.dash'\)/g, "page.querySelectorAll('.dash')");
  html = html.replace(/\["غلاف دبلوم إنجليزي","English Diploma cover"\],/g, '');
  html = html.replace(/\["مستويات CEFR من A1 وما بعدها\. كل درس فيه مفردات تسمعها، وفكرة قصيرة، وتمارين تصحَّح فوراً\.","CEFR levels from A1 up\. Every lesson has vocabulary you can hear, a short idea, and exercises that are marked instantly\."\],\n?/g, '');
  for (const marker of ['cover-img', 'cover-sub', 'غلاف دبلوم', 'og:image']) {
    if (html.includes(marker)) throw new Error('Legacy cover marker still present after strip: ' + marker);
  }
  const removed = before - html.length;
  if (removed > 0 && removed < 200000) throw new Error('Legacy cover strip removed suspiciously little: ' + removed);
}
const slowOld = "function speakSlow(t){try{speechSynthesis.cancel();const u=new SpeechSynthesisUtterance(t);u.lang=S.accent==='UK'?'en-GB':'en-US';u.rate=.6;speechSynthesis.speak(u);}catch(x){toast('الصوت غير متاح');}}";
// Slow button: reuse speak(t, true) so the embedded clip plays at slow
// rate (device-verified silent when it went straight to native TTS).
const slowNew = "window.speakSlow=function speakSlow(t){try{const text=String(t||'');try{document.querySelectorAll('[data-a=\"slow\"]').forEach(b=>{const o=b.innerHTML;b.textContent='🐢 جارٍ التشغيل ببطء…';setTimeout(()=>{b.innerHTML=o;},2500);});}catch(e){}const d=(typeof AN!=='undefined'&&typeof norm==='function')?AN[norm(text)]:null;if(false&&d&&S.accent!=='UK'){try{const c=ac();if(c&&c.decodeAudioData){if(c.resume)c.resume();const bin=atob(d),u=new Uint8Array(bin.length);for(let i=0;i<bin.length;i++)u[i]=bin.charCodeAt(i);c.decodeAudioData(u.buffer,buf=>{const n=c.createBufferSource();n.buffer=buf;n.playbackRate.value=.55;n.connect(c.destination);n.start();},()=>playClip(d,true));return;}}catch(e){}playClip(d,true);return;}if(window.NativeTextToSpeech){window.NativeTextToSpeech.speak(text,true,{lang:S.accent==='UK'?'en-GB':'en-US',rate:.55}).catch(()=>onlineSpeakFallback(text,.65));return;}onlineSpeakFallback(text,.65);}catch(x){onlineSpeakFallback(t,.65);}}";
if (html.includes(slowOld)) html = html.replace(slowOld, slowNew);
else throw new Error('Could not find exact speakSlow implementation');
// 7) Google OAuth return on Android: Google sign-in opens in the external
// browser, so redirecting back to https://localhost/ strands the session
// there. On native platforms redirect to the app's own deep link instead,
// handled by a small local Capacitor plugin generated below (its manifest
// adds the intent filter to MainActivity via manifest merger).
const googleTarget = "var target=c.url.replace(/\\/$/,'')+'/auth/v1/authorize?provider=google&redirect_to='+encodeURIComponent(redirect());";
const googleTargetNative = "var target=c.url.replace(/\\/$/,'')+'/auth/v1/authorize?provider=google&redirect_to='+encodeURIComponent(window.__authRedirect?window.__authRedirect():redirect());";
if (html.includes(googleTarget)) html = html.replace(googleTarget, googleTargetNative);
else if (!html.includes(googleTargetNative)) throw new Error('Could not find Google authorize target');

// Email confirmation, password-recovery, and OTP links use the same
// redirect() helper; on native they must also return via the deep link,
// otherwise the link in the email opens https://localhost/ in the phone
// browser and strands the session there, exactly like Google did.
const redirectOld = "function redirect(){return location.origin+location.pathname.replace(/index\\.html$/,'')}";
const redirectNew = "function redirect(){return window.__authRedirect?window.__authRedirect():(location.origin+location.pathname.replace(/index\\.html$/,''))}";
if (html.includes(redirectOld)) html = html.replace(redirectOld, redirectNew);
else if (!html.includes(redirectNew)) throw new Error('Could not find auth redirect helper');

const authBridge = String.raw`<script id="english-diploma-auth-return">
(function () {
  var cap = window.Capacitor, plugin = null;
  try {
    if (cap && cap.Plugins) plugin = cap.Plugins.AuthReturn || null;
    if (!plugin && cap && typeof cap.registerPlugin === 'function') plugin = cap.registerPlugin('AuthReturn');
  } catch (e) {}
  var nativeReady = !!(cap && typeof cap.isNativePlatform === 'function' && cap.isNativePlatform() && plugin);
  window.__authRedirect = function () {
    return nativeReady ? 'com.englishdiploma.standalone://auth-callback' : (location.origin + location.pathname.replace(/index\.html$/, ''));
  };
  if (!nativeReady) return;
  function handle(url) {
    try {
      if (!url || url.indexOf('auth-callback') < 0) return;
      var hash = url.split('#')[1] || '';
      var p = new URLSearchParams(hash);
      var at = p.get('access_token'), rt = p.get('refresh_token');
      if (at && rt) {
        localStorage.setItem('dipl-en-sess', JSON.stringify({access_token: at, refresh_token: rt}));
        location.reload();
      }
    } catch (e) {}
  }
  try { plugin.addListener('authReturn', function (data) { handle(data && data.url); }); } catch (e) {}
  try { plugin.getLaunchUrl().then(function (data) { handle(data && data.url); }).catch(function () {}); } catch (e) {}
})();
</script>`;
const authBridgePattern = /<script id="english-diploma-auth-return">[\s\S]*?<\/script>/;
if (authBridgePattern.test(html)) html = html.replace(authBridgePattern, authBridge);
else html = html.replace('</body>', authBridge + '\n</body>');

// Generate the local AuthReturn Capacitor plugin and register it as a
// file dependency so `npm install` + `cap sync` pick it up at build time.
import path from 'node:path';
const pluginDir = path.join('plugins', 'auth-return');
const pluginFiles = {
  'package.json': JSON.stringify({
    name: 'auth-return',
    version: '1.0.0',
    description: 'English Diploma OAuth deep-link return',
    capacitor: { android: { src: 'android' } }
  }, null, 2) + '\n',
  'android/build.gradle': [
    'buildscript {',
    '    repositories { google(); mavenCentral() }',
    '    dependencies { classpath "com.android.tools.build:gradle:8.7.2" }',
    '}',
    'apply plugin: "com.android.library"',
    'android {',
    '    namespace "com.englishdiploma.authreturn"',
    '    compileSdk rootProject.ext.compileSdkVersion',
    '    defaultConfig {',
    '        minSdkVersion rootProject.ext.minSdkVersion',
    '        targetSdkVersion rootProject.ext.targetSdkVersion',
    '        versionCode 1',
    '        versionName "1.0"',
    '    }',
    '    compileOptions {',
    '        sourceCompatibility JavaVersion.VERSION_21',
    '        targetCompatibility JavaVersion.VERSION_21',
    '    }',
    '}',
    'repositories { google(); mavenCentral() }',
    'dependencies {',
    '    implementation project(":capacitor-android")',
    '    // Plugin.getActivity() returns AppCompatActivity, which capacitor-android',
    '    // exposes only as an implementation dependency, so declare it here too.',
    '    implementation "androidx.appcompat:appcompat:${rootProject.ext.has(\'androidxAppCompatVersion\') ? rootProject.ext.androidxAppCompatVersion : \'1.7.0\'}"',
    '}',
    ''
  ].join('\n'),
  'android/src/main/AndroidManifest.xml': [
    '<?xml version="1.0" encoding="utf-8"?>',
    '<manifest xmlns:android="http://schemas.android.com/apk/res/android">',
    '    <application>',
    '        <activity android:name="com.englishdiploma.standalone.MainActivity" android:exported="true">',
    '            <intent-filter>',
    '                <action android:name="android.intent.action.VIEW" />',
    '                <category android:name="android.intent.category.DEFAULT" />',
    '                <category android:name="android.intent.category.BROWSABLE" />',
    '                <data android:scheme="com.englishdiploma.standalone" android:host="auth-callback" />',
    '            </intent-filter>',
    '        </activity>',
    '    </application>',
    '</manifest>',
    ''
  ].join('\n'),
  'android/src/main/java/com/englishdiploma/authreturn/AuthReturnPlugin.java': [
    'package com.englishdiploma.authreturn;',
    '',
    'import android.content.Intent;',
    'import com.getcapacitor.JSObject;',
    'import com.getcapacitor.Plugin;',
    'import com.getcapacitor.PluginCall;',
    'import com.getcapacitor.PluginMethod;',
    'import com.getcapacitor.annotation.CapacitorPlugin;',
    '',
    '@CapacitorPlugin(name = "AuthReturn")',
    'public class AuthReturnPlugin extends Plugin {',
    '',
    '    @Override',
    '    protected void handleOnNewIntent(Intent intent) {',
    '        super.handleOnNewIntent(intent);',
    '        String url = intent != null ? intent.getDataString() : null;',
    '        if (url != null) {',
    '            JSObject ret = new JSObject();',
    '            ret.put("url", url);',
    '            notifyListeners("authReturn", ret, true);',
    '        }',
    '    }',
    '',
    '    @PluginMethod',
    '    public void getLaunchUrl(PluginCall call) {',
    '        JSObject ret = new JSObject();',
    '        String url = null;',
    '        try {',
    '            Intent intent = getActivity().getIntent();',
    '            if (intent != null) url = intent.getDataString();',
    '        } catch (Exception ignored) {}',
    '        ret.put("url", url);',
    '        call.resolve(ret);',
    '    }',
    '}',
    ''
  ].join('\n')
};
for (const [rel, content] of Object.entries(pluginFiles)) {
  const dest = path.join(pluginDir, rel);
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.writeFileSync(dest, content, 'utf8');
}
const pkg = JSON.parse(fs.readFileSync('package.json', 'utf8'));
pkg.dependencies = pkg.dependencies || {};
pkg.dependencies['auth-return'] = 'file:plugins/auth-return';
fs.writeFileSync('package.json', JSON.stringify(pkg, null, 2) + '\n', 'utf8');


// Subscriptions + referrals UI (free/pro status, invite code, ?ref= signup
// auto-fill, invites page). Isolated script; lessons/design untouched.
// Grants are server-side only (subscriptions Edge Function + Postgres RPCs).
const edSubUi = "<script id=\"english-diploma-subscriptions\">\n(function(){\n'use strict';\nvar REF_KEY='dipl-en-ref',INSTALL_KEY='dipl-en-install',CLAIMED_KEY='dipl-en-ref-claimed';\nfunction ls(k,v){try{if(v===undefined)return localStorage.getItem(k);if(v===null)localStorage.removeItem(k);else localStorage.setItem(k,v);}catch(e){return null;}}\nfunction sess(){try{var j=JSON.parse(ls('dipl-en-sess')||'null');return j&&j.access_token?j:null;}catch(e){return null;}}\nfunction cfg(){return window.SUPABASE_CONFIG||{};}\nfunction esc(s){return String(s==null?'':s).replace(/[&<>\"']/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','\"':'&quot;',\"'\":'&#39;'}[c];});}\nfunction toast2(t){try{if(typeof toast==='function')toast(t);}catch(e){}}\n/* invite link ?ref=CODE -> remember until email is confirmed + first login */\ntry{var q=new URLSearchParams(location.search),ref=(q.get('ref')||'').trim().toUpperCase();\n if(ref){ls(REF_KEY,ref);ls(CLAIMED_KEY,null);}}catch(e){}\n/* stable install id (random, no IMEI/MAC/personal data) */\nvar install=ls(INSTALL_KEY);\nif(!install){install='i'+Date.now().toString(36)+Math.random().toString(36).slice(2)+Math.random().toString(36).slice(2);ls(INSTALL_KEY,install);}\nfunction hashStr(s){var h1=0xdeadbeef,h2=0x41c6ce57;for(var i=0;i<s.length;i++){var c=s.charCodeAt(i);h1=Math.imul(h1^c,2654435761);h2=Math.imul(h2^c,1597334677);}h1=Math.imul(h1^(h1>>>16),2246822507)^Math.imul(h2^(h2>>>13),3266489909);h2=Math.imul(h2^(h2>>>16),2246822507)^Math.imul(h1^(h1>>>13),3266489909);return (h2>>>0).toString(16).padStart(8,'0')+(h1>>>0).toString(16).padStart(8,'0');}\nfunction deviceHash(){var fp=[install,navigator.platform||'',navigator.language||'',Intl.DateTimeFormat().resolvedOptions().timeZone||'',screen.width+'x'+screen.height].join('|');return 'd'+hashStr(fp)+hashStr(fp.split('').reverse().join(''));}\nfunction platform(){try{if(window.Capacitor&&Capacitor.isNativePlatform&&Capacitor.isNativePlatform())return 'android';}catch(e){}return 'web';}\nasync function refreshSess(){var c=cfg(),s=sess();if(!c.url||!s||!s.refresh_token)return false;try{var r=await fetch(c.url.replace(/\\/$/,'')+'/auth/v1/token?grant_type=refresh_token',{method:'POST',headers:{'Content-Type':'application/json','apikey':c.key},body:JSON.stringify({refresh_token:s.refresh_token})});if(!r.ok)return false;var j=await r.json();if(!j.access_token)return false;ls('dipl-en-sess',JSON.stringify({access_token:j.access_token,refresh_token:j.refresh_token||s.refresh_token}));return true;}catch(e){return false;}}\nasync function callFn(body,retried){\n var c=cfg(),s=sess();if(!c.url||!s)return null;\n var r=await fetch(c.url.replace(/\\/$/,'')+'/functions/v1/subscriptions',{method:'POST',\n  headers:{'Content-Type':'application/json','Authorization':'Bearer '+s.access_token,'apikey':c.key},\n  body:JSON.stringify(Object.assign({device_hash:deviceHash(),platform:platform()},body||{}))});\n var j=null;try{j=await r.json();}catch(e){}\n if(r.status===401&&!retried&&await refreshSess())return callFn(body,true);\n return {ok:r.ok,status:r.status,j:j};\n}\nvar statusCache=null,statusAt=0,lastStatusError='';\nfunction normStatus(j){if(!j||typeof j!=='object')return null;\n /* Accept canonical {ok,profile,subscription} AND flat legacy\n    {isPremium,referralCode,plan,expires_at} shapes: a 200 must not\n    be treated as an error just because ok/profile are absent. */\n var st2=(j.status&&typeof j.status==='object')?j.status:{};\n var code=(j.profile&&j.profile.referral_code)||j.referral_code||j.referralCode||j.invite_code||(st2.profile&&st2.profile.referral_code)||st2.referral_code||st2.referralCode||st2.invite_code||'';\n var sub=j.subscription||st2.subscription||{};\n var rc=j.referral_claim||st2.referral_claim||null;\n var pro=!!(sub.is_pro||sub.isPremium||j.is_pro||j.isPremium||st2.is_pro||st2.isPremium||sub.plan==='pro'||j.plan==='pro'||st2.plan==='pro');\n if(!j.ok&&!j.profile&&!code&&j.isPremium===undefined&&j.is_pro===undefined)return null;\n return {ok:true,profile:Object.assign({},st2.profile||{},j.profile||{},{referral_code:code}),\n  subscription:Object.assign({},sub,{is_pro:pro,current_period_end:sub.current_period_end||sub.expires_at||j.current_period_end||j.expires_at||null}),\n  referrals:j.referrals||st2.referrals||[],claims:j.claims||st2.claims||[],\n  ai_used_today:j.ai_used_today||st2.ai_used_today||0,ai_daily_limit:j.ai_daily_limit||st2.ai_daily_limit||(pro?100:10),\n  referral_claim:rc,can_claim_referral:(j.can_claim_referral!==undefined?j.can_claim_referral:(st2.can_claim_referral!==undefined?st2.can_claim_referral:(!rc||rc.can_claim!==false)))};}\nasync function getStatus(force){\n if(!force&&statusCache&&Date.now()-statusAt<60000)return statusCache;\n var r=await callFn({action:'status'}).catch(function(){return null;});\n var st=r&&r.ok?normStatus(r.j):null;\n if(st){statusCache=st;statusAt=Date.now();lastStatusError='';return st;}\n lastStatusError=(r&&r.j&&(r.j.stage||r.j.error))||(r?('http_'+r.status):'network');\n return null;\n}\n/* claim a pending invite once signed in (Google or email; server checks\n   email confirmation, self/repeat/device). ?ref= persists in localStorage\n   across OAuth redirect and onboarding until rewarded/rejected. */\nfunction reasonText(reason){\n var map={code_not_found:'\u0643\u0648\u062f \u0627\u0644\u062f\u0639\u0648\u0629 \u063a\u064a\u0631 \u0635\u062d\u064a\u062d. \u062a\u0623\u0643\u062f \u0645\u0646\u0647 \u0648\u062d\u0627\u0648\u0644 \u0645\u0631\u0629 \u0623\u062e\u0631\u0649.',\n self_referral:'\u0644\u0627 \u064a\u0645\u0643\u0646\u0643 \u0627\u0633\u062a\u062e\u062f\u0627\u0645 \u0643\u0648\u062f \u062f\u0639\u0648\u062a\u0643 \u0623\u0646\u062a.',\n already_claimed:'\u0633\u0628\u0642 \u062a\u0641\u0639\u064a\u0644 \u062f\u0639\u0648\u0629 \u0639\u0644\u0649 \u0647\u0630\u0627 \u0627\u0644\u062d\u0633\u0627\u0628\u060c \u0648\u0644\u0627 \u064a\u0645\u0643\u0646 \u062a\u0643\u0631\u0627\u0631\u0647\u0627.',\n device_already_rewarded:'\u0633\u0628\u0642 \u0645\u0646\u062d \u0645\u0643\u0627\u0641\u0623\u0629 \u0627\u0644\u062f\u0639\u0648\u0629 \u0639\u0644\u0649 \u0647\u0630\u0627 \u0627\u0644\u062c\u0647\u0627\u0632 \u0644\u062d\u0633\u0627\u0628 \u0622\u062e\u0631.',\n email_not_confirmed:'\u0623\u0643\u0651\u062f \u0628\u0631\u064a\u062f\u0643 \u0627\u0644\u0625\u0644\u0643\u062a\u0631\u0648\u0646\u064a \u0623\u0648\u0644\u0627\u064b \u062b\u0645 \u062d\u0627\u0648\u0644 \u0645\u0631\u0629 \u0623\u062e\u0631\u0649.',\n daily_referral_limit:'\u0648\u0635\u0644 \u0635\u0627\u062d\u0628 \u0627\u0644\u062f\u0639\u0648\u0629 \u0644\u062d\u062f \u0627\u0644\u062f\u0639\u0648\u0627\u062a \u0627\u0644\u064a\u0648\u0645\u064a. \u062d\u0627\u0648\u0644 \u063a\u062f\u0627\u064b.',\n referrals_disabled:'\u0627\u0644\u062f\u0639\u0648\u0627\u062a \u0645\u062a\u0648\u0642\u0641\u0629 \u0645\u0624\u0642\u062a\u0627\u064b.'};\n return map[reason]||'\u062a\u0639\u0630\u0651\u0631 \u062a\u0641\u0639\u064a\u0644 \u0643\u0648\u062f \u0627\u0644\u062f\u0639\u0648\u0629 \u0627\u0644\u0622\u0646. \u062d\u0627\u0648\u0644 \u0645\u0631\u0629 \u0623\u062e\u0631\u0649.';}\nvar claiming=false;\nasync function claimCode(code,manual){\n code=String(code||'').trim().toUpperCase();if(!code||claiming||!sess())return null;\n claiming=true;\n try{\n  var r=await callFn({action:'claim',code:code});\n  var j=r&&r.j?r.j:null;\n  if(j&&j.status==='rewarded'){ls(CLAIMED_KEY,code);ls(REF_KEY,null);statusCache=null;\n   toast2('\ud83c\udf89 \u062d\u0635\u0644\u062a \u0639\u0644\u0649 7 \u0623\u064a\u0627\u0645 \u0627\u062d\u062a\u0631\u0627\u0641\u064a\u0629 \u0645\u062c\u0627\u0646\u064a\u0629 \u0645\u0646 \u062f\u0639\u0648\u0629 \u0635\u062f\u064a\u0642\u0643');refreshCard();}\n  else if(j&&j.status==='rejected'){\n   if(!manual||j.reason==='already_claimed'||j.reason==='device_already_rewarded'){ls(CLAIMED_KEY,code);ls(REF_KEY,null);statusCache=null;}\n  } else if(j&&j.status==='pending'){ls(REF_KEY,code);}\n  return j;\n }catch(e){return null;}finally{claiming=false;}\n}\nasync function tryClaim(){\n var code=ls(REF_KEY);if(!code||!sess()||ls(CLAIMED_KEY)===code)return null;\n return claimCode(code,false);\n}\n/* signup form: optional invite-code field, auto-filled from ?ref= */\nfunction injectSignupField(){\n var p2=document.getElementById('suPass2');if(!p2||document.getElementById('suRef'))return;\n var label=p2.closest('label');if(!label)return;\n var wrap=document.createElement('label');wrap.className='gt-fld';\n wrap.innerHTML='<span class=\"l\">\u0643\u0648\u062f \u062f\u0639\u0648\u0629 \u0635\u062f\u064a\u0642 (\u0627\u062e\u062a\u064a\u0627\u0631\u064a)</span><span class=\"gt-in\">'+\n  '<input id=\"suRef\" type=\"text\" dir=\"ltr\" placeholder=\"EDXXXXXXXX\" autocomplete=\"off\" autocapitalize=\"characters\" maxlength=\"32\"></span>';\n label.parentNode.insertBefore(wrap,label.nextSibling);\n var inp=wrap.querySelector('#suRef');inp.value=ls(REF_KEY)||'';\n inp.addEventListener('input',function(){var v=inp.value.trim().toUpperCase();if(v){ls(REF_KEY,v);ls(CLAIMED_KEY,null);}else ls(REF_KEY,null);});\n}\n/* profile card + invites overlay */\nfunction fmtDate(d){if(!d)return '';try{return new Date(d).toLocaleDateString('ar',{year:'numeric',month:'long',day:'numeric'});}catch(e){return d;}}\nfunction inviteLink(code){return 'https://mohamed552204993-rgb.github.io/English-Diploma-New/app/?ref='+encodeURIComponent(code||'');}\n\n/* plans comparison: truthful to current implementation — all lessons are\n   accessible on both plans; Pro only widens the AI tutor daily limit.\n   Payment is not live yet, Pro days are earned via referrals. */\nfunction planCard(title,price,per,feats,current,pro){\n var badge=current?'<span style=\"display:inline-block;background:#16a34a;color:#fff;border-radius:999px;padding:2px 10px;font-size:12px;font-weight:700;margin-bottom:6px\">✅ خطتك الحالية</span><br>':'';\n var lis=feats.map(function(f){return '<li style=\"margin:5px 0\">✔️ '+f+'</li>';}).join('');\n return '<div style=\"border:'+(current?'2.5px solid #16a34a':'1.5px solid rgba(128,128,128,.35)')+';border-radius:14px;padding:12px;'+(pro?'background:linear-gradient(160deg,rgba(245,158,11,.14),rgba(245,158,11,.03));':'')+'\">'+badge+\n  '<b style=\"font-size:17px\">'+title+'</b>'+\n  '<div style=\"margin:4px 0 8px\"><b style=\"font-size:20px\">'+price+'</b> <small>'+per+'</small></div>'+\n  '<ul style=\"list-style:none;padding:0;margin:0;font-size:14px;line-height:1.55\">'+lis+'</ul></div>';\n}\nfunction plansHtml(pro,known){\n var free=planCard('الخطة المجانية','0 ريال','للأبد',[\n  'كل الدروس والمستويات من A1 إلى C2 متاحة',\n  'دروس الاستماع والنطق بالميكروفون والصوتيات',\n  'المدرس الذكي: 10 رسائل يومياً',\n  'حفظ تقدمك ومزامنته بين أجهزتك عند تسجيل الدخول',\n  'كود دعوة خاص بك: كل صديق يسجل بكودك تكسب أنت وهو 7 أيام احترافية مجاناً'\n ],known&&!pro,false);\n var proC=planCard('⭐ الخطة الاحترافية','20 ريالاً','شهرياً',[\n  'كل مزايا الخطة المجانية، وكل الدروس تبقى متاحة',\n  'المدرس الذكي: 100 رسالة يومياً (10 أضعاف المجانية)',\n  'حفظ تقدمك ومزامنته بين أجهزتك',\n  'أيام الدعوات المجانية تتراكم فوق اشتراكك ولا تضيع',\n  'الدفع الشهري قريباً — وحالياً تقدر تكسب الاحترافية مجاناً بدعوة أصدقائك'\n ],known&&pro,true);\n return '<div class=\"edPlans\" style=\"margin-top:14px\"><h3 style=\"margin:0 0 8px\">خطط الاشتراك</h3>'+\n  '<div style=\"display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:10px\">'+free+proC+'</div></div>';\n}\nfunction addPlans(st){\n var card=document.getElementById('edSubCard');if(!card||card.querySelector('.edPlans'))return;\n var pro,known;\n if(st){pro=!!(st.subscription&&st.subscription.is_pro);known=true;}\n else{var t=card.textContent||'';pro=t.indexOf('الخطة الاحترافية')>=0;known=pro||t.indexOf('الخطة المجانية')>=0;}\n var d=document.createElement('div');d.innerHTML=plansHtml(pro,known);\n card.appendChild(d.firstChild);\n}\nfunction cardHtml(st){\n if(!st&&sess())return '<div class=\"card\" id=\"edSubCard\"><b>\u0627\u0644\u0627\u0634\u062a\u0631\u0627\u0643 \u0648\u0627\u0644\u062f\u0639\u0648\u0627\u062a</b>'+\n  '<p style=\"margin:6px 0\">\u062a\u0639\u0630\u0651\u0631 \u062a\u062d\u0645\u064a\u0644 \u062e\u0637\u062a\u0643 \u0648\u0643\u0648\u062f \u062f\u0639\u0648\u062a\u0643 \u0627\u0644\u0622\u0646. \u062d\u0627\u0648\u0644 \u0645\u0631\u0629 \u0623\u062e\u0631\u0649.'+(lastStatusError?' <small dir=\"ltr\">('+esc(lastStatusError)+')</small>':'')+'</p>'+\n  '<button type=\"button\" class=\"dsbtn\" id=\"edRetryBtn\">\u0625\u0639\u0627\u062f\u0629 \u0627\u0644\u0645\u062d\u0627\u0648\u0644\u0629</button></div>';\n if(!st)return '<div class=\"card\" id=\"edSubCard\"><b>\u0627\u0644\u0627\u0634\u062a\u0631\u0627\u0643 \u0648\u0627\u0644\u062f\u0639\u0648\u0627\u062a</b>'+\n  '<p style=\"margin:6px 0\">\u0633\u062c\u0651\u0644 \u0627\u0644\u062f\u062e\u0648\u0644 \u0644\u0639\u0631\u0636 \u062e\u0637\u062a\u0643 \u0648\u0643\u0648\u062f \u062f\u0639\u0648\u062a\u0643. \u0627\u062f\u0639\u064f \u0635\u062f\u064a\u0642\u0627\u064b \u0648\u0627\u0643\u0633\u0628 \u0623\u0633\u0628\u0648\u0639\u0627\u064b \u0645\u062c\u0627\u0646\u064a\u0627\u064b \ud83c\udf81</p></div>';\n var sub=st.subscription||{},pro=!!sub.is_pro,code=(st.profile&&st.profile.referral_code)||'';\n return '<div class=\"card\" id=\"edSubCard\"><b>'+(pro?'\u2b50 \u0627\u0644\u062e\u0637\u0629 \u0627\u0644\u0627\u062d\u062a\u0631\u0627\u0641\u064a\u0629':'\u0627\u0644\u062e\u0637\u0629 \u0627\u0644\u0645\u062c\u0627\u0646\u064a\u0629')+'</b>'+\n  (pro&&sub.current_period_end?'<p style=\"margin:6px 0\">\u0627\u0634\u062a\u0631\u0627\u0643\u0643 \u0627\u0644\u0627\u062d\u062a\u0631\u0627\u0641\u064a \u062d\u062a\u0649 '+esc(fmtDate(sub.current_period_end))+'</p>'\n   :'<p style=\"margin:6px 0\">\u0643\u0644 \u0627\u0644\u062f\u0631\u0648\u0633 \u0645\u062a\u0627\u062d\u0629\u060c \u0648\u0627\u0644\u0645\u062f\u0631\u0633 \u0627\u0644\u0630\u0643\u064a '+(st.ai_daily_limit||10)+' \u0631\u0633\u0627\u0626\u0644 \u064a\u0648\u0645\u064a\u0627\u064b. \u0627\u0644\u0627\u062d\u062a\u0631\u0627\u0641\u064a 20 \u0631\u064a\u0627\u0644\u0627\u064b \u0634\u0647\u0631\u064a\u0627\u064b (\u0627\u0644\u062f\u0641\u0639 \u0642\u0631\u064a\u0628\u0627\u064b).</p>')+\n  (code?'<p style=\"margin:6px 0\">\u0643\u0648\u062f \u062f\u0639\u0648\u062a\u0643: <b dir=\"ltr\">'+esc(code)+'</b></p>':'')+\n  '<button type=\"button\" class=\"dsbtn\" id=\"edInviteBtn\">\ud83c\udf81 \u0627\u062f\u0639\u064f \u0635\u062f\u064a\u0642\u0627\u064b \u0648\u0627\u0643\u0633\u0628 \u0623\u0633\u0628\u0648\u0639\u0627\u064b \u0645\u062c\u0627\u0646\u064a\u0627\u064b</button></div>';\n}\nasync function refreshCard(){\n var card=document.getElementById('edSubCard');if(!card)return;\n var st=sess()?await getStatus(false):null;\n card.outerHTML=cardHtml(st);bindCard();addPlans(st);\n}\nfunction bindCard(){var b=document.getElementById('edInviteBtn');if(b)b.addEventListener('click',openInvites);var r=document.getElementById('edRetryBtn');if(r)r.addEventListener('click',function(){statusCache=null;refreshCard();});}\nfunction injectCard(){\n if(document.getElementById('edSubCard'))return;\n var page=document.querySelector('.dsPage');if(!page)return;\n if(!page.querySelector('[data-act^=\"theme:\"]'))return; /* profile page only */\n var head=page.querySelector('.dsh');if(!head)return;\n var div=document.createElement('div');div.innerHTML=cardHtml(statusCache);\n head.parentNode.insertBefore(div.firstChild,head.nextSibling);bindCard();addPlans(statusCache);\n if(sess())refreshCard();\n}\nfunction manualHtml(st){\n var rc=st.referral_claim||null;\n if(rc&&rc.status==='rewarded')return '<p style=\"margin-top:14px\">\u2705 \u0633\u0628\u0642 \u062a\u0641\u0639\u064a\u0644 \u062f\u0639\u0648\u0629 \u0635\u062f\u064a\u0642 \u0639\u0644\u0649 \u062d\u0633\u0627\u0628\u0643 \u0648\u062d\u0635\u0644\u062a \u0639\u0644\u0649 \u0627\u0644\u0645\u0643\u0627\u0641\u0623\u0629.</p>';\n if(st.can_claim_referral===false)return '<p style=\"margin-top:14px\">\u274c '+esc(reasonText(rc&&rc.reason))+'</p>';\n return '<div style=\"margin-top:16px\"><h3>\u0639\u0646\u062f\u0643 \u0643\u0648\u062f \u062f\u0639\u0648\u0629 \u0635\u062f\u064a\u0642\u061f</h3>'+\n '<p>\u0625\u0630\u0627 \u0633\u062c\u0651\u0644\u062a \u0628\u0640 Google \u0623\u0648 \u0627\u0644\u0628\u0631\u064a\u062f \u0648\u0644\u0645 \u062a\u064f\u0641\u0639\u0651\u0644 \u0627\u0644\u062f\u0639\u0648\u0629\u060c \u0623\u062f\u062e\u0644 \u0643\u0648\u062f \u0635\u062f\u064a\u0642\u0643 \u0647\u0646\u0627 \u0644\u062a\u062d\u0635\u0644 \u0623\u0646\u062a \u0648\u0647\u0648 \u0639\u0644\u0649 7 \u0623\u064a\u0627\u0645 \u0627\u062d\u062a\u0631\u0627\u0641\u064a\u0629.</p>'+\n '<div style=\"display:flex;gap:8px;flex-wrap:wrap\"><input id=\"edManualRef\" type=\"text\" dir=\"ltr\" placeholder=\"EDXXXXXXXX\" autocomplete=\"off\" autocapitalize=\"characters\" maxlength=\"32\" value=\"'+esc(ls(REF_KEY)||'')+'\" style=\"flex:1;min-width:160px;padding:10px;border-radius:10px\">'+\n '<button type=\"button\" class=\"dsbtn\" id=\"edManualClaim\">\u062a\u0641\u0639\u064a\u0644 \u0627\u0644\u0643\u0648\u062f</button></div>'+\n '<p id=\"edManualMsg\" style=\"margin:8px 0\"></p></div>';}\nasync function openInvites(){\n var old=document.getElementById('edInviteOv');if(old)old.remove();\n var ov=document.createElement('div');ov.id='edInviteOv';\n ov.setAttribute('style','position:fixed;inset:0;z-index:100002;background:rgba(0,0,0,.55);overflow:auto;padding:16px');\n ov.innerHTML='<div class=\"card\" style=\"max-width:560px;margin:24px auto;background:var(--paper,#fff);color:var(--ink,#111);border-radius:16px;padding:18px\">'+\n  '<h2 style=\"margin-top:0\">\u0627\u062f\u0639\u064f \u0635\u062f\u064a\u0642\u0627\u064b \u0648\u0627\u0643\u0633\u0628 \u0623\u0633\u0628\u0648\u0639\u0627\u064b \u0645\u062c\u0627\u0646\u064a\u0627\u064b \ud83c\udf81</h2><div id=\"edInviteBody\">\u062c\u0627\u0631\u064d \u0627\u0644\u062a\u062d\u0645\u064a\u0644\u2026</div>'+\n  '<button type=\"button\" class=\"dsbtn\" id=\"edInviteClose\" style=\"margin-top:14px\">\u0625\u063a\u0644\u0627\u0642</button></div>';\n document.body.appendChild(ov);\n ov.querySelector('#edInviteClose').addEventListener('click',function(){ov.remove();});\n ov.addEventListener('click',function(e){if(e.target===ov)ov.remove();});\n var body=ov.querySelector('#edInviteBody');\n if(!sess()){body.innerHTML='<p>\u0633\u062c\u0651\u0644 \u0627\u0644\u062f\u062e\u0648\u0644 \u0623\u0648\u0644\u0627\u064b \u0644\u064a\u0638\u0647\u0631 \u0643\u0648\u062f \u062f\u0639\u0648\u062a\u0643.</p>';return;}\n if(ls(REF_KEY))await tryClaim();\n var st=await getStatus(true);\n if(!st){body.innerHTML='<p>\u062e\u062f\u0645\u0629 \u0627\u0644\u062f\u0639\u0648\u0627\u062a \u063a\u064a\u0631 \u0645\u0641\u0639\u0651\u0644\u0629 \u0628\u0639\u062f \u0639\u0644\u0649 \u0627\u0644\u062e\u0627\u062f\u0645. \u062d\u0627\u0648\u0644 \u0644\u0627\u062d\u0642\u0627\u064b.</p>';return;}\n var code=(st.profile&&st.profile.referral_code)||'',link=inviteLink(code);\n var refs=st.referrals||[],ok=refs.filter(function(r){return r.status==='rewarded';}).length;\n var pend=refs.filter(function(r){return r.status==='pending';}).length;\n var rej=refs.filter(function(r){return r.status==='rejected';}).length;\n var days=(st.claims||[]).reduce(function(a,c){return a+(c.days||0);},0);\n var sub=st.subscription||{};\n var hist=refs.length?refs.map(function(r){\n   var t=r.status==='rewarded'?'\u2705 \u0646\u0627\u062c\u062d\u0629':r.status==='rejected'?'\u274c \u0645\u0631\u0641\u0648\u0636\u0629':'\u23f3 \u0642\u064a\u062f \u0627\u0644\u0627\u0646\u062a\u0638\u0627\u0631';\n   return '<li>'+t+' \u2014 '+esc(fmtDate(r.created_at))+'</li>';}).join(''):'<li>\u0644\u0627 \u062f\u0639\u0648\u0627\u062a \u0628\u0639\u062f</li>';\n body.innerHTML=\n  '<p>\u0643\u0644 \u0635\u062f\u064a\u0642 \u064a\u0633\u062c\u0651\u0644 \u0628\u0643\u0648\u062f\u0643 \u0648\u064a\u0624\u0643\u062f \u0628\u0631\u064a\u062f\u0647 \u064a\u062d\u0635\u0644 \u0639\u0644\u0649 <b>7 \u0623\u064a\u0627\u0645 \u0627\u062d\u062a\u0631\u0627\u0641\u064a\u0629</b>\u060c \u0648\u062a\u062d\u0635\u0644 \u0623\u0646\u062a \u0639\u0644\u0649 <b>7 \u0623\u064a\u0627\u0645</b> \u0625\u0636\u0627\u0641\u064a\u0629 \u062a\u062a\u0631\u0627\u0643\u0645 \u0641\u0648\u0642 \u0627\u0634\u062a\u0631\u0627\u0643\u0643.</p>'+\n  '<p>\u0643\u0648\u062f \u062f\u0639\u0648\u062a\u0643: <b dir=\"ltr\" style=\"font-size:20px\">'+esc(code)+'</b></p>'+\n  '<p dir=\"ltr\" style=\"word-break:break-all\">'+esc(link)+'</p>'+\n  '<div style=\"display:flex;gap:8px;flex-wrap:wrap\">'+\n  '<button type=\"button\" class=\"dsbtn\" id=\"edCopyCode\">\u0646\u0633\u062e \u0627\u0644\u0643\u0648\u062f</button>'+\n  '<button type=\"button\" class=\"dsbtn\" id=\"edCopyLink\">\u0646\u0633\u062e \u0627\u0644\u0631\u0627\u0628\u0637</button>'+\n  '<a class=\"dsbtn\" target=\"_blank\" rel=\"noopener\" href=\"https://wa.me/?text='+encodeURIComponent('\u062a\u0639\u0644\u0651\u0645 \u0627\u0644\u0625\u0646\u062c\u0644\u064a\u0632\u064a\u0629 \u0645\u062c\u0627\u0646\u0627\u064b \u0645\u0639 \u062a\u0637\u0628\u064a\u0642 \u062f\u0628\u0644\u0648\u0645 \u0627\u0644\u0625\u0646\u062c\u0644\u064a\u0632\u064a \ud83d\udcda \u0633\u062c\u0651\u0644 \u0645\u0646 \u0631\u0627\u0628\u0637\u064a \u0648\u0627\u062d\u0635\u0644 \u0639\u0644\u0649 \u0623\u0633\u0628\u0648\u0639 \u0627\u062d\u062a\u0631\u0627\u0641\u064a \u0645\u062c\u0627\u0646\u064a: '+link)+'\">\u0645\u0634\u0627\u0631\u0643\u0629 \u0648\u0627\u062a\u0633\u0627\u0628</a></div>'+\n  '<p style=\"margin-top:14px\">\u062e\u0637\u062a\u0643: <b>'+(sub.is_pro?'\u0627\u062d\u062a\u0631\u0627\u0641\u064a\u0629 \u2b50':'\u0645\u062c\u0627\u0646\u064a\u0629')+'</b>'+\n  (sub.current_period_end?' \u2014 \u062a\u0646\u062a\u0647\u064a '+esc(fmtDate(sub.current_period_end)):'')+\n  '<br>\u062f\u0639\u0648\u0627\u062a \u0646\u0627\u062c\u062d\u0629: '+ok+' \u00b7 \u0642\u064a\u062f \u0627\u0644\u0627\u0646\u062a\u0638\u0627\u0631: '+pend+' \u00b7 \u0645\u0631\u0641\u0648\u0636\u0629: '+rej+\n  '<br>\u0625\u062c\u0645\u0627\u0644\u064a \u0627\u0644\u0623\u064a\u0627\u0645 \u0627\u0644\u0645\u062c\u0627\u0646\u064a\u0629 \u0627\u0644\u0645\u0643\u062a\u0633\u0628\u0629: '+days+' \u064a\u0648\u0645\u0627\u064b'+\n  '<br>\u0627\u0644\u0645\u062f\u0631\u0633 \u0627\u0644\u0630\u0643\u064a \u0627\u0644\u064a\u0648\u0645: '+(st.ai_used_today||0)+' / '+(st.ai_daily_limit||10)+' \u0631\u0633\u0627\u0644\u0629</p>'+\n  plansHtml(!!sub.is_pro,true)+manualHtml(st)+\n  '<h3>\u0633\u062c\u0644 \u0627\u0644\u062f\u0639\u0648\u0627\u062a</h3><ul>'+hist+'</ul>';\n function copy(txt,msg){try{navigator.clipboard.writeText(txt).then(function(){toast2(msg);});}catch(e){toast2(txt);}}\n body.querySelector('#edCopyCode').addEventListener('click',function(){copy(code,'\u062a\u0645 \u0646\u0633\u062e \u0627\u0644\u0643\u0648\u062f \u2705');});\n body.querySelector('#edCopyLink').addEventListener('click',function(){copy(link,'\u062a\u0645 \u0646\u0633\u062e \u0627\u0644\u0631\u0627\u0628\u0637 \u2705');});\n var mb=body.querySelector('#edManualClaim');\n if(mb)mb.addEventListener('click',async function(){\n  var inp=body.querySelector('#edManualRef'),msg=body.querySelector('#edManualMsg');\n  var code=(inp.value||'').trim().toUpperCase();\n  if(!code){msg.textContent='\u0623\u062f\u062e\u0644 \u0643\u0648\u062f \u0627\u0644\u062f\u0639\u0648\u0629 \u0623\u0648\u0644\u0627\u064b.';return;}\n  mb.disabled=true;msg.textContent='\u062c\u0627\u0631\u064d \u0627\u0644\u062a\u0641\u0639\u064a\u0644\u2026';\n  var j=await claimCode(code,true);\n  if(j&&j.status==='rewarded'){msg.textContent='\ud83c\udf89 \u062a\u0645 \u0627\u0644\u062a\u0641\u0639\u064a\u0644! \u062d\u0635\u0644\u062a \u0623\u0646\u062a \u0648\u0635\u062f\u064a\u0642\u0643 \u0639\u0644\u0649 7 \u0623\u064a\u0627\u0645 \u0627\u062d\u062a\u0631\u0627\u0641\u064a\u0629.';statusCache=null;setTimeout(openInvites,1200);}\n  else if(j){msg.textContent=(j.status==='pending'?'\u23f3 ':'\u274c ')+reasonText(j.reason);mb.disabled=false;}\n  else{msg.textContent='\u274c \u062a\u0639\u0630\u0651\u0631 \u0627\u0644\u0627\u062a\u0635\u0627\u0644 \u0628\u0627\u0644\u062e\u062f\u0645\u0629. \u062d\u0627\u0648\u0644 \u0645\u0631\u0629 \u0623\u062e\u0631\u0649.';mb.disabled=false;}\n });\n}\nwindow.__edSubscriptions={openInvites:openInvites,getStatus:getStatus,tryClaim:tryClaim};\nfunction init(){injectSignupField();injectCard();tryClaim();\n var lastSess=!!sess(),ticks=0;\n setInterval(function(){ticks++;injectSignupField();injectCard();\n  if(sess()&&ls(REF_KEY)&&ticks%10===0)tryClaim();\n  var now=!!sess();if(now&&!lastSess){statusCache=null;tryClaim();refreshCard();}lastSess=now;},1500);\n}\nif(document.readyState==='loading')document.addEventListener('DOMContentLoaded',init);else init();\n})();\n</script>\n";
if (!html.includes('english-diploma-subscriptions')) {
  if (!html.includes('</body>')) throw new Error('Required source not found: </body> for subscriptions UI');
  html = html.replace('</body>', edSubUi + '</body>');
}

fs.writeFileSync(file, html, 'utf8');
console.log('Applied audio clip fallback, first-tap microphone permission flow, native TTS bridge, icon links, and Google auth return.');
