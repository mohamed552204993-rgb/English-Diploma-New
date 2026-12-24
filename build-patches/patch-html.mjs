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


// Certificate fix: preview before download, PNG + PDF download, and correct
// Arabic shaping. Root cause of broken Arabic: canvas font stack put Inter
// (no Arabic glyphs) first, so Arabic fell back per-letter disconnected.
// Arabic font first + explicit rtl direction + RLI isolate for the name.
function certReplace(anchor, replacement, label) {
  if (!html.includes(anchor)) throw new Error('Certificate source not found: ' + label);
  html = html.replace(anchor, replacement);
}
certReplace(
  `var ar=D().lang()==='ar',F="'Inter','IBM Plex Sans Arabic',system-ui,sans-serif"`,
  `var ar=D().lang()==='ar',F="'IBM Plex Sans Arabic','Inter',system-ui,sans-serif"`,
  'font stack');
certReplace(
  `var n=c.name,fs=110;while(x.measureText(n).width>W-420&&fs>50){fs-=6;x.font='700 '+fs+'px '+F;}
      x.fillText(n,W/2,820);`,
  `var n=c.name,fs=110,arabicName=/[\\u0600-\\u06FF]/.test(n);
      x.direction=arabicName?'rtl':'ltr';
      var dn=arabicName?'\\u2067'+n+'\\u2069':n;
      while(x.measureText(dn).width>W-420&&fs>50){fs-=6;x.font='700 '+fs+'px '+F;}
      x.fillText(dn,W/2,820);x.direction=ar?'rtl':'ltr';`,
  'name shaping');
certReplace(
  `(ok?'<button type="button" class="dsbtn" data-c="'+lv+'">'+ic('download')+T('تنزيل','Download')+'</button>':'')`,
  `(ok?'<button type="button" class="dsbtn" data-c="'+lv+'">'+ic('award')+T('معاينة الشهادة','Preview certificate')+'</button>':'')`,
  'preview button');
certReplace(
  `  draw(lv,c).then(function(canvas){
    canvas.toBlob(function(blob){
      var a=document.createElement('a');a.href=URL.createObjectURL(blob);a.download='English-Diploma-'+lv+'-certificate.png';document.body.appendChild(a);a.click();
      setTimeout(function(){URL.revokeObjectURL(a.href);a.remove();},800);
      try{toast(T('تم تنزيل الشهادة','Certificate downloaded'));}catch(_){}
    },'image/png');
  });`,
  `  draw(lv,c).then(function(canvas){previewCert(lv,canvas);});`,
  'issue preview');
certReplace(
  `/* certificate artwork drawn on a canvas (2000 x 1414, A4 landscape ratio) */`,
  `function certDownload(blob,filename){
  var a=document.createElement('a');a.href=URL.createObjectURL(blob);a.download=filename;
  document.body.appendChild(a);a.click();
  setTimeout(function(){URL.revokeObjectURL(a.href);a.remove();},800);
  try{toast(T('تم تنزيل الشهادة','Certificate downloaded'));}catch(_){}
}
function certPdf(canvas){
  return new Promise(function(res){
    canvas.toBlob(function(jpeg){
      jpeg.arrayBuffer().then(function(buf){
        var img=new Uint8Array(buf),enc=new TextEncoder(),parts=[],offsets=[],len=0;
        function push(p){parts.push(p);len+=p.length;}
        function obj(n,body){offsets[n]=len;push(enc.encode(n+' 0 obj\\n'+body+'\\nendobj\\n'));}
        push(enc.encode('%PDF-1.4\\n'));
        obj(1,'<< /Type /Catalog /Pages 2 0 R >>');
        obj(2,'<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
        obj(3,'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 841.89 595.28] /Resources << /XObject << /Im1 4 0 R >> >> /Contents 5 0 R >>');
        offsets[4]=len;
        push(enc.encode('4 0 obj\\n<< /Type /XObject /Subtype /Image /Width '+canvas.width+' /Height '+canvas.height+' /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length '+img.length+' >>\\nstream\\n'));
        push(img);push(enc.encode('\\nendstream\\nendobj\\n'));
        var stream='q 841.89 0 0 595.28 0 0 cm /Im1 Do Q';
        obj(5,'<< /Length '+stream.length+' >>\\nstream\\n'+stream+'\\nendstream');
        var xref=len;
        var tail='xref\\n0 6\\n0000000000 65535 f \\n';
        for(var i=1;i<=5;i++)tail+=String(offsets[i]).padStart(10,'0')+' 00000 n \\n';
        tail+='trailer\\n<< /Size 6 /Root 1 0 R >>\\nstartxref\\n'+xref+'\\n%%EOF';
        push(enc.encode(tail));
        res(new Blob(parts,{type:'application/pdf'}));
      });
    },'image/jpeg',0.92);
  });
}
function previewCert(lv,canvas,cert){
  var old=document.getElementById('edCertOv');if(old)old.remove();
  var ov=document.createElement('div');ov.id='edCertOv';
  ov.setAttribute('style','position:fixed;inset:0;z-index:100003;background:rgba(0,0,0,.65);overflow:auto;padding:14px');
  ov.innerHTML='<div style="max-width:720px;margin:18px auto;background:var(--paper,#fff);color:var(--ink,#111);border-radius:16px;padding:16px">'+
    '<h2 style="margin:0 0 10px">'+T('شهادتك','Your certificate')+' — '+esc(lv)+'</h2>'+
    '<img alt="'+T('معاينة الشهادة','Certificate preview')+'" style="width:100%;height:auto;border-radius:10px;border:1px solid rgba(128,128,128,.35)">'+
    '<div style="display:flex;gap:8px;flex-wrap:wrap;margin-top:14px">'+
    '<button type="button" class="dsbtn" id="edCertPng">'+T('تنزيل PNG','Download PNG')+'</button>'+
    '<button type="button" class="dsbtn" id="edCertPdf">'+T('تنزيل PDF','Download PDF')+'</button>'+
    '<button type="button" class="dsbtn" id="edCertShare">'+T('مشاركة','Share')+'</button>'+
    '<button type="button" class="dsbtn" id="edCertAr">'+T('النسخة العربية','Arabic version')+'</button>'+
    '<button type="button" class="dsbtn" id="edCertClose">'+T('إغلاق','Close')+'</button></div></div>';
  ov.querySelector('img').src=canvas.toDataURL('image/png');
  document.body.appendChild(ov);
  ov.querySelector('#edCertClose').addEventListener('click',function(){ov.remove();});
  ov.addEventListener('click',function(e){if(e.target===ov)ov.remove();});
  ov.querySelector('#edCertPng').addEventListener('click',function(){
    canvas.toBlob(function(b){certDownload(b,'English-Diploma-'+lv+'-certificate.png');},'image/png');});
  ov.querySelector('#edCertPdf').addEventListener('click',function(){
    certPdf(canvas).then(function(b){certDownload(b,'English-Diploma-'+lv+'-certificate.pdf');});});
  ov.querySelector('#edCertShare').addEventListener('click',function(){
    canvas.toBlob(function(b){
      var f=new File([b],'English-Diploma-'+lv+'-certificate.png',{type:'image/png'});
      if(navigator.canShare&&navigator.canShare({files:[f]}))navigator.share({files:[f],title:'English Diploma Certificate'});
      else certDownload(b,'English-Diploma-'+lv+'-certificate.png');
    },'image/png');});
  var arBtn=ov.querySelector('#edCertAr'),showingAr=false;
  arBtn.addEventListener('click',function(){
    if(!cert)return;showingAr=!showingAr;
    draw(lv,cert,showingAr?'ar':'en').then(function(cv2){
      canvas=cv2;ov.querySelector('img').src=cv2.toDataURL('image/png');
      arBtn.textContent=showingAr?T('النسخة الإنجليزية','English version'):T('النسخة العربية','Arabic version');});});
}
/* certificate artwork drawn on a canvas (2000 x 1414, A4 landscape ratio) */`,
  'preview/pdf helpers');


const CERT_MODULE=`/* QR encoder: qrcode-generator 1.4.4 (MIT, Kazuhiko Arase), embedded for offline use */
/**
 * Minified by jsDelivr using Terser v5.37.0.
 * Original file: /npm/qrcode-generator@1.4.4/qrcode.js
 *
 * Do NOT use SRI with dynamically generated files! More information: https://www.jsdelivr.com/using-sri-with-dynamic-files
 */
var qrcode=function(){var t=function(t,r){var e=t,n=g[r],o=null,i=0,a=null,u=[],f={},c=function(t,r){o=function(t){for(var r=new Array(t),e=0;e<t;e+=1){r[e]=new Array(t);for(var n=0;n<t;n+=1)r[e][n]=null}return r}(i=4*e+17),l(0,0),l(i-7,0),l(0,i-7),s(),h(),d(t,r),e>=7&&v(t),null==a&&(a=p(e,n,u)),w(a,r)},l=function(t,r){for(var e=-1;e<=7;e+=1)if(!(t+e<=-1||i<=t+e))for(var n=-1;n<=7;n+=1)r+n<=-1||i<=r+n||(o[t+e][r+n]=0<=e&&e<=6&&(0==n||6==n)||0<=n&&n<=6&&(0==e||6==e)||2<=e&&e<=4&&2<=n&&n<=4)},h=function(){for(var t=8;t<i-8;t+=1)null==o[t][6]&&(o[t][6]=t%2==0);for(var r=8;r<i-8;r+=1)null==o[6][r]&&(o[6][r]=r%2==0)},s=function(){for(var t=B.getPatternPosition(e),r=0;r<t.length;r+=1)for(var n=0;n<t.length;n+=1){var i=t[r],a=t[n];if(null==o[i][a])for(var u=-2;u<=2;u+=1)for(var f=-2;f<=2;f+=1)o[i+u][a+f]=-2==u||2==u||-2==f||2==f||0==u&&0==f}},v=function(t){for(var r=B.getBCHTypeNumber(e),n=0;n<18;n+=1){var a=!t&&1==(r>>n&1);o[Math.floor(n/3)][n%3+i-8-3]=a}for(n=0;n<18;n+=1){a=!t&&1==(r>>n&1);o[n%3+i-8-3][Math.floor(n/3)]=a}},d=function(t,r){for(var e=n<<3|r,a=B.getBCHTypeInfo(e),u=0;u<15;u+=1){var f=!t&&1==(a>>u&1);u<6?o[u][8]=f:u<8?o[u+1][8]=f:o[i-15+u][8]=f}for(u=0;u<15;u+=1){f=!t&&1==(a>>u&1);u<8?o[8][i-u-1]=f:u<9?o[8][15-u-1+1]=f:o[8][15-u-1]=f}o[i-8][8]=!t},w=function(t,r){for(var e=-1,n=i-1,a=7,u=0,f=B.getMaskFunction(r),c=i-1;c>0;c-=2)for(6==c&&(c-=1);;){for(var g=0;g<2;g+=1)if(null==o[n][c-g]){var l=!1;u<t.length&&(l=1==(t[u]>>>a&1)),f(n,c-g)&&(l=!l),o[n][c-g]=l,-1==(a-=1)&&(u+=1,a=7)}if((n+=e)<0||i<=n){n-=e,e=-e;break}}},p=function(t,r,e){for(var n=A.getRSBlocks(t,r),o=b(),i=0;i<e.length;i+=1){var a=e[i];o.put(a.getMode(),4),o.put(a.getLength(),B.getLengthInBits(a.getMode(),t)),a.write(o)}var u=0;for(i=0;i<n.length;i+=1)u+=n[i].dataCount;if(o.getLengthInBits()>8*u)throw"code length overflow. ("+o.getLengthInBits()+">"+8*u+")";for(o.getLengthInBits()+4<=8*u&&o.put(0,4);o.getLengthInBits()%8!=0;)o.putBit(!1);for(;!(o.getLengthInBits()>=8*u||(o.put(236,8),o.getLengthInBits()>=8*u));)o.put(17,8);return function(t,r){for(var e=0,n=0,o=0,i=new Array(r.length),a=new Array(r.length),u=0;u<r.length;u+=1){var f=r[u].dataCount,c=r[u].totalCount-f;n=Math.max(n,f),o=Math.max(o,c),i[u]=new Array(f);for(var g=0;g<i[u].length;g+=1)i[u][g]=255&t.getBuffer()[g+e];e+=f;var l=B.getErrorCorrectPolynomial(c),h=k(i[u],l.getLength()-1).mod(l);for(a[u]=new Array(l.getLength()-1),g=0;g<a[u].length;g+=1){var s=g+h.getLength()-a[u].length;a[u][g]=s>=0?h.getAt(s):0}}var v=0;for(g=0;g<r.length;g+=1)v+=r[g].totalCount;var d=new Array(v),w=0;for(g=0;g<n;g+=1)for(u=0;u<r.length;u+=1)g<i[u].length&&(d[w]=i[u][g],w+=1);for(g=0;g<o;g+=1)for(u=0;u<r.length;u+=1)g<a[u].length&&(d[w]=a[u][g],w+=1);return d}(o,n)};f.addData=function(t,r){var e=null;switch(r=r||"Byte"){case"Numeric":e=M(t);break;case"Alphanumeric":e=x(t);break;case"Byte":e=m(t);break;case"Kanji":e=L(t);break;default:throw"mode:"+r}u.push(e),a=null},f.isDark=function(t,r){if(t<0||i<=t||r<0||i<=r)throw t+","+r;return o[t][r]},f.getModuleCount=function(){return i},f.make=function(){if(e<1){for(var t=1;t<40;t++){for(var r=A.getRSBlocks(t,n),o=b(),i=0;i<u.length;i++){var a=u[i];o.put(a.getMode(),4),o.put(a.getLength(),B.getLengthInBits(a.getMode(),t)),a.write(o)}var g=0;for(i=0;i<r.length;i++)g+=r[i].dataCount;if(o.getLengthInBits()<=8*g)break}e=t}c(!1,function(){for(var t=0,r=0,e=0;e<8;e+=1){c(!0,e);var n=B.getLostPoint(f);(0==e||t>n)&&(t=n,r=e)}return r}())},f.createTableTag=function(t,r){t=t||2;var e="";e+='<table style="',e+=" border-width: 0px; border-style: none;",e+=" border-collapse: collapse;",e+=" padding: 0px; margin: "+(r=void 0===r?4*t:r)+"px;",e+='">',e+="<tbody>";for(var n=0;n<f.getModuleCount();n+=1){e+="<tr>";for(var o=0;o<f.getModuleCount();o+=1)e+='<td style="',e+=" border-width: 0px; border-style: none;",e+=" border-collapse: collapse;",e+=" padding: 0px; margin: 0px;",e+=" width: "+t+"px;",e+=" height: "+t+"px;",e+=" background-color: ",e+=f.isDark(n,o)?"#000000":"#ffffff",e+=";",e+='"/>';e+="</tr>"}return e+="</tbody>",e+="</table>"},f.createSvgTag=function(t,r,e,n){var o={};"object"==typeof arguments[0]&&(t=(o=arguments[0]).cellSize,r=o.margin,e=o.alt,n=o.title),t=t||2,r=void 0===r?4*t:r,(e="string"==typeof e?{text:e}:e||{}).text=e.text||null,e.id=e.text?e.id||"qrcode-description":null,(n="string"==typeof n?{text:n}:n||{}).text=n.text||null,n.id=n.text?n.id||"qrcode-title":null;var i,a,u,c,g=f.getModuleCount()*t+2*r,l="";for(c="l"+t+",0 0,"+t+" -"+t+",0 0,-"+t+"z ",l+='<svg version="1.1" xmlns="http://www.w3.org/2000/svg"',l+=o.scalable?"":' width="'+g+'px" height="'+g+'px"',l+=' viewBox="0 0 '+g+" "+g+'" ',l+=' preserveAspectRatio="xMinYMin meet"',l+=n.text||e.text?' role="img" aria-labelledby="'+y([n.id,e.id].join(" ").trim())+'"':"",l+=">",l+=n.text?'<title id="'+y(n.id)+'">'+y(n.text)+"</title>":"",l+=e.text?'<description id="'+y(e.id)+'">'+y(e.text)+"</description>":"",l+='<rect width="100%" height="100%" fill="white" cx="0" cy="0"/>',l+='<path d="',a=0;a<f.getModuleCount();a+=1)for(u=a*t+r,i=0;i<f.getModuleCount();i+=1)f.isDark(a,i)&&(l+="M"+(i*t+r)+","+u+c);return l+='" stroke="transparent" fill="black"/>',l+="</svg>"},f.createDataURL=function(t,r){t=t||2,r=void 0===r?4*t:r;var e=f.getModuleCount()*t+2*r,n=r,o=e-r;return I(e,e,(function(r,e){if(n<=r&&r<o&&n<=e&&e<o){var i=Math.floor((r-n)/t),a=Math.floor((e-n)/t);return f.isDark(a,i)?0:1}return 1}))},f.createImgTag=function(t,r,e){t=t||2,r=void 0===r?4*t:r;var n=f.getModuleCount()*t+2*r,o="";return o+="<img",o+=' src="',o+=f.createDataURL(t,r),o+='"',o+=' width="',o+=n,o+='"',o+=' height="',o+=n,o+='"',e&&(o+=' alt="',o+=y(e),o+='"'),o+="/>"};var y=function(t){for(var r="",e=0;e<t.length;e+=1){var n=t.charAt(e);switch(n){case"<":r+="&lt;";break;case">":r+="&gt;";break;case"&":r+="&amp;";break;case'"':r+="&quot;";break;default:r+=n}}return r};return f.createASCII=function(t,r){if((t=t||1)<2)return function(t){t=void 0===t?2:t;var r,e,n,o,i,a=1*f.getModuleCount()+2*t,u=t,c=a-t,g={"██":"█","█ ":"▀"," █":"▄","  ":" "},l={"██":"▀","█ ":"▀"," █":" ","  ":" "},h="";for(r=0;r<a;r+=2){for(n=Math.floor((r-u)/1),o=Math.floor((r+1-u)/1),e=0;e<a;e+=1)i="█",u<=e&&e<c&&u<=r&&r<c&&f.isDark(n,Math.floor((e-u)/1))&&(i=" "),u<=e&&e<c&&u<=r+1&&r+1<c&&f.isDark(o,Math.floor((e-u)/1))?i+=" ":i+="█",h+=t<1&&r+1>=c?l[i]:g[i];h+="\\n"}return a%2&&t>0?h.substring(0,h.length-a-1)+Array(a+1).join("▀"):h.substring(0,h.length-1)}(r);t-=1,r=void 0===r?2*t:r;var e,n,o,i,a=f.getModuleCount()*t+2*r,u=r,c=a-r,g=Array(t+1).join("██"),l=Array(t+1).join("  "),h="",s="";for(e=0;e<a;e+=1){for(o=Math.floor((e-u)/t),s="",n=0;n<a;n+=1)i=1,u<=n&&n<c&&u<=e&&e<c&&f.isDark(o,Math.floor((n-u)/t))&&(i=0),s+=i?g:l;for(o=0;o<t;o+=1)h+=s+"\\n"}return h.substring(0,h.length-1)},f.renderTo2dContext=function(t,r){r=r||2;for(var e=f.getModuleCount(),n=0;n<e;n++)for(var o=0;o<e;o++)t.fillStyle=f.isDark(n,o)?"black":"white",t.fillRect(n*r,o*r,r,r)},f};t.stringToBytes=(t.stringToBytesFuncs={default:function(t){for(var r=[],e=0;e<t.length;e+=1){var n=t.charCodeAt(e);r.push(255&n)}return r}}).default,t.createStringToBytes=function(t,r){var e=function(){for(var e=S(t),n=function(){var t=e.read();if(-1==t)throw"eof";return t},o=0,i={};;){var a=e.read();if(-1==a)break;var u=n(),f=n()<<8|n();i[String.fromCharCode(a<<8|u)]=f,o+=1}if(o!=r)throw o+" != "+r;return i}(),n="?".charCodeAt(0);return function(t){for(var r=[],o=0;o<t.length;o+=1){var i=t.charCodeAt(o);if(i<128)r.push(i);else{var a=e[t.charAt(o)];"number"==typeof a?(255&a)==a?r.push(a):(r.push(a>>>8),r.push(255&a)):r.push(n)}}return r}};var r,e,n,o,i,a=1,u=2,f=4,c=8,g={L:1,M:0,Q:3,H:2},l=0,h=1,s=2,v=3,d=4,w=5,p=6,y=7,B=(r=[[],[6,18],[6,22],[6,26],[6,30],[6,34],[6,22,38],[6,24,42],[6,26,46],[6,28,50],[6,30,54],[6,32,58],[6,34,62],[6,26,46,66],[6,26,48,70],[6,26,50,74],[6,30,54,78],[6,30,56,82],[6,30,58,86],[6,34,62,90],[6,28,50,72,94],[6,26,50,74,98],[6,30,54,78,102],[6,28,54,80,106],[6,32,58,84,110],[6,30,58,86,114],[6,34,62,90,118],[6,26,50,74,98,122],[6,30,54,78,102,126],[6,26,52,78,104,130],[6,30,56,82,108,134],[6,34,60,86,112,138],[6,30,58,86,114,142],[6,34,62,90,118,146],[6,30,54,78,102,126,150],[6,24,50,76,102,128,154],[6,28,54,80,106,132,158],[6,32,58,84,110,136,162],[6,26,54,82,110,138,166],[6,30,58,86,114,142,170]],e=1335,n=7973,i=function(t){for(var r=0;0!=t;)r+=1,t>>>=1;return r},(o={}).getBCHTypeInfo=function(t){for(var r=t<<10;i(r)-i(e)>=0;)r^=e<<i(r)-i(e);return 21522^(t<<10|r)},o.getBCHTypeNumber=function(t){for(var r=t<<12;i(r)-i(n)>=0;)r^=n<<i(r)-i(n);return t<<12|r},o.getPatternPosition=function(t){return r[t-1]},o.getMaskFunction=function(t){switch(t){case l:return function(t,r){return(t+r)%2==0};case h:return function(t,r){return t%2==0};case s:return function(t,r){return r%3==0};case v:return function(t,r){return(t+r)%3==0};case d:return function(t,r){return(Math.floor(t/2)+Math.floor(r/3))%2==0};case w:return function(t,r){return t*r%2+t*r%3==0};case p:return function(t,r){return(t*r%2+t*r%3)%2==0};case y:return function(t,r){return(t*r%3+(t+r)%2)%2==0};default:throw"bad maskPattern:"+t}},o.getErrorCorrectPolynomial=function(t){for(var r=k([1],0),e=0;e<t;e+=1)r=r.multiply(k([1,C.gexp(e)],0));return r},o.getLengthInBits=function(t,r){if(1<=r&&r<10)switch(t){case a:return 10;case u:return 9;case f:case c:return 8;default:throw"mode:"+t}else if(r<27)switch(t){case a:return 12;case u:return 11;case f:return 16;case c:return 10;default:throw"mode:"+t}else{if(!(r<41))throw"type:"+r;switch(t){case a:return 14;case u:return 13;case f:return 16;case c:return 12;default:throw"mode:"+t}}},o.getLostPoint=function(t){for(var r=t.getModuleCount(),e=0,n=0;n<r;n+=1)for(var o=0;o<r;o+=1){for(var i=0,a=t.isDark(n,o),u=-1;u<=1;u+=1)if(!(n+u<0||r<=n+u))for(var f=-1;f<=1;f+=1)o+f<0||r<=o+f||0==u&&0==f||a==t.isDark(n+u,o+f)&&(i+=1);i>5&&(e+=3+i-5)}for(n=0;n<r-1;n+=1)for(o=0;o<r-1;o+=1){var c=0;t.isDark(n,o)&&(c+=1),t.isDark(n+1,o)&&(c+=1),t.isDark(n,o+1)&&(c+=1),t.isDark(n+1,o+1)&&(c+=1),0!=c&&4!=c||(e+=3)}for(n=0;n<r;n+=1)for(o=0;o<r-6;o+=1)t.isDark(n,o)&&!t.isDark(n,o+1)&&t.isDark(n,o+2)&&t.isDark(n,o+3)&&t.isDark(n,o+4)&&!t.isDark(n,o+5)&&t.isDark(n,o+6)&&(e+=40);for(o=0;o<r;o+=1)for(n=0;n<r-6;n+=1)t.isDark(n,o)&&!t.isDark(n+1,o)&&t.isDark(n+2,o)&&t.isDark(n+3,o)&&t.isDark(n+4,o)&&!t.isDark(n+5,o)&&t.isDark(n+6,o)&&(e+=40);var g=0;for(o=0;o<r;o+=1)for(n=0;n<r;n+=1)t.isDark(n,o)&&(g+=1);return e+=Math.abs(100*g/r/r-50)/5*10},o),C=function(){for(var t=new Array(256),r=new Array(256),e=0;e<8;e+=1)t[e]=1<<e;for(e=8;e<256;e+=1)t[e]=t[e-4]^t[e-5]^t[e-6]^t[e-8];for(e=0;e<255;e+=1)r[t[e]]=e;var n={glog:function(t){if(t<1)throw"glog("+t+")";return r[t]},gexp:function(r){for(;r<0;)r+=255;for(;r>=256;)r-=255;return t[r]}};return n}();function k(t,r){if(void 0===t.length)throw t.length+"/"+r;var e=function(){for(var e=0;e<t.length&&0==t[e];)e+=1;for(var n=new Array(t.length-e+r),o=0;o<t.length-e;o+=1)n[o]=t[o+e];return n}(),n={getAt:function(t){return e[t]},getLength:function(){return e.length},multiply:function(t){for(var r=new Array(n.getLength()+t.getLength()-1),e=0;e<n.getLength();e+=1)for(var o=0;o<t.getLength();o+=1)r[e+o]^=C.gexp(C.glog(n.getAt(e))+C.glog(t.getAt(o)));return k(r,0)},mod:function(t){if(n.getLength()-t.getLength()<0)return n;for(var r=C.glog(n.getAt(0))-C.glog(t.getAt(0)),e=new Array(n.getLength()),o=0;o<n.getLength();o+=1)e[o]=n.getAt(o);for(o=0;o<t.getLength();o+=1)e[o]^=C.gexp(C.glog(t.getAt(o))+r);return k(e,0).mod(t)}};return n}var A=function(){var t=[[1,26,19],[1,26,16],[1,26,13],[1,26,9],[1,44,34],[1,44,28],[1,44,22],[1,44,16],[1,70,55],[1,70,44],[2,35,17],[2,35,13],[1,100,80],[2,50,32],[2,50,24],[4,25,9],[1,134,108],[2,67,43],[2,33,15,2,34,16],[2,33,11,2,34,12],[2,86,68],[4,43,27],[4,43,19],[4,43,15],[2,98,78],[4,49,31],[2,32,14,4,33,15],[4,39,13,1,40,14],[2,121,97],[2,60,38,2,61,39],[4,40,18,2,41,19],[4,40,14,2,41,15],[2,146,116],[3,58,36,2,59,37],[4,36,16,4,37,17],[4,36,12,4,37,13],[2,86,68,2,87,69],[4,69,43,1,70,44],[6,43,19,2,44,20],[6,43,15,2,44,16],[4,101,81],[1,80,50,4,81,51],[4,50,22,4,51,23],[3,36,12,8,37,13],[2,116,92,2,117,93],[6,58,36,2,59,37],[4,46,20,6,47,21],[7,42,14,4,43,15],[4,133,107],[8,59,37,1,60,38],[8,44,20,4,45,21],[12,33,11,4,34,12],[3,145,115,1,146,116],[4,64,40,5,65,41],[11,36,16,5,37,17],[11,36,12,5,37,13],[5,109,87,1,110,88],[5,65,41,5,66,42],[5,54,24,7,55,25],[11,36,12,7,37,13],[5,122,98,1,123,99],[7,73,45,3,74,46],[15,43,19,2,44,20],[3,45,15,13,46,16],[1,135,107,5,136,108],[10,74,46,1,75,47],[1,50,22,15,51,23],[2,42,14,17,43,15],[5,150,120,1,151,121],[9,69,43,4,70,44],[17,50,22,1,51,23],[2,42,14,19,43,15],[3,141,113,4,142,114],[3,70,44,11,71,45],[17,47,21,4,48,22],[9,39,13,16,40,14],[3,135,107,5,136,108],[3,67,41,13,68,42],[15,54,24,5,55,25],[15,43,15,10,44,16],[4,144,116,4,145,117],[17,68,42],[17,50,22,6,51,23],[19,46,16,6,47,17],[2,139,111,7,140,112],[17,74,46],[7,54,24,16,55,25],[34,37,13],[4,151,121,5,152,122],[4,75,47,14,76,48],[11,54,24,14,55,25],[16,45,15,14,46,16],[6,147,117,4,148,118],[6,73,45,14,74,46],[11,54,24,16,55,25],[30,46,16,2,47,17],[8,132,106,4,133,107],[8,75,47,13,76,48],[7,54,24,22,55,25],[22,45,15,13,46,16],[10,142,114,2,143,115],[19,74,46,4,75,47],[28,50,22,6,51,23],[33,46,16,4,47,17],[8,152,122,4,153,123],[22,73,45,3,74,46],[8,53,23,26,54,24],[12,45,15,28,46,16],[3,147,117,10,148,118],[3,73,45,23,74,46],[4,54,24,31,55,25],[11,45,15,31,46,16],[7,146,116,7,147,117],[21,73,45,7,74,46],[1,53,23,37,54,24],[19,45,15,26,46,16],[5,145,115,10,146,116],[19,75,47,10,76,48],[15,54,24,25,55,25],[23,45,15,25,46,16],[13,145,115,3,146,116],[2,74,46,29,75,47],[42,54,24,1,55,25],[23,45,15,28,46,16],[17,145,115],[10,74,46,23,75,47],[10,54,24,35,55,25],[19,45,15,35,46,16],[17,145,115,1,146,116],[14,74,46,21,75,47],[29,54,24,19,55,25],[11,45,15,46,46,16],[13,145,115,6,146,116],[14,74,46,23,75,47],[44,54,24,7,55,25],[59,46,16,1,47,17],[12,151,121,7,152,122],[12,75,47,26,76,48],[39,54,24,14,55,25],[22,45,15,41,46,16],[6,151,121,14,152,122],[6,75,47,34,76,48],[46,54,24,10,55,25],[2,45,15,64,46,16],[17,152,122,4,153,123],[29,74,46,14,75,47],[49,54,24,10,55,25],[24,45,15,46,46,16],[4,152,122,18,153,123],[13,74,46,32,75,47],[48,54,24,14,55,25],[42,45,15,32,46,16],[20,147,117,4,148,118],[40,75,47,7,76,48],[43,54,24,22,55,25],[10,45,15,67,46,16],[19,148,118,6,149,119],[18,75,47,31,76,48],[34,54,24,34,55,25],[20,45,15,61,46,16]],r=function(t,r){var e={};return e.totalCount=t,e.dataCount=r,e},e={};return e.getRSBlocks=function(e,n){var o=function(r,e){switch(e){case g.L:return t[4*(r-1)+0];case g.M:return t[4*(r-1)+1];case g.Q:return t[4*(r-1)+2];case g.H:return t[4*(r-1)+3];default:return}}(e,n);if(void 0===o)throw"bad rs block @ typeNumber:"+e+"/errorCorrectionLevel:"+n;for(var i=o.length/3,a=[],u=0;u<i;u+=1)for(var f=o[3*u+0],c=o[3*u+1],l=o[3*u+2],h=0;h<f;h+=1)a.push(r(c,l));return a},e}(),b=function(){var t=[],r=0,e={getBuffer:function(){return t},getAt:function(r){var e=Math.floor(r/8);return 1==(t[e]>>>7-r%8&1)},put:function(t,r){for(var n=0;n<r;n+=1)e.putBit(1==(t>>>r-n-1&1))},getLengthInBits:function(){return r},putBit:function(e){var n=Math.floor(r/8);t.length<=n&&t.push(0),e&&(t[n]|=128>>>r%8),r+=1}};return e},M=function(t){var r=a,e=t,n={getMode:function(){return r},getLength:function(t){return e.length},write:function(t){for(var r=e,n=0;n+2<r.length;)t.put(o(r.substring(n,n+3)),10),n+=3;n<r.length&&(r.length-n==1?t.put(o(r.substring(n,n+1)),4):r.length-n==2&&t.put(o(r.substring(n,n+2)),7))}},o=function(t){for(var r=0,e=0;e<t.length;e+=1)r=10*r+i(t.charAt(e));return r},i=function(t){if("0"<=t&&t<="9")return t.charCodeAt(0)-"0".charCodeAt(0);throw"illegal char :"+t};return n},x=function(t){var r=u,e=t,n={getMode:function(){return r},getLength:function(t){return e.length},write:function(t){for(var r=e,n=0;n+1<r.length;)t.put(45*o(r.charAt(n))+o(r.charAt(n+1)),11),n+=2;n<r.length&&t.put(o(r.charAt(n)),6)}},o=function(t){if("0"<=t&&t<="9")return t.charCodeAt(0)-"0".charCodeAt(0);if("A"<=t&&t<="Z")return t.charCodeAt(0)-"A".charCodeAt(0)+10;switch(t){case" ":return 36;case"$":return 37;case"%":return 38;case"*":return 39;case"+":return 40;case"-":return 41;case".":return 42;case"/":return 43;case":":return 44;default:throw"illegal char :"+t}};return n},m=function(r){var e=f,n=t.stringToBytes(r),o={getMode:function(){return e},getLength:function(t){return n.length},write:function(t){for(var r=0;r<n.length;r+=1)t.put(n[r],8)}};return o},L=function(r){var e=c,n=t.stringToBytesFuncs.SJIS;if(!n)throw"sjis not supported.";!function(){var t=n("友");if(2!=t.length||38726!=(t[0]<<8|t[1]))throw"sjis not supported."}();var o=n(r),i={getMode:function(){return e},getLength:function(t){return~~(o.length/2)},write:function(t){for(var r=o,e=0;e+1<r.length;){var n=(255&r[e])<<8|255&r[e+1];if(33088<=n&&n<=40956)n-=33088;else{if(!(57408<=n&&n<=60351))throw"illegal char at "+(e+1)+"/"+n;n-=49472}n=192*(n>>>8&255)+(255&n),t.put(n,13),e+=2}if(e<r.length)throw"illegal char at "+(e+1)}};return i},D=function(){var t=[],r={writeByte:function(r){t.push(255&r)},writeShort:function(t){r.writeByte(t),r.writeByte(t>>>8)},writeBytes:function(t,e,n){e=e||0,n=n||t.length;for(var o=0;o<n;o+=1)r.writeByte(t[o+e])},writeString:function(t){for(var e=0;e<t.length;e+=1)r.writeByte(t.charCodeAt(e))},toByteArray:function(){return t},toString:function(){var r="";r+="[";for(var e=0;e<t.length;e+=1)e>0&&(r+=","),r+=t[e];return r+="]"}};return r},S=function(t){var r=t,e=0,n=0,o=0,i={read:function(){for(;o<8;){if(e>=r.length){if(0==o)return-1;throw"unexpected end of file./"+o}var t=r.charAt(e);if(e+=1,"="==t)return o=0,-1;t.match(/^\\s$/)||(n=n<<6|a(t.charCodeAt(0)),o+=6)}var i=n>>>o-8&255;return o-=8,i}},a=function(t){if(65<=t&&t<=90)return t-65;if(97<=t&&t<=122)return t-97+26;if(48<=t&&t<=57)return t-48+52;if(43==t)return 62;if(47==t)return 63;throw"c:"+t};return i},I=function(t,r,e){for(var n=function(t,r){var e=t,n=r,o=new Array(t*r),i={setPixel:function(t,r,n){o[r*e+t]=n},write:function(t){t.writeString("GIF87a"),t.writeShort(e),t.writeShort(n),t.writeByte(128),t.writeByte(0),t.writeByte(0),t.writeByte(0),t.writeByte(0),t.writeByte(0),t.writeByte(255),t.writeByte(255),t.writeByte(255),t.writeString(","),t.writeShort(0),t.writeShort(0),t.writeShort(e),t.writeShort(n),t.writeByte(0);var r=a(2);t.writeByte(2);for(var o=0;r.length-o>255;)t.writeByte(255),t.writeBytes(r,o,255),o+=255;t.writeByte(r.length-o),t.writeBytes(r,o,r.length-o),t.writeByte(0),t.writeString(";")}},a=function(t){for(var r=1<<t,e=1+(1<<t),n=t+1,i=u(),a=0;a<r;a+=1)i.add(String.fromCharCode(a));i.add(String.fromCharCode(r)),i.add(String.fromCharCode(e));var f,c,g,l=D(),h=(f=l,c=0,g=0,{write:function(t,r){if(t>>>r!=0)throw"length over";for(;c+r>=8;)f.writeByte(255&(t<<c|g)),r-=8-c,t>>>=8-c,g=0,c=0;g|=t<<c,c+=r},flush:function(){c>0&&f.writeByte(g)}});h.write(r,n);var s=0,v=String.fromCharCode(o[s]);for(s+=1;s<o.length;){var d=String.fromCharCode(o[s]);s+=1,i.contains(v+d)?v+=d:(h.write(i.indexOf(v),n),i.size()<4095&&(i.size()==1<<n&&(n+=1),i.add(v+d)),v=d)}return h.write(i.indexOf(v),n),h.write(e,n),h.flush(),l.toByteArray()},u=function(){var t={},r=0,e={add:function(n){if(e.contains(n))throw"dup key:"+n;t[n]=r,r+=1},size:function(){return r},indexOf:function(r){return t[r]},contains:function(r){return void 0!==t[r]}};return e};return i}(t,r),o=0;o<r;o+=1)for(var i=0;i<t;i+=1)n.setPixel(i,o,e(i,o));var a=D();n.write(a);for(var u=function(){var t=0,r=0,e=0,n="",o={},i=function(t){n+=String.fromCharCode(a(63&t))},a=function(t){if(t<0);else{if(t<26)return 65+t;if(t<52)return t-26+97;if(t<62)return t-52+48;if(62==t)return 43;if(63==t)return 47}throw"n:"+t};return o.writeByte=function(n){for(t=t<<8|255&n,r+=8,e+=1;r>=6;)i(t>>>r-6),r-=6},o.flush=function(){if(r>0&&(i(t<<6-r),t=0,r=0),e%3!=0)for(var o=3-e%3,a=0;a<o;a+=1)n+="="},o.toString=function(){return n},o}(),f=a.toByteArray(),c=0;c<f.length;c+=1)u.writeByte(f[c]);return u.flush(),"data:image/gif;base64,"+u};return t}();qrcode.stringToBytesFuncs["UTF-8"]=function(t){return function(t){for(var r=[],e=0;e<t.length;e++){var n=t.charCodeAt(e);n<128?r.push(n):n<2048?r.push(192|n>>6,128|63&n):n<55296||n>=57344?r.push(224|n>>12,128|n>>6&63,128|63&n):(e++,n=65536+((1023&n)<<10|1023&t.charCodeAt(e)),r.push(240|n>>18,128|n>>12&63,128|n>>6&63,128|63&n))}return r}(t)},function(t){"function"==typeof define&&define.amd?define([],t):"object"==typeof exports&&(module.exports=t())}((function(){return qrcode}));
//# sourceMappingURL=/sm/26b4b0d0b1e283d6b3ec9857ac597d7a60c76ac17be1ef4c965f03086de426bb.map
/* ===== Certificate v2: navy/royal/gold design (Mohammed's reference),
   London landmarks, seal, QR verify, DB-issued unique number ===== */
var CERT_VERIFY='https://mohamed552204993-rgb.github.io/English-Diploma-New/verify.html';
function certScore(lv){var v=(S.exams&&S.exams['L'+lv]);if(v==null)return null;v=+v;if(v<=1)v=Math.round(v*100);return Math.max(0,Math.min(100,Math.round(v)));}
function certSess(){try{var s=JSON.parse(localStorage.getItem('dipl-en-sess'));return s&&s.access_token?s:null;}catch(e){return null;}}
async function certIssueDb(lv,name,score){
  var s=certSess(),cfg=window.SUPABASE_CONFIG||{};
  if(!s||!cfg.url)return null;
  try{
    var r=await fetch(cfg.url.replace(/\\/$/,'')+'/rest/v1/rpc/ed_issue_certificate',{
      method:'POST',headers:{'Content-Type':'application/json','apikey':cfg.key,'Authorization':'Bearer '+s.access_token},
      body:JSON.stringify({p_level:lv,p_name:name,p_score:score})});
    if(!r.ok)return null;
    var j=await r.json();var row=Array.isArray(j)?j[0]:j;
    return row&&row.cert_no?row:null;
  }catch(e){return null;}
}
var _qrLib=null;
function loadQrLib(){
  if(window.qrcode)return Promise.resolve(true);
  if(_qrLib)return _qrLib;
  _qrLib=new Promise(function(res){
    var sc=document.createElement('script');
    sc.src='https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.min.js';
    sc.onload=function(){res(!!window.qrcode);};
    sc.onerror=function(){res(false);};
    document.head.appendChild(sc);
    setTimeout(function(){res(!!window.qrcode);},6000);
  });
  return _qrLib;
}
function drawQr(x,url,px,py,size){
  x.fillStyle='#fff';x.fillRect(px-8,py-8,size+16,size+16);
  if(window.qrcode){
    try{
      var qr=window.qrcode(0,'M');qr.addData(url);qr.make();
      var n=qr.getModuleCount(),cell=size/n;
      x.fillStyle='#0A1B3D';
      for(var r=0;r<n;r++)for(var c=0;c<n;c++)if(qr.isDark(r,c))x.fillRect(px+c*cell,py+r*cell,Math.ceil(cell),Math.ceil(cell));
      return true;
    }catch(e){}
  }
  x.strokeStyle='#0A1B3D';x.lineWidth=3;x.strokeRect(px,py,size,size);
  x.fillStyle='#0A1B3D';x.font='700 22px Inter,system-ui,sans-serif';x.textAlign='center';x.direction='ltr';
  x.fillText('QR',px+size/2,py+size/2+8);
  return false;
}
function rr(x,a,b,w,h,r){x.beginPath();x.moveTo(a+r,b);x.arcTo(a+w,b,a+w,b+h,r);x.arcTo(a+w,b+h,a,b+h,r);x.arcTo(a,b+h,a,b,r);x.arcTo(a,b,a+w,b,r);x.closePath();}
function seal(x,cx,cy,R,lv,img){
  x.save();
  /* ribbons */
  x.fillStyle='#0B2A6B';
  x.beginPath();x.moveTo(cx-R*.55,cy+R*.7);x.lineTo(cx-R*.95,cy+R*1.85);x.lineTo(cx-R*.35,cy+R*1.55);x.lineTo(cx-R*.05,cy+R*1.9);x.lineTo(cx+R*.1,cy+R*.75);x.closePath();x.fill();
  x.beginPath();x.moveTo(cx+R*.55,cy+R*.7);x.lineTo(cx+R*.95,cy+R*1.85);x.lineTo(cx+R*.35,cy+R*1.55);x.lineTo(cx+R*.05,cy+R*1.9);x.lineTo(cx-R*.1,cy+R*.75);x.closePath();x.fill();
  x.strokeStyle='#D4AF37';x.lineWidth=3;x.stroke();
  /* scalloped gold ring */
  x.beginPath();
  for(var i=0;i<=72;i++){var a=i/72*Math.PI*2,rad=R*(i%2?0.94:1);var px=cx+Math.cos(a)*rad,py=cy+Math.sin(a)*rad;i?x.lineTo(px,py):x.moveTo(px,py);}
  x.closePath();
  var g=x.createRadialGradient(cx-R*.3,cy-R*.3,R*.1,cx,cy,R);
  g.addColorStop(0,'#FFE9A8');g.addColorStop(.55,'#D4AF37');g.addColorStop(1,'#9A7418');
  x.fillStyle=g;x.fill();
  x.beginPath();x.arc(cx,cy,R*.8,0,7);x.fillStyle='#0A1B3D';x.fill();
  x.lineWidth=3;x.strokeStyle='#F3D27A';x.stroke();
  if(img){x.save();x.beginPath();x.arc(cx,cy,R*.72,0,7);x.clip();x.drawImage(img,cx-R*.72,cy-R*.72,R*1.44,R*1.44);x.restore();}
  else{
    x.fillStyle='#F3D27A';x.textAlign='center';x.direction='ltr';
    x.font='700 '+(R*.62)+'px Georgia,serif';x.fillText(lv==='DIPLOMA'?'ED':lv,cx,cy+R*.22);
    x.font='600 '+(R*.26)+'px Georgia,serif';x.fillText(lv==='DIPLOMA'?'Diploma':'Level',cx,cy+R*.55);
    x.beginPath();x.moveTo(cx-R*.28,cy-R*.34);x.lineTo(cx-R*.28,cy-R*.58);x.lineTo(cx-R*.1,cy-R*.44);x.lineTo(cx,cy-R*.62);x.lineTo(cx+R*.1,cy-R*.44);x.lineTo(cx+R*.28,cy-R*.58);x.lineTo(cx+R*.28,cy-R*.34);x.closePath();x.fill();
  }
  x.restore();
}
function bigBen(x,bx,by,s){
  x.save();x.translate(bx,by);x.scale(s,s);
  x.fillStyle='#C9A15A';x.fillRect(-34,-430,68,430);
  x.fillStyle='#A87F3E';x.fillRect(-44,-470,88,46);
  x.fillStyle='#5B4A2A';x.beginPath();x.moveTo(-40,-470);x.lineTo(0,-590);x.lineTo(40,-470);x.closePath();x.fill();
  x.fillRect(-4,-640,8,60);
  x.fillStyle='#F7F3E4';x.beginPath();x.arc(0,-385,27,0,7);x.fill();
  x.strokeStyle='#5B4A2A';x.lineWidth=4;x.stroke();
  x.beginPath();x.moveTo(0,-385);x.lineTo(0,-404);x.moveTo(0,-385);x.lineTo(14,-378);x.stroke();
  x.fillStyle='rgba(91,74,42,.55)';
  for(var i=0;i<7;i++)x.fillRect(-20,-320+i*44,40,24);
  x.fillStyle='#B8934F';x.fillRect(34,-180,150,180);x.fillRect(-170,-130,136,130);
  x.fillStyle='#5B4A2A';
  x.beginPath();x.moveTo(34,-180);x.lineTo(109,-225);x.lineTo(184,-180);x.closePath();x.fill();
  x.beginPath();x.moveTo(-170,-130);x.lineTo(-102,-168);x.lineTo(-34,-130);x.closePath();x.fill();
  x.fillStyle='rgba(91,74,42,.5)';
  for(var j=0;j<4;j++){x.fillRect(52+j*34,-150,18,60);x.fillRect(-150+j*32,-105,16,48);}
  x.restore();
}
function towerBridge(x,bx,by,s){
  x.save();x.translate(bx,by);x.scale(s,s);
  x.fillStyle='#7FA8C9';x.fillRect(-260,-26,520,16);
  x.fillStyle='#D8C49A';
  x.fillRect(-190,-250,64,240);x.fillRect(126,-250,64,240);
  x.fillStyle='#3E6FA3';
  x.beginPath();x.moveTo(-198,-250);x.lineTo(-158,-330);x.lineTo(-118,-250);x.closePath();x.fill();
  x.beginPath();x.moveTo(118,-250);x.lineTo(158,-330);x.lineTo(198,-250);x.closePath();x.fill();
  x.fillRect(-126,-238,252,26);
  x.strokeStyle='#3E6FA3';x.lineWidth=7;
  x.beginPath();x.moveTo(-260,-30);x.quadraticCurveTo(-158,-215,-126,-225);x.stroke();
  x.beginPath();x.moveTo(260,-30);x.quadraticCurveTo(158,-215,126,-225);x.stroke();
  x.lineWidth=3;
  for(var i=0;i<=6;i++){var t=i/6;x.beginPath();x.moveTo(-126+252*t,-225);x.lineTo(-126+252*t,-30);x.stroke();}
  x.fillStyle='#F7F3E4';x.fillRect(-176,-215,36,52);x.fillRect(140,-215,36,52);
  x.restore();
}
draw=function(lv,c,lang){
  return new Promise(function(res){
    var W=2000,H=1414,cv=document.createElement('canvas');cv.width=W;cv.height=H;
    var x=cv.getContext('2d');
    var ar=lang?lang==='ar':false; /* certificate face is English by default */
    var EN="'Georgia','Times New Roman',serif",AR="'IBM Plex Sans Arabic','Noto Sans Arabic',system-ui,sans-serif";
    var nm=LVN[lv]||['',''];
    var final=lv==='DIPLOMA';
    var score=(c.score!=null?c.score:certScore(lv));
    var dateStr='';try{dateStr=new Date(c.date).toLocaleDateString('en-US',{year:'numeric',month:'short',day:'numeric'});}catch(e){dateStr=c.date;}
    var verifyUrl=CERT_VERIFY+'?no='+encodeURIComponent(c.id);
    function go(img){
      /* sky */
      var sky=x.createLinearGradient(0,0,0,H);
      sky.addColorStop(0,'#DCEEFF');sky.addColorStop(.45,'#F4FAFF');sky.addColorStop(1,'#FFF6DE');
      x.fillStyle=sky;x.fillRect(0,0,W,H);
      x.fillStyle='rgba(255,255,255,.75)';
      [[420,300,150],[620,240,110],[1450,300,160],[1650,220,105],[1000,180,90]].forEach(function(cl){
        x.beginPath();x.ellipse(cl[0],cl[1],cl[2],cl[2]*.34,0,0,7);x.fill();});
      /* landmarks */
      bigBen(x,215,1010,.92);
      towerBridge(x,1760,1015,.92);
      x.fillStyle='rgba(90,140,190,.35)';x.fillRect(1450,1010,550,120);
      /* navy/gold frame */
      x.lineWidth=34;x.strokeStyle='#0A1B3D';x.strokeRect(17,17,W-34,H-34);
      x.lineWidth=6;x.strokeStyle='#D4AF37';x.strokeRect(48,48,W-96,H-96);
      x.lineWidth=3;x.strokeRect(66,66,W-132,H-132);
      /* corner sweeps */
      x.fillStyle='#0B2A6B';
      [[0,0,1,1],[W,0,-1,1],[0,H,1,-1],[W,H,-1,-1]].forEach(function(cn){
        x.save();x.translate(cn[0],cn[1]);x.scale(cn[2],cn[3]);
        x.beginPath();x.moveTo(0,0);x.lineTo(310,0);x.quadraticCurveTo(90,45,0,240);x.closePath();x.fill();
        x.strokeStyle='#D4AF37';x.lineWidth=7;
        x.beginPath();x.moveTo(310,4);x.quadraticCurveTo(90,49,4,240);x.stroke();
        x.restore();});
      x.textAlign='center';
      /* logo top-left */
      if(img){x.save();rr(x,150,105,215,215,42);x.clip();x.drawImage(img,150,105,215,215);x.restore();
        x.lineWidth=5;x.strokeStyle='#D4AF37';rr(x,150,105,215,215,42);x.stroke();}
      /* title */
      x.direction='ltr';x.fillStyle='#0A1B3D';
      x.font='700 104px '+EN;x.fillText('English Diploma',W/2,195);
      x.font='600 42px '+EN;x.fillText('Learn  •  Practice  •  Achieve',W/2,258);
      x.strokeStyle='#D4AF37';x.lineWidth=4;
      x.beginPath();x.moveTo(560,244);x.lineTo(760,244);x.moveTo(1240,244);x.lineTo(1440,244);x.stroke();
      /* ribbon title */
      x.fillStyle='#0A1B3D';rr(x,520,292,960,118,58);x.fill();
      x.lineWidth=5;x.strokeStyle='#D4AF37';rr(x,520,292,960,118,58);x.stroke();
      x.fillStyle='#F3D27A';
      if(ar){x.direction='rtl';x.font='700 62px '+AR;x.fillText(final?'دبلوم إتمام جميع المستويات':'شهادة إتمام',W/2,372);}
      else{x.direction='ltr';x.font='700 66px '+EN;x.fillText(final?'Final Diploma':'Certificate of Completion',W/2,374);}
      x.beginPath();for(var si=0;si<10;si++){var sa=-Math.PI/2+si*Math.PI/5,sr=si%2?11:26;var spx=W/2+Math.cos(sa)*sr,spy=438+Math.sin(sa)*sr;si?x.lineTo(spx,spy):x.moveTo(spx,spy);}x.closePath();x.fill();
      /* certify line */
      x.fillStyle='#0A1B3D';
      if(ar){x.direction='rtl';x.font='500 46px '+AR;x.fillText('تشهد إدارة الدبلوم بأن',W/2,512);}
      else{x.direction='ltr';x.font='italic 600 50px '+EN;x.fillText('This is to certify that',W/2,512);}
      /* name plate */
      var pg=x.createLinearGradient(0,545,0,680);
      pg.addColorStop(0,'#FFF3D6');pg.addColorStop(1,'#F3DFAE');
      x.fillStyle=pg;rr(x,420,545,1160,135,40);x.fill();
      x.lineWidth=5;x.strokeStyle='#C9A227';rr(x,420,545,1160,135,40);x.stroke();
      var name=c.name,arabicName=/[\\u0600-\\u06FF]/.test(name),fs=92;
      x.fillStyle='#0A1B3D';x.direction=arabicName?'rtl':'ltr';
      x.font='700 '+fs+'px '+(arabicName?AR:EN);
      var dn=arabicName?'\\u2067'+name+'\\u2069':name;
      while(x.measureText(dn).width>1020&&fs>44){fs-=5;x.font='700 '+fs+'px '+(arabicName?AR:EN);}
      x.fillText(dn,W/2,545+84);
      /* completed line (separate runs: Arabic text, Latin level) */
      x.fillStyle='#0A1B3D';
      if(ar){x.direction='rtl';x.font='500 46px '+AR;
        x.fillText(final?'أتمّ بنجاح جميع مستويات دبلوم الإنجليزي':'أتمّ بنجاح دورة دبلوم الإنجليزي في المستوى',W/2,752);}
      else{x.direction='ltr';x.font='italic 600 50px '+EN;
        x.fillText(final?'has successfully completed all levels of the English Diploma course':'has successfully completed the English Diploma course',W/2,752);}
      /* level ribbon */
      x.fillStyle='#0B2A6B';
      x.beginPath();x.moveTo(610,782);x.lineTo(1390,782);x.lineTo(1345,888);x.lineTo(655,888);x.closePath();x.fill();
      x.lineWidth=4;x.strokeStyle='#D4AF37';x.stroke();
      x.fillStyle='#fff';x.direction='ltr';x.font='italic 600 52px '+EN;
      var lvlTxt=final?'Levels A1 – C2':'Level '+lv;
      var atW=final?0:x.measureText('at  ').width;
      x.font='700 76px '+EN;var lvW=x.measureText(lvlTxt).width;
      var sx=W/2-(atW+lvW)/2;x.textAlign='left';
      if(!final){x.fillStyle='#fff';x.font='italic 600 52px '+EN;x.fillText('at',sx,862);}
      x.fillStyle='#F3D27A';x.font='700 76px '+EN;x.fillText(lvlTxt,sx+atW,866);
      x.textAlign='center';
      /* praise */
      x.fillStyle='#0A1B3D';
      if(ar){x.direction='rtl';x.font='500 40px '+AR;
        x.fillText('بجهد ومثابرة أظهر تقدّماً ممتازاً في اللغة الإنجليزية.',W/2,958);}
      else{x.direction='ltr';x.font='italic 500 42px '+EN;
        x.fillText('With great effort and dedication, the student has achieved',W/2,950);
        x.fillText('this level and demonstrated excellent progress in English.',W/2,1002);}
      /* info bar */
      x.fillStyle='rgba(255,248,228,.96)';rr(x,300,1040,1400,150,34);x.fill();
      x.lineWidth=4;x.strokeStyle='#C9A227';rr(x,300,1040,1400,150,34);x.stroke();
      x.strokeStyle='rgba(160,120,40,.5)';x.lineWidth=2;
      [660,950,1400].forEach(function(vx){x.beginPath();x.moveTo(vx,1062);x.lineTo(vx,1168);x.stroke();});
      x.direction='ltr';x.textAlign='left';x.fillStyle='#0A1B3D';
      x.font='600 34px '+EN;
      x.fillText(ar?'تاريخ الإتمام':'Completion Date',350,1098);
      x.fillText(ar?'الدرجة':'Score',700,1098);
      x.fillText(ar?'رقم الشهادة':'Certificate No.',990,1098);
      x.font='700 40px '+EN;
      x.fillText(dateStr,350,1158);
      x.fillText(score!=null?score+'%':'—',700,1158);
      x.font='700 34px '+EN;x.fillText(c.id,990,1158);
      drawQr(x,verifyUrl,1470,1058,104);
      x.textAlign='center';x.font='600 24px '+EN;x.fillText('Verify Certificate',1522,1196);
      /* signature */
      x.direction='rtl';x.font='700 64px '+AR;x.fillStyle='#0A1B3D';
      x.fillText('\\u2067محمد حزام\\u2069',560,1288);
      x.strokeStyle='#0A1B3D';x.lineWidth=3;
      x.beginPath();x.moveTo(350,1312);x.lineTo(770,1312);x.stroke();
      x.direction='ltr';x.font='600 32px '+EN;
      x.fillText('Director of English Diploma',560,1358);
      /* keep learning */
      x.font='italic 700 52px '+EN;x.fillStyle='#0A1B3D';
      x.fillText('Keep Learning...',1520,1288);
      x.fillText('Reach Higher...',1520,1352);
      /* seals: level top-right, logo bottom-center */
      seal(x,1745,235,150,lv,null);
      seal(x,W/2,1288,100,lv,img);
      res(cv);
    }
    var fonts=(document.fonts&&document.fonts.load)?Promise.all([
      document.fonts.load('700 60px Georgia'),document.fonts.load('700 60px "IBM Plex Sans Arabic"'),
      document.fonts.load('500 40px "IBM Plex Sans Arabic"')]).catch(function(){}):Promise.resolve();
    Promise.all([fonts,loadQrLib()]).then(function(){
      var im=new Image();
      im.onload=function(){go(im);};
      im.onerror=function(){var m=new Image();m.onload=function(){go(m);};m.onerror=function(){go(null);};
        m.src='data:image/svg+xml;charset=utf-8,'+encodeURIComponent(MARK);};
      im.src='icon-512.png';
    });
  });
};
/* issue: DB first (unique number), local fallback for guests/offline */
issue=function(lv,name){
  S.certs=S.certs||{};
  var score=certScore(lv);
  certIssueDb(lv,name,score).then(function(row){
    var c;
    if(row){c={date:String(row.issued_at||new Date().toISOString()).slice(0,10),name:row.student_name||name,
      id:row.cert_no,score:row.score!=null?row.score:score,db:true};}
    else{var old=S.certs[lv];var date=(old&&old.date)||new Date().toISOString().slice(0,10);
      c={date:date,name:name,id:(old&&old.db?old.id:'ED-'+lv+'-'+date.replace(/-/g,'')+'-'+hash(name+'|'+lv+'|'+date)),score:score};}
    S.certs[lv]=c;try{save();}catch(_){}
    draw(lv,c).then(function(canvas){previewCert(lv,canvas,c);});
  });
};
`;
certReplace("  paint();\n  b.addEventListener('input'",
  "  paint();\n  /* auto-issue in DB for eligible levels once a name is known */\n"+
  "  (function(){var nm=(S.certName||sessName()||'').trim();if(!nm)return;"+
  "CURR.forEach(function(l){if(levelDone(l.level)&&!(S.certs&&S.certs[l.level]&&S.certs[l.level].db))"+
  "certIssueDb(l.level,nm,certScore(l.level)).then(function(row){if(row){S.certs=S.certs||{};"+
  "S.certs[l.level]={date:String(row.issued_at).slice(0,10),name:row.student_name,id:row.cert_no,score:row.score,db:true};"+
  "try{save();}catch(_){}paint();}});});})();\n  b.addEventListener('input'",
  'auto issue');
certReplace('/* certificate artwork drawn on a canvas (2000 x 1414, A4 landscape ratio) */',
  `/* certificate artwork drawn on a canvas (2000 x 1414, A4 landscape ratio) */` + CERT_MODULE,
  'certificate v2 module');

fs.writeFileSync(file, html, 'utf8');
console.log('Applied audio clip fallback, first-tap microphone permission flow, native TTS bridge, icon links, and Google auth return.');
