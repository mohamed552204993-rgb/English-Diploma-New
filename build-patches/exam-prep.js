/* ===== EXAM-PREP (2026-12-30): "الاختبارات العالمية" section =====
   A standalone, free-plan section that prepares the learner for six
   international English tests: IELTS, TOEFL iBT, PTE Academic,
   Duolingo English Test, Cambridge English and TOEIC. Every question
   is original practice written for this app (no real test material).
   Flow: learn (overview + strategy) -> practise each part -> timed
   mock -> readiness report -> educational completion certificate.
   Nothing in the existing lessons, energy, subscription or payment
   logic is changed. Results are stored locally and mirrored into the
   learner's progress state so the existing cloud sync carries them. */
(function(){
'use strict';
if(window.__edExamPrep)return;
var TESTS=(window.__ED_EXAM_DATA||[]).slice();
/* Second, "full" mock per test built from that test's own section drills
   (same structure: one timed part per section), so every test offers a
   short mock and a longer comprehensive one. */
(function(){
 for(var ti=0;ti<TESTS.length;ti++){
  var t=TESTS[ti];if(!t||!t.sections||!t.mocks)continue;
  var exists=false;for(var k=0;k<t.mocks.length;k++)if(t.mocks[k].id===t.id+'-full')exists=true;
  if(exists)continue;
  var parts=[],total=0;
  t.sections.forEach(function(sec){
   var its=(sec.drills||[]).slice(0,6);
   if(!its.length)return;
   parts.push({name:sec.name,instructions:'أجب عن أسئلة هذا الجزء خلال الوقت المحدد. الانتقال للجزء التالي تلقائي عند انتهاء الوقت.',skill:sec.skill||sec.name,items:its});
   total+=its.length;
  });
  if(parts.length<2)continue;
  t.mocks.push({id:t.id+'-full',name:'الاختبار التجريبي الشامل · '+t.ar,desc:'نموذج أطول يمر على أقسام '+t.en+' كلها بترتيبها مع مؤقت لكل قسم. مناسب بعد إنهاء التدريبات.',minutes:Math.max(20,Math.round(total*1.5)),parts:parts});
 }
})();
var KEY='ed-exam-prep-v1';
var LS='ed-exam-name';
var cur=null;

function E(s){return String(s==null?'':s).replace(/[&<>"']/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c];});}
function ls(k,v){try{if(v===undefined)return localStorage.getItem(k);if(v===null)localStorage.removeItem(k);else localStorage.setItem(k,v);}catch(e){return null;}}
function st(){try{var j=JSON.parse(ls(KEY)||'{}');if(!j||typeof j!=='object')j={};if(!j.attempts)j.attempts={};return j;}catch(e){return {attempts:{}};}}
function persist(s){try{s=s||st();ls(KEY,JSON.stringify(s));try{if(typeof S!=='undefined'&&S){S.examPrep=s;if(typeof save==='function')save();}}catch(e){}}catch(e){}}
function fmt(sec){sec=Math.max(0,Math.round(sec));var m=Math.floor(sec/60),s=sec%60;return (m<10?'0':'')+m+':'+(s<10?'0':'')+s;}
function arDate(d){try{return new Date(d).toLocaleDateString('ar-u-nu-latn',{year:'numeric',month:'long',day:'numeric'});}catch(e){return '';}}
function toast(m){try{if(typeof window.toast==='function')window.toast(m);}catch(e){}}
function speak(t){try{if(typeof window.speak==='function')window.speak(t,false);}catch(e){}}
function sess(){try{var x=JSON.parse(localStorage.getItem('dipl-en-sess'));return x&&x.access_token?x:null;}catch(e){return null;}}
function aiLevel(){try{if(typeof S!=='undefined'&&S&&S.profile&&/^[ABC][12]$/.test(S.profile.level||''))return S.profile.level;}catch(e){}return 'B1';}
function aiEndpoint(){var c=window.SUPABASE_CONFIG;return c&&c.url?String(c.url).replace(/\/$/,'')+'/functions/v1/ai-tutor':null;}
function aiCacheKey(sc,prompt){var h=0,str=sc+'|'+prompt;for(var i=0;i<str.length;i++){h=((h<<5)-h+str.charCodeAt(i))|0;}return 'ed-exam-ai-'+Math.abs(h);}
function aiCached(sc,prompt){try{var v=ls(aiCacheKey(sc,prompt));if(!v)return null;var j=JSON.parse(v);if(j&&Date.now()-(j.t||0)<14*24*3600*1000)return j.reply;}catch(e){}return null;}
/* Ask the AI tutor (exam_* scenarios are free for signed-in learners and
   share the same daily limit). Answers are cached locally for 14 days so
   the same question is never billed twice. */
function askTutor(scenario,prompt,onOk,onErr){
 var ck=aiCached(scenario,prompt);
 if(ck){onOk(ck,true);return;}
 var ep=aiEndpoint(),se=sess();
 if(!ep||!se){onErr('ai_unavailable');return;}
 var body={messages:[{role:'user',content:String(prompt).slice(0,3500)}],level:aiLevel(),scenario:scenario,mode:'check',ui_lang:(function(){try{return (window.__ds&&window.__ds.lang)?window.__ds.lang():'ar';}catch(e){return 'ar';}})()};
 fetch(ep,{method:'POST',headers:{'Content-Type':'application/json','Authorization':'Bearer '+se.access_token,'apikey':(window.SUPABASE_CONFIG&&window.SUPABASE_CONFIG.key)||''},body:JSON.stringify(body)})
 .then(function(r){return r.json().catch(function(){return {};}).then(function(j){return {ok:r.ok,status:r.status,j:j||{}};});})
 .then(function(x){
  if(!x.ok||!x.j.reply){onErr((x.j&&x.j.error)||('http_'+x.status));return;}
  try{ls(aiCacheKey(scenario,prompt),JSON.stringify({t:Date.now(),reply:String(x.j.reply)}));}catch(e){}
  onOk(String(x.j.reply),false);
 }).catch(function(){onErr('network');});
}
function aiErrText(code){
 if(code==='ai_daily_limit'||code==='limit')return 'وصلت حدّك اليومي من المدرس الذكي. تقدر ترجع تكمل بكرة، أو تعتمد على التقييم التقديري الفوري فوق.';
 if(code==='pro_required')return 'المدرس الذكي غير متاح لحسابك حالياً.';
 if(code==='ai_unavailable'||code==='unauthorized')return 'سجّل الدخول أولاً عشان تستخدم المدرس الذكي.';
 if(code==='network')return 'تعذّر الاتصال. تحقّق من الإنترنت وحاول مرة ثانية.';
 return 'المدرس الذكي مشغول حالياً. حاول بعد قليل.';
}
function aiBox(host,scenario,prompt,title,btnLabel){
 var wrap=document.createElement('div');wrap.className='ex-ai';
 wrap.innerHTML='<button type="button" class="ex-btn ghost wide" data-ai="1">🤖 '+(btnLabel||'اسأل المدرس الذكي')+'</button>';
 host.appendChild(wrap);
 var b=wrap.querySelector('[data-ai]');
 b.onclick=function(){
  if(b.disabled)return;b.disabled=true;b.textContent='يفكّر…';
  var out=document.createElement('div');out.className='ex-fb info';out.style.display='none';wrap.appendChild(out);
  askTutor(scenario,prompt,function(reply,cached){
   b.textContent='✅ '+(title||'رد المدرس الذكي');b.disabled=true;
   out.style.display='block';
   out.innerHTML='<b>'+E(title||'رد المدرس الذكي')+'</b>'+(cached?' <small style="opacity:.7">(محفوظ من محاولة سابقة)</small>':'')+'<div class="ex-ai-reply">'+E(String(reply).replace(/\*\*/g,''))+'</div><small style="display:block;opacity:.7;margin-top:6px">رد مولّد بالذكاء الاصطناعي، للمساعدة التعليمية فقط.</small>';
  },function(code){
   b.disabled=false;b.textContent='🤖 إعادة المحاولة';
   out.style.display='block';out.className='ex-fb bad';out.textContent=aiErrText(code);
  });
 };
}
function todayKey(){var d=new Date();return d.getFullYear()+'-'+(d.getMonth()+1)+'-'+d.getDate();}
function testById(id){for(var i=0;i<TESTS.length;i++)if(TESTS[i].id===id)return TESTS[i];return null;}

var css=''+
'.exam-ov{z-index:95!important}.exam-ov .ovb{padding-bottom:calc(90px + var(--safe-b,0px))}'+
'.ex-hero{background:linear-gradient(135deg,#0f766e,#155e75);color:#fff;border-radius:18px;padding:16px 16px 14px;margin-bottom:12px}'+
'.ex-hero h3{margin:0 0 4px;font-size:1.2rem}'+
'.ex-hero p{margin:0;opacity:.92;line-height:1.8;font-size:.92rem}'+
'.ex-hero .ex-scale{display:inline-block;margin-top:8px;background:rgba(255,255,255,.18);border-radius:99px;padding:3px 12px;font-size:.82rem;font-weight:700}'+
'.ex-list{display:grid;grid-template-columns:1fr 1fr;gap:10px}'+
'.ex-tcard{position:relative;text-align:right;border:1px solid var(--line,#d6deea);background:var(--paper,#fff);color:var(--ink,#14202b);border-radius:16px;padding:12px 12px 10px;cursor:pointer;font-family:inherit;display:flex;flex-direction:column;gap:4px;min-height:112px}'+
'.ex-tcard:active{transform:scale(.985)}'+
'.ex-tcard .ex-logo{width:38px;height:38px;border-radius:11px;display:flex;align-items:center;justify-content:center;font-weight:800;font-size:.78rem;color:#fff;letter-spacing:.2px}'+
'.ex-tcard b{font-size:.98rem}'+
'.ex-tcard small{opacity:.75;font-size:.78rem;line-height:1.5}'+
'.ex-tcard .ex-badge{position:absolute;top:10px;inset-inline-end:10px;font-size:.68rem;font-weight:800;background:#dcfce7;color:#166534;border-radius:99px;padding:1px 8px}'+
'.ex-note{border:1px dashed var(--line,#cbd5e1);border-radius:14px;padding:10px 12px;font-size:.82rem;line-height:1.8;opacity:.9;margin:10px 0}'+
'.ex-tabs{display:flex;gap:6px;overflow-x:auto;padding:2px 0 8px;margin-bottom:4px}'+
'.ex-tabs button{flex:none;border:1px solid var(--line,#d6deea);background:var(--paper,#fff);color:var(--ink,#14202b);border-radius:99px;padding:7px 14px;font:inherit;font-size:.86rem;font-weight:700;cursor:pointer}'+
'.ex-tabs button.on{background:var(--accent,#0f766e);color:#fff;border-color:transparent}'+
'.ex-card{border:1px solid var(--line,#d6deea);background:var(--paper,#fff);border-radius:16px;padding:12px 14px;margin:10px 0}'+
'.ex-card h4{margin:0 0 6px;font-size:1rem}'+
'.ex-card p{margin:4px 0;line-height:1.85;font-size:.92rem}'+
'.ex-table{width:100%;border-collapse:collapse;font-size:.86rem;margin-top:6px}'+
'.ex-table td{padding:7px 4px;border-bottom:1px solid var(--line,#e5e7eb);vertical-align:top;line-height:1.6}'+
'.ex-table tr:last-child td{border-bottom:0}'+
'.ex-table td:first-child{font-weight:700;white-space:nowrap;padding-inline-end:10px}'+
'.ex-btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;border:0;border-radius:13px;padding:0 18px;min-height:46px;background:var(--accent,#0f766e);color:#fff;font:inherit;font-weight:700;font-size:.92rem;cursor:pointer}'+
'.ex-btn.ghost{background:transparent;color:var(--ink,#14202b);border:1px solid var(--line,#cbd5e1)}'+
'.ex-btn.wide{width:100%;margin-top:8px}'+
'.ex-btn:disabled{opacity:.5}'+
'.ex-row{display:flex;gap:8px;flex-wrap:wrap;margin-top:8px}'+
'.ex-part{display:flex;align-items:center;gap:10px;border:1px solid var(--line,#d6deea);background:var(--paper,#fff);border-radius:14px;padding:11px 12px;margin:8px 0;cursor:pointer;width:100%;text-align:right;font:inherit;color:var(--ink,#14202b)}'+
'.ex-part .ex-pico{flex:none;width:40px;height:40px;border-radius:12px;display:flex;align-items:center;justify-content:center;font-size:1.05rem;background:rgba(15,118,110,.1)}'+
'.ex-part .ex-ptx{flex:1;min-width:0}'+
'.ex-part .ex-ptx b{display:block;font-size:.95rem}'+
'.ex-part .ex-ptx small{opacity:.72;font-size:.8rem;line-height:1.5}'+
'.ex-part .ex-pdone{flex:none;font-size:.75rem;font-weight:800;color:#166534;background:#dcfce7;border-radius:99px;padding:2px 9px}'+
'.ex-bar{height:8px;background:rgba(128,128,128,.2);border-radius:99px;overflow:hidden;margin-top:6px}'+
'.ex-bar i{display:block;height:100%;background:var(--accent,#0f766e);border-radius:99px}'+
'.ex-q{border:1px solid var(--line,#d6deea);background:var(--paper,#fff);border-radius:16px;padding:14px;margin:10px 0}'+
'.ex-q .ex-qt{font-weight:700;line-height:1.85;margin-bottom:10px;font-size:.98rem}'+
'.ex-q .ex-ctx{direction:ltr;text-align:left;background:rgba(128,128,128,.08);border-radius:12px;padding:11px 12px;line-height:1.9;margin:6px 0 10px;font-size:.95rem}'+
'.ex-opt{display:block;width:100%;text-align:right;border:1.5px solid var(--line,#d6deea);background:var(--paper,#fff);color:var(--ink,#14202b);border-radius:12px;padding:11px 12px;margin:7px 0;font:inherit;font-size:.93rem;line-height:1.6;cursor:pointer}'+
'.ex-opt.ltr{direction:ltr;text-align:left}'+
'.ex-opt.sel{border-color:var(--accent,#0f766e);background:rgba(15,118,110,.08)}'+
'.ex-opt.ok{border-color:#16a34a;background:#dcfce7;color:#14532d}'+
'.ex-opt.bad{border-color:#dc2626;background:#fee2e2;color:#7f1d1d}'+
'.ex-opt:disabled{opacity:1}'+
'.ex-fb{border-radius:12px;padding:10px 12px;margin-top:8px;font-size:.9rem;line-height:1.85}'+
'.ex-fb.ok{background:#dcfce7;color:#14532d}'+
'.ex-fb.bad{background:#fee2e2;color:#7f1d1d}'+
'.ex-fb.info{background:rgba(15,118,110,.08)}'+
'.ex-tok{display:inline-block;border:1px solid var(--line,#cbd5e1);background:var(--paper,#fff);color:var(--ink,#14202b);border-radius:10px;padding:6px 11px;margin:4px;font:inherit;font-size:.92rem;cursor:pointer;direction:ltr}'+
'.ex-tok.used{opacity:.35;pointer-events:none}'+
'.ex-ansline{min-height:46px;border:1.5px dashed var(--line,#cbd5e1);border-radius:12px;padding:8px;margin:6px 0;direction:ltr;text-align:left}'+
'.ex-input{width:100%;box-sizing:border-box;border:1.5px solid var(--line,#d6deea);border-radius:12px;padding:11px 12px;font:inherit;font-size:.95rem;background:var(--paper,#fff);color:var(--ink,#14202b)}'+
'.ex-input.ltr{direction:ltr;text-align:left}'+
'.ex-ta{width:100%;box-sizing:border-box;min-height:130px;border:1.5px solid var(--line,#d6deea);border-radius:12px;padding:11px 12px;font:inherit;font-size:.95rem;line-height:1.8;background:var(--paper,#fff);color:var(--ink,#14202b);direction:ltr;text-align:left}'+
'.ex-match{display:grid;grid-template-columns:1fr 1fr;gap:8px}'+
'.ex-match button{border:1.5px solid var(--line,#d6deea);background:var(--paper,#fff);color:var(--ink,#14202b);border-radius:12px;padding:10px 8px;font:inherit;font-size:.9rem;cursor:pointer;min-height:46px}'+
'.ex-match button.sel{border-color:var(--accent,#0f766e);background:rgba(15,118,110,.08)}'+
'.ex-match button.ok{border-color:#16a34a;background:#dcfce7}'+
'.ex-match button.bad{border-color:#dc2626;background:#fee2e2}'+
'.ex-mockhead{position:sticky;top:0;z-index:5;display:flex;align-items:center;gap:10px;background:var(--bg,#fff);padding:8px 0;margin-bottom:4px;border-bottom:1px solid var(--line,#e5e7eb)}'+
'.ex-clock{font-weight:800;font-size:1.15rem;font-variant-numeric:tabular-nums}'+
'.ex-clock.warn{color:#dc2626}'+
'.ex-prog{font-size:.82rem;opacity:.8}'+
'.ex-partintro{border:1px solid var(--line,#d6deea);border-radius:16px;padding:16px;margin:10px 0;background:var(--paper,#fff)}'+
'.ex-partintro h3{margin:0 0 6px}'+
'.ex-partintro p{margin:4px 0;line-height:1.85;font-size:.92rem}'+
'.ex-score{display:flex;align-items:center;gap:14px;flex-wrap:wrap}'+
'.ex-ring{width:92px;height:92px;border-radius:50%;display:flex;flex-direction:column;align-items:center;justify-content:center;color:#fff;font-weight:800;flex:none}'+
'.ex-ring b{font-size:1.5rem;line-height:1.1}'+
'.ex-ring small{font-size:.68rem;opacity:.9}'+
'.ex-skill{margin:9px 0}'+
'.ex-skill .ex-sk-h{display:flex;justify-content:space-between;font-size:.86rem;font-weight:700;margin-bottom:3px}'+
'.ex-cert{border:3px double #0f766e;border-radius:18px;padding:20px 16px;text-align:center;background:linear-gradient(180deg,#f0fdfa,#fff);margin:10px 0}'+
'.ex-cert h3{margin:4px 0 2px;color:#0f766e}'+
'.ex-cert .ex-seal{width:64px;height:64px;border-radius:50%;margin:0 auto 6px;background:#0f766e;color:#fff;display:flex;align-items:center;justify-content:center;font-size:1.6rem}'+
'.ex-cert small{display:block;margin-top:10px;opacity:.75;line-height:1.7;font-size:.76rem}'+
'.ex-ai{margin-top:8px}'+'.ex-ai-reply{white-space:pre-wrap;line-height:1.95;margin-top:6px;font-size:.9rem}'+'.ex-hide{display:none!important}'+
'#edExamHomeBtn{display:flex;align-items:center;gap:12px;width:100%;box-sizing:border-box;border:1px solid var(--line,#d6deea);background:linear-gradient(135deg,#f0fdfa,#fff);color:var(--ink,#14202b);border-radius:16px;padding:12px 14px;margin:10px 0 4px;font:inherit;text-align:right;cursor:pointer}'+
'#edExamHomeBtn .ex-eic{flex:none;width:46px;height:46px;border-radius:13px;background:#0f766e;color:#fff;display:flex;align-items:center;justify-content:center;font-size:1.3rem}'+
'#edExamHomeBtn b{display:block;font-size:1rem}'+
'#edExamHomeBtn small{display:block;opacity:.75;font-size:.8rem;line-height:1.6}'+
'@media(max-width:350px){.ex-list{grid-template-columns:1fr}}'+
'.ex-mockflag{display:inline-flex;align-items:center;gap:6px;background:#fef3c7;color:#7c2d12;border:1px solid #f59e0b;border-radius:99px;padding:2px 10px;font-size:.78rem;font-weight:800;white-space:nowrap}'+
'.ex-opt.picked{border-color:#0f766e;background:rgba(15,118,110,.12);box-shadow:0 0 0 2px rgba(15,118,110,.35)}'+
'.ex-mocknote{background:#eff6ff;border:1px solid #bfdbfe;color:#1e3a8a;border-radius:12px;padding:10px 12px;font-size:.86rem;line-height:1.8;margin:8px 0}'+
'.ex-mode{display:flex;gap:10px;flex-wrap:wrap;margin:6px 0 2px}'+
'.ex-mode>div{flex:1 1 150px;border:1px solid var(--line,#d6deea);border-radius:14px;padding:10px 12px;background:var(--paper,#fff)}'+
'.ex-mode b{display:block;margin-bottom:3px}'+
'.ex-mode small{display:block;line-height:1.75;font-size:.8rem;opacity:.85}'+
'.ex-tabs button{min-height:44px}'+
'.ex-note{line-height:1.85}';
function injectCss(){if(document.getElementById('ed-exam-css'))return;var s=document.createElement('style');s.id='ed-exam-css';s.textContent=css;document.head.appendChild(s);}

/* ---------- overlay ---------- */
var stack=[];
function openOv(title,sub){
 var el=document.createElement('div');el.className='dsov exam-ov';el.setAttribute('role','dialog');el.setAttribute('aria-modal','true');
 el.innerHTML='<header><button type="button" class="ibtn" data-ex="back" aria-label="رجوع"><svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="m15 18-6-6 6-6"></path></svg></button><h2></h2><span class="sp"></span></header><div class="ovb"></div>';
 el.querySelector('h2').textContent=title;
 var body=el.querySelector('.ovb');
 var api={el:el,body:body,close:function(){el.remove();stack=stack.filter(function(x){return x!==api;});if(!stack.length)document.body.classList.remove('ov-open');if(api.onClose)api.onClose();},setTitle:function(t){el.querySelector('h2').textContent=t;}};
 el.querySelector('[data-ex=back]').onclick=function(){api.close();};
 document.body.appendChild(el);document.body.classList.add('ov-open');stack.push(api);
 body.scrollTop=0;
 return api;
}

/* ---------- home list ---------- */
function openList(){
 var ov=openOv('الاختبارات العالمية');
 if(!TESTS.length){ov.body.innerHTML='<div class="ex-card"><h4>بيانات الاختبارات غير محمّلة</h4><p>تعذّر تحميل أسئلة الاختبارات العالمية الآن. تحقق من اتصالك ثم أعد المحاولة.</p><div class="ex-row"><button type="button" class="ex-btn wide" data-retry="1">إعادة المحاولة</button></div></div>';ov.body.querySelector('[data-retry]').onclick=function(){try{location.reload();}catch(e){}};return;}
 var h='<div class="ex-hero"><h3>🎯 الاختبارات العالمية</h3><p>تدرّب على أشهر اختبارات الإنجليزية الدولية: تتعلم أولاً، ثم تتدرب على كل قسم، ثم تخوض اختباراً تجريبياً موقوتاً، ثم تحصل على تقرير جاهزية يوضح نقاط قوتك وضعفك.</p><span class="ex-scale">قسم مجاني حالياً</span></div>';
 h+='<div class="ex-list">';
 TESTS.forEach(function(t){
  h+='<button type="button" class="ex-tcard" data-ex="test" data-id="'+E(t.id)+'"><span class="ex-logo" style="background:'+E(t.color||'#0f766e')+'">'+E(t.short||t.en.slice(0,4))+'</span><b>'+E(t.ar)+'</b><small>'+E(t.en)+' · '+E(t.time)+'</small></button>';
 });
 h+='</div>';
 h+='<div class="ex-row"><button type="button" class="ex-btn wide" data-ex="summary">📊 تقرير الجاهزية الشامل</button></div>';
 h+='<div class="ex-note">كل الأسئلة هنا أصلية وتمارين محاكية لبنية الاختبارات وأنواع أسئلتها، وليست أسئلة حقيقية مسرّبة. هذا القسم تدريب مستقل من منصة مدار، غير تابع ولا معتمد من أي جهة اختبارات. النتائج تقديرية للتدريب فقط، وليست درجات رسمية ولا شهادات معتمدة دولياً.</div>';
 ov.body.innerHTML=h;
 ov.body.querySelectorAll('[data-ex=test]').forEach(function(b){b.onclick=function(){var id=b.getAttribute('data-id');ov.close();openTest(id);};});
 ov.body.querySelector('[data-ex=summary]').onclick=function(){ov.close();openSummary();};
}

/* ---------- cross-exam readiness summary ---------- */
function openSummary(){
 var ov=openOv('تقرير الجاهزية الشامل');
 var s=st();var rows=[];
 TESTS.forEach(function(t){var h=(s.attempts[t.id]||[]).filter(function(a){return a.kind==='mock';});if(h.length)rows.push({t:t,h:h,last:h[h.length-1]});});
 var h='<div class="ex-hero" style="background:linear-gradient(135deg,#0f766e,#1e3a8a)"><h3>📊 تقرير الجاهزية الشامل</h3><p>ملخص آخر نتائجك في الاختبارات التجريبية كلها: التقدير وفق CEFR، والدرجة التقديرية لكل اختبار، وتطورك بين المحاولات.</p><span class="ex-scale">نتائج تقديرية للتدريب</span></div>';
 if(!rows.length){
  h+='<div class="ex-card"><h4>ما عندك نتائج بعد</h4><p>ابدأ باختبار تجريبي واحد على الأقل من أي اختبار، وبعدها يظهر هنا ملخص جاهزيتك ومقارنة بين الاختبارات.</p></div>';
 } else {
  rows.forEach(function(r){
   var a=r.last;
   var col=a.pct>=80?'#16a34a':a.pct>=60?'#0f766e':a.pct>=40?'#d97706':'#dc2626';
   h+='<div class="ex-card"><div class="ex-score"><div class="ex-ring" style="background:'+col+'"><b>'+E(a.band)+'</b><small>تقديري</small></div><div style="flex:1;min-width:150px"><h4 style="margin:0">'+E(r.t.ar)+'</h4><p style="margin:2px 0">'+E(r.t.en)+'</p><p style="margin:2px 0">آخر محاولة: '+r.last.right+' من '+r.last.total+' ('+r.last.pct+'٪) · CEFR تقديري: <b>'+E(a.cefr)+'</b></p><p style="font-size:.8rem;opacity:.75;margin:2px 0">'+arDate(a.at)+' · '+r.h.length+' محاولة</p></div></div>';
   if(a.skills&&a.skills.length){
    a.skills.forEach(function(sk){h+='<div class="ex-skill"><div class="ex-sk-h"><span>'+E(sk.name)+'</span><span>'+sk.r+'/'+sk.n+' · '+sk.pct+'٪</span></div><div class="ex-bar"><i style="width:'+sk.pct+'%;background:'+(sk.pct>=70?'#16a34a':sk.pct>=45?'#0f766e':'#dc2626')+'"></i></div></div>';});
   }
   if(r.h.length>1){
    h+='<p style="font-size:.82rem;opacity:.8;margin:6px 0 0">التطور: '+r.h.map(function(x){return x.pct+'٪';}).join(' ← ')+'</p>';
   }
   h+='<div class="ex-row"><button type="button" class="ex-btn ghost" data-open-test="'+E(r.t.id)+'">فتح '+E(r.t.short||r.t.ar)+'</button></div></div>';
  });
  h+='<div class="ex-note">هذه النتائج تقديرية ومحسوبة من أسئلة أصلية داخل التطبيق، وليست درجات رسمية ولا تعادل شهادات الاختبارات الدولية.</div>';
 }
 ov.body.innerHTML=h;
 ov.body.querySelectorAll('[data-open-test]').forEach(function(b){b.onclick=function(){var id=b.getAttribute('data-open-test');ov.close();openTest(id);};});
}

/* ---------- test page ---------- */
function openTest(id){
 var t=testById(id);if(!t){toast('الاختبار غير متاح');return;}
 cur=t;
 var ov=openOv(t.ar+' · '+t.en);
 var tab='overview';
 function paint(){
  var s=st();var hist=(s.attempts[id]||[]);
  var h='<div class="ex-hero" style="background:linear-gradient(135deg,'+E(t.color||'#0f766e')+',#1e3a8a)"><h3>'+E(t.en)+'</h3><p>'+E(t.about)+'</p><span class="ex-scale">'+E(t.scaleLabel)+'</span></div>';
  h+='<div class="ex-tabs">'+
   '<button type="button" data-tab="overview" class="'+(tab==='overview'?'on':'')+'">نظرة عامة</button>'+
   '<button type="button" data-tab="practice" class="'+(tab==='practice'?'on':'')+'">تدرّب</button>'+
   '<button type="button" data-tab="mock" class="'+(tab==='mock'?'on':'')+'">محاكاة</button>'+
   '<button type="button" data-tab="report" class="'+(tab==='report'?'on':'')+'">تقريري</button>'+
   '</div><div id="exTab"></div>';
  ov.body.innerHTML=h;
  ov.body.querySelectorAll('.ex-tabs button').forEach(function(b){b.onclick=function(){tab=b.getAttribute('data-tab');paint();};});
  var el=ov.body.querySelector('#exTab');
  if(tab==='overview')paintOverview(el,t);
  else if(tab==='practice')paintPractice(el,t);
  else if(tab==='mock')paintMock(el,t);
  else paintReport(el,t,hist);
  ov.body.scrollTop=0;
 }
 ov.el.querySelector('[data-ex=back]').onclick=function(){ov.close();cur=null;if(!stack.length)openList();};
 paint();
}

function paintOverview(el,t){
 var h='<div class="ex-card"><h4>عن الاختبار</h4><p>'+E(t.about)+'</p>';
 if(t.format&&t.format.length){
  h+='<table class="ex-table">';
  t.format.forEach(function(r){h+='<tr><td>'+E(r[0])+'</td><td>'+E(r[1])+'</td></tr>';});
  h+='</table>';
 }
 h+='</div>';
 if(t.skills&&t.skills.length){
  h+='<div class="ex-card"><h4>المهارات التي يقيسها</h4><p>'+E(t.skills.join(' · '))+'</p></div>';
 }
 if(t.tips&&t.tips.length){
  h+='<div class="ex-card"><h4>نصائح واستراتيجيات</h4>';
  t.tips.forEach(function(x){h+='<p>• '+E(x)+'</p>';});
  h+='</div>';
 }
 if(t.scaleNote)h+='<div class="ex-note">'+E(t.scaleNote)+'</div>';
 h+='<div class="ex-row"><button type="button" class="ex-btn" data-go="practice">تدرّب الآن</button><button type="button" class="ex-btn ghost" data-go="mock">ابدأ المحاكاة</button></div>'+'<div class="ex-mode"><div><b>وضع تدرّب</b><small>تغذية فورية وشرح بعد كل سؤال، وأخطاؤك تُحفظ في دفترك. مناسب للتعلم أولاً.</small></div><div><b>وضع محاكاة</b><small>مؤقت وأقسام بترتيب الاختبار، بلا صح/خطأ ولا شرح ولا نتيجة حتى التسليم.</small></div></div>';
 el.innerHTML=h;
 el.querySelectorAll('[data-go]').forEach(function(b){b.onclick=function(){
  var tabs=document.querySelectorAll('.ex-tabs button');for(var i=0;i<tabs.length;i++)if(tabs[i].getAttribute('data-tab')===b.getAttribute('data-go'))tabs[i].click();
 };});
}

function paintPractice(el,t){
 var s=st();var done=(s.attempts[t.id]||[]);
 var h='<div class="ex-card"><h4>تدرّب على أقسام الاختبار</h4><p>اختر قسماً وابدأ تدريبات قصيرة بأنواع الأسئلة نفسها. بعد كل سؤال يظهر الشرح فوراً، والأخطاء تنحفظ في دفترك.</p></div>';
 t.sections.forEach(function(sec){
  var d=(sec.drills||[]);
  h+='<button type="button" class="ex-part" data-sec="'+E(sec.id)+'"><span class="ex-pico">'+E(sec.icon||'📘')+'</span><span class="ex-ptx"><b>'+E(sec.name)+'</b><small>'+E(sec.intro)+'</small></span><span class="ex-pdone">'+d.length+' أسئلة</span></button>';
 });
 el.innerHTML=h;
 el.querySelectorAll('[data-sec]').forEach(function(b){b.onclick=function(){
  var sec=t.sections.filter(function(x){return x.id===b.getAttribute('data-sec');})[0];
  openDrill(t,sec);
 };});
}

function paintMock(el,t){
 var s=st();var hist=(s.attempts[t.id]||[]).filter(function(a){return a.kind==='mock';});
 var h='<div class="ex-card"><h4>محاكاة الاختبار</h4><p>اختبار تجريبي موقوت يحاكي ترتيب أقسام '+E(t.en)+' وتعليماته وأنواع أسئلته. تجيب عن كل قسم ثم ينتقل تلقائياً للقسم التالي، وإذا انتهى الوقت يُسلَّم تلقائياً.</p></div>';
 (t.mocks||[]).forEach(function(m){
  h+='<div class="ex-card"><h4>'+E(mockTitle(m))+'</h4><p>'+E(m.desc||'')+'</p><p><b>'+m.minutes+' دقيقة</b> · '+m.parts.length+' أقسام · '+countItems(m)+' سؤالاً</p><button type="button" class="ex-btn wide" data-mock="'+E(m.id)+'">ابدأ الآن</button></div>';
 });
 if(hist.length)h+='<div class="ex-note">آخر محاولة: '+E(hist[hist.length-1].band)+' · '+arDate(hist[hist.length-1].at)+'</div>';
 h+='<div class="ex-note">وضع المحاكاة: لا يظهر التصحيح ولا الشرح ولا النتيجة أثناء الاختبار — النتيجة تظهر بعد التسليم فقط. أسئلة الكتابة والتحدث لا تُحتسب في النسبة.</div>';
 h+='<div class="ex-note">هذا تدريب مستقل من منصة مدار، غير تابع ولا معتمد من أي جهة اختبارات دولية. النتائج تقديرية ومحسوبة من إجاباتك داخل التطبيق، وقد تختلف عن درجتك في الاختبار الرسمي.</div>';
 el.innerHTML=h;
 el.querySelectorAll('[data-mock]').forEach(function(b){b.onclick=function(){
  var m=t.mocks.filter(function(x){return x.id===b.getAttribute('data-mock');})[0];
  startMock(t,m);
 };});
}
function countItems(m){var n=0;m.parts.forEach(function(p){n+=p.items.length;});return n;}

function paintReport(el,t,hist){
 var h='';
 if(!hist.length){
  h+='<div class="ex-card"><h4>ما عندك تقرير بعد</h4><p>خض اختباراً تجريبياً أولاً وسيظهر هنا تقرير الجاهزية: تقدير مستواك وفق CEFR، وأداؤك في كل مهارة، ونقاط القوة والضعف، والدروس المقترحة من منهجك.</p><button type="button" class="ex-btn wide" data-go="mock">اذهب للمحاكاة</button></div>';
  el.innerHTML=h;el.querySelector('[data-go]').onclick=function(){var tabs=document.querySelectorAll('.ex-tabs button');for(var i=0;i<tabs.length;i++)if(tabs[i].getAttribute('data-tab')==='mock')tabs[i].click();};
  return;
 }
 var last=hist[hist.length-1];
 h+=renderReportHtml(t,last,true);
 if(hist.length>1){
  h+='<div class="ex-card"><h4>محاولاتك السابقة</h4><table class="ex-table">';
  hist.slice().reverse().forEach(function(a){
   h+='<tr><td>'+arDate(a.at)+'</td><td>'+E(a.kind==='mock'?'تجريبي':'تدريب')+' · '+E(a.band)+' · '+a.pct+'٪</td></tr>';
  });
  h+='</table></div>';
 }
 el.innerHTML=h;
 bindReport(el,t);
}

/* ---------- answer checking ---------- */
function norm(s){return String(s||'').toLowerCase().replace(/[’‘]/g,"'").replace(/[^a-z0-9' ]+/g,' ').replace(/\s+/g,' ').trim();}
function normAr(s){return String(s||'').replace(/[ً-ٰ]/g,'').replace(/[أإآ]/g,'ا').replace(/ى/g,'ي').replace(/ة/g,'ه').replace(/\s+/g,' ').trim();}

function writeStats(txt){
 var t=String(txt||'').trim();var words=t?t.split(/\s+/).filter(function(w){return /[A-Za-z0-9']/.test(w);}):[];
 var sents=t.split(/[.!?]+/).map(function(s){return s.trim();}).filter(Boolean);
 var lower=words.map(function(w){return w.toLowerCase().replace(/[^a-z']/g,'');});
 var uniq={};lower.forEach(function(w){if(w)uniq[w]=1;});
 var long=words.filter(function(w){return w.length>=8;}).length;
 var errs=[];
 if(/\bi\b/.test(t.replace(/\bI\b/g,''))||/(^|[.!?]\s+)i\s/.test(t))errs.push('الحرف I يجب أن يكون كبيراً دائماً.');
 if(/\ba\s+[aeiou]/i.test(t))errs.push('استخدم an قبل الكلمات التي تبدأ بحرف صوتي (a apple ← an apple).');
 if(/\b(dont|cant|wont|didnt|doesnt|isnt|arent|wasnt|werent|couldnt|shouldnt|wouldnt|havent|hasnt)\b/i.test(t))errs.push('لا تنسَ الفاصلة العليا في الاختصارات: don\'t, can\'t, didn\'t …');
 if(/\b(\w+)\s+\1\b/i.test(t))errs.push('فيه كلمة مكررة مرتين متتاليتين.');
 if(/[a-z]/.test(t)&&!/^[A-Z]/.test(t.trim()))errs.push('ابدأ الفقرة بحرف كبير.');
 if(!/[.!?]$/.test(t.trim())&&words.length>4)errs.push('أنهِ الجملة بعلامة ترقيم.');
 var variety=words.length?Object.keys(uniq).length/words.length:0;
 var avg=sents.length?words.length/sents.length:0;
 return {words:words.length,sents:sents.length,variety:variety,avg:avg,long:long,errs:errs};
}
function heuristicScore(txt,minWords){
 var w=writeStats(txt);if(!w.words)return {score:0,fb:w,note:'لم تكتب شيئاً.'};
 var s=0;
 var lenRatio=Math.min(1,w.words/Math.max(20,minWords||40));s+=0.45*lenRatio;
 s+=0.2*Math.min(1,w.variety/0.55);
 s+=0.15*(w.avg>=7&&w.avg<=22?1:0.5);
 s+=0.2*Math.max(0,1-w.errs.length*0.25);
 var note='';
 if(w.words<Math.max(20,minWords||40))note='النص قصير؛ حاول تكتب '+Math.max(20,minWords||40)+' كلمة على الأقل.';
 else if(w.errs.length)note='راجع الملاحظات تحت وحاول تتجنبها في المحاولة الجاية.';
 else note='طول جيد وترابط واضح.';
 return {score:Math.max(0,Math.min(1,s)),fb:w,note:note};
}

function buildAiPrompt(scn,item,ans){
 var exam=(cur&&cur.ar)?cur.ar:'اختبار دولي';
 if(scn==='exam_writing'){
  return 'أنا أتدرب على قسم الكتابة في '+exam+'. صحّح إجابتي وقيّمها تقييمًا تقديريًا (النتيجة من 100).\nاكتب بالعربية بهذه العناوين بهذا الترتيب وكل عنوان في سطر:\nالنتيجة: <رقم>/100\nنقاط القوة:\nالأخطاء: (اقتبس كل خطأ ثم التصحيح ثم السبب باختصار)\nنسخة محسّنة: (بالإنجليزية فقط)\nنصيحة للاختبار:\nالسؤال:\n'+(item.q||'')+'\nإجابتي:\n'+(ans||'');
 }
 if(scn==='exam_speaking'){
  return 'أنا أتدرب على قسم المحادثة في '+exam+'. هذه إجابتي مكتوبة كما قلتها. قيّمها تقييمًا تقديريًا (النتيجة من 100) وركّز على الطلاقة والترابط والمفردات والنطق من الكتابة. اكتب بالعربية بهذه العناوين:\nالنتيجة: <رقم>/100\nنقاط القوة:\nالأخطاء: (اقتبس كل خطأ ثم التصحيح ثم السبب)\nنسخة أفضل: (بالإنجليزية فقط)\nنصيحة للاختبار:\nالسؤال:\n'+(item.q||'')+'\nإجابتي:\n'+(ans||'');
 }
 return '';
}
/* ---------- item rendering (shared by drills and mocks) ---------- */
/* ctx: {onAnswer(item, correct), showFeedback:bool} */
function renderItem(host,item,ctx){
 var wrap=document.createElement('div');wrap.className='ex-q';
 var MOCK=!!(ctx&&ctx.mock);
 var h='';
 if(item.type==='listen'){
  h+='<div class="ex-qt">🎧 '+E(item.q)+'</div>'+
     '<div class="ex-row"><button type="button" class="ex-btn ghost" data-play="1">▶ تشغيل المقطع</button>'+(MOCK?'':'<button type="button" class="ex-btn ghost" data-reveal="1">عرض النص</button>')+'</div>'+
     '<div class="ex-ctx ex-hide" data-script>'+E(item.t)+'</div>';
  h+=optsHtml(item);
 } else if(item.type==='mcq'){
  h+='<div class="ex-qt">'+E(item.q)+'</div>'+(item.ctx?'<div class="ex-ctx">'+E(item.ctx)+'</div>':'')+optsHtml(item);
 } else if(item.type==='tf'){
  h+='<div class="ex-qt">'+E(item.q)+'</div>'+(item.ctx?'<div class="ex-ctx">'+E(item.ctx)+'</div>':'')+
     '<button type="button" class="ex-opt" data-tf="1">صحيح · True</button><button type="button" class="ex-opt" data-tf="0">خطأ · False</button>';
 } else if(item.type==='gap'){
  h+='<div class="ex-qt">'+E(item.q)+'</div>'+(item.ctx?'<div class="ex-ctx">'+E(item.ctx)+'</div>':'')+
     '<input type="text" class="ex-input ltr" autocomplete="off" autocapitalize="off" spellcheck="false" placeholder="اكتب الكلمة الناقصة"><div class="ex-row"><button type="button" class="ex-btn" data-check="1">تحقق</button></div>';
 } else if(item.type==='order'){
  var words=String(item.s).split(/\s+/);
  var shuf=words.slice();for(var i=shuf.length-1;i>0;i--){var j=Math.floor(Math.random()*(i+1));var tmp=shuf[i];shuf[i]=shuf[j];shuf[j]=tmp;}
  if(shuf.join(' ')===words.join(' ')&&shuf.length>1){var f=shuf.shift();shuf.push(f);}
  h+='<div class="ex-qt">'+E(item.q||'رتّب الكلمات لتكوين جملة صحيحة')+'</div><div class="ex-ansline" data-ans></div><div data-pool>';
  shuf.forEach(function(w,k){h+='<button type="button" class="ex-tok" data-w="'+E(w)+'">'+E(w)+'</button>';});
  h+='</div><div class="ex-row"><button type="button" class="ex-btn ghost" data-clear="1">مسح</button><button type="button" class="ex-btn" data-check="1">تحقق</button></div>';
 } else if(item.type==='match'){
  var left=item.pairs.map(function(p,k){return {t:p[0],k:k};});
  var right=item.pairs.map(function(p,k){return {t:p[1],k:k};}).sort(function(){return Math.random()-0.5;});
  h+='<div class="ex-qt">'+E(item.q||'طابق الكلمة الإنجليزية بمعناها')+'</div><div class="ex-match"><div data-left>';
  left.forEach(function(x){h+='<button type="button" data-side="l" data-k="'+x.k+'">'+E(x.t)+'</button>';});
  h+='</div><div data-right>';
  right.forEach(function(x){h+='<button type="button" data-side="r" data-k="'+x.k+'">'+E(x.t)+'</button>';});
  h+='</div></div><div class="ex-row"><button type="button" class="ex-btn" data-check="1">تحقق</button></div>';
 } else if(item.type==='write'){
  h+='<div class="ex-qt">✍️ '+E(item.q)+'</div><div class="ex-note">'+E(item.hint||('اكتب '+(item.min||80)+' كلمة على الأقل.'))+'</div><textarea class="ex-ta" placeholder="Write your answer here…"></textarea><div class="ex-row"><button type="button" class="ex-btn" data-check="1">'+(MOCK?'حفظ الإجابة':'صحّح إجابتي')+'</button></div>';
 } else if(item.type==='speak'){
  h+='<div class="ex-qt">🗣️ '+E(item.q)+'</div><div class="ex-note">'+E(item.hint||'جاوب بصوت عالٍ في 30–60 ثانية، ثم اكتب هنا أهم ما قلته لتقييم تقديري.')+'</div><textarea class="ex-ta" placeholder="Type what you said…"></textarea><div class="ex-row"><button type="button" class="ex-btn" data-check="1">'+(MOCK?'حفظ الإجابة':'قيّم إجابتي')+'</button></div>';
 }
 h+='<div data-fb></div>';
 wrap.innerHTML=h;
 host.appendChild(wrap);
 var fb=wrap.querySelector('[data-fb]');
 var answered=false;

 function finish(correct,correctText,why){
  if(answered)return;answered=true;
  if(MOCK){
   /* وضع المحاكاة: لا تصحيح ولا إجابة صحيحة ولا شرح قبل التسليم */
   fb.innerHTML='<div class="ex-fb info">✓ تم حفظ إجابتك — لا تظهر النتيجة قبل التسليم.</div>';
   var mockOk=(item.type==='write'||item.type==='speak')?null:!!correct;
   if(ctx&&ctx.onAnswer)ctx.onAnswer(item,mockOk);
   return;
  }
  var cls=correct?'ok':'bad';
  var fh='<div class="ex-fb '+cls+'"><b>'+(correct?'✅ إجابة صحيحة':'❌ إجابة غير صحيحة')+'</b>';
  if(!correct&&correctText)fh+='<br>الإجابة الصحيحة: <b>'+E(correctText)+'</b>';
  if(why)fh+='<br>'+E(why);
  fh+='</div>';
  fb.innerHTML=fh;
  if(item.type==='write'||item.type==='speak'){
   var res=heuristicScore(item.type==='write'?wrap.querySelector('textarea').value:wrap.querySelector('textarea').value,item.min||40);
   var w=res.fb;
   var extra='<div class="ex-fb info"><b>تقييم تقديري: '+Math.round(res.score*100)+'٪</b><br>'+
    'الكلمات: '+w.words+' · الجمل: '+w.sents+' · تنوع المفردات: '+Math.round(w.variety*100)+'٪<br>'+E(res.note);
   if(w.errs.length){extra+='<br><b>ملاحظات:</b>';w.errs.forEach(function(x){extra+='<br>• '+E(x);});}
   if(item.model)extra+='<br><b>نموذج إجابة:</b><div class="ex-ctx" style="margin-top:6px">'+E(item.model)+'</div>';
   extra+='</div>';
   fb.innerHTML+=extra;
   var ansTxt=String(wrap.querySelector('textarea').value||'').slice(0,1200);
   var scn=item.type==='write'?'exam_writing':'exam_speaking';
   var pr=buildAiPrompt(scn,item,ansTxt);
   if(pr)aiBox(fb,scn,pr,'ملاحظات المدرس الذكي',item.type==='write'?'🤖 صحّح كتابتي مع المدرس الذكي':'🤖 قيّم محادثتي مع المدرس الذكي');
  }
  if(ctx&&ctx.onAnswer)ctx.onAnswer(item,correct);
  if(ctx&&ctx.auto&&(item.type==='mcq'||item.type==='tf'||item.type==='listen'||item.type==='gap')){/* advance handled by parent */}
 }
 function disableOpts(){wrap.querySelectorAll('button.ex-opt').forEach(function(b){b.disabled=true;});}

 if(item.type==='listen'){
  wrap.querySelector('[data-play]').onclick=function(){speak(item.t);};
  var revBtn=wrap.querySelector('[data-reveal]');if(revBtn)revBtn.onclick=function(){var s=wrap.querySelector('[data-script]');s.classList.toggle('ex-hide');};
 }
 wrap.querySelectorAll('button.ex-opt').forEach(function(b){
  b.onclick=function(){
   if(answered)return;disableOpts();
   var ok=false;
   if(item.type==='tf'){ok=(b.getAttribute('data-tf')==='1')===!!item.a;}
   else{ok=Number(b.getAttribute('data-i'))===item.a;}
   if(MOCK){b.classList.add('picked');finish(ok,'',item.why);return;}
   wrap.querySelectorAll('button.ex-opt').forEach(function(x){
    if(item.type==='tf'){if((x.getAttribute('data-tf')==='1')===!!item.a)x.classList.add('ok');}
    else if(Number(x.getAttribute('data-i'))===item.a)x.classList.add('ok');
   });
   if(!ok)b.classList.add('bad');
   var ct=item.type==='tf'?(item.a?'صحيح · True':'خطأ · False'):(item.o&&item.o[item.a]);
   finish(ok,ct,item.why);
  };
 });
 var chk=wrap.querySelector('[data-check]');
 if(chk)chk.onclick=function(){
  if(answered)return;
  if(item.type==='gap'){
   var v=wrap.querySelector('input').value;
   var acc=[].concat(item.a||[]).concat(item.alt||[]).map(norm);
   var ok=acc.indexOf(norm(v))>=0;
   chk.disabled=true;finish(ok,item.a&&item.a[0],item.why);
  } else if(item.type==='order'){
   var built=wrap.querySelector('[data-ans]').textContent;
   var ok2=norm(built)===norm(item.s);
   chk.disabled=true;finish(ok2,item.s,item.why);
  } else if(item.type==='match'){
   var allok=true;wrap.querySelectorAll('[data-side=l]').forEach(function(lb){
    var k=lb.getAttribute('data-k');var pair=wrap.querySelector('[data-side=r][data-k="'+k+'"]');
    var chosen=pair&&pair.getAttribute('data-picked');
    if(chosen==='1'){if(!MOCK){lb.classList.add('ok');pair.classList.add('ok');}}else{allok=false;if(!MOCK)lb.classList.add('bad');}
   });
   chk.disabled=true;finish(allok,'',item.why);
  } else if(item.type==='write'||item.type==='speak'){
   var txt=wrap.querySelector('textarea').value;
   if(!txt.trim()){toast('اكتب إجابتك أولاً');return;}
   chk.disabled=true;finish(true,'',item.why);
  }
 };
 if(item.type==='order'){
  var ansBox=wrap.querySelector('[data-ans]');
  wrap.querySelectorAll('.ex-tok').forEach(function(tok){
   tok.onclick=function(){
    if(answered)return;tok.classList.add('used');
    var sp=ansBox.textContent?document.createTextNode(' '):null;
    if(sp)ansBox.appendChild(sp);
    ansBox.appendChild(document.createTextNode(tok.getAttribute('data-w')));
   };
  });
  wrap.querySelector('[data-clear]').onclick=function(){if(answered)return;ansBox.textContent='';wrap.querySelectorAll('.ex-tok').forEach(function(t){t.classList.remove('used');});};
 }
 if(item.type==='match'){
  var selL=null;
  wrap.querySelectorAll('[data-side=l]').forEach(function(b){b.onclick=function(){
   if(answered)return;wrap.querySelectorAll('[data-side=l]').forEach(function(x){x.classList.remove('sel');});b.classList.add('sel');selL=b;
  };});
  wrap.querySelectorAll('[data-side=r]').forEach(function(b){b.onclick=function(){
   if(answered||!selL)return;
   var prev=wrap.querySelector('[data-side=r][data-picked="1"]');
   if(prev){prev.removeAttribute('data-picked');prev.classList.remove('sel');}
   b.setAttribute('data-picked','1');b.classList.add('sel');selL.classList.remove('sel');selL=null;
  };});
 }
 return wrap;
}
function optsHtml(item){
 var h='';
 (item.o||[]).forEach(function(o,i){h+='<button type="button" class="ex-opt ltr" data-i="'+i+'">'+E(o)+'</button>';});
 return h;
}

/* ---------- drill runner ---------- */
function openDrill(t,sec){
 var ov=openOv(sec.name+' · تدريب');
 var idx=0,right=0,total=sec.drills.length,miss=[];
 function paint(){
  if(idx>=total){done();return;}
  var it=sec.drills[idx];
  ov.body.innerHTML='<div class="ex-mockhead"><span class="ex-prog">سؤال '+(idx+1)+' من '+total+'</span><span style="margin-inline-start:auto" class="ex-prog">صحيحة: '+right+'</span></div><div id="exQ"></div>';
  var host=ov.body.querySelector('#exQ');
  var item=Object.assign({},it,{skill:sec.name});
  renderItem(host,item,{onAnswer:function(itm,ok){
   if(ok)right++;
   try{var EB=window.__edErrBook;if(!ok&&EB&&typeof EB.add==='function'){var txt=String(itm.q||itm.s||'').trim();var ans=itm.type==='mcq'?String(itm.o[itm.a]):(itm.type==='order'?String(itm.s):String((itm.a&&itm.a[0])||(itm.type==='tf'?(itm.a?'True':'False'):'')));if(txt&&ans)EB.add({kind:'mc',text:txt,options:itm.type==='mcq'?itm.o:null,answer:ans,why:itm.why||'',src:'exam'});}}catch(e){}
   var nxt=document.createElement('button');nxt.type='button';nxt.className='ex-btn wide';nxt.textContent=(idx+1<total?'السؤال التالي':'عرض النتيجة');
   nxt.onclick=function(){idx++;paint();};
   ov.body.querySelector('#exQ').appendChild(nxt);
   if(itm.type==='mcq'||itm.type==='tf'||itm.type==='listen'||itm.type==='gap')setTimeout(function(){if(nxt.parentNode&&!ov.el.parentNode)return;},10);
  }});
  ov.body.scrollTop=0;
 }
 function done(){
  var p=Math.round(100*right/total);
  try{if(typeof window.__edRecordXp==='function')window.__edRecordXp(10,'exam-practice');}catch(e){}
  var h='<div class="ex-card" style="text-align:center"><h4>انتهى التدريب</h4><p style="font-size:1.1rem"><b>'+right+' من '+total+'</b> ('+p+'٪)</p><div class="ex-bar"><i style="width:'+p+'%"></i></div><div class="ex-row" style="justify-content:center"><button type="button" class="ex-btn" data-again="1">أعد التدريب</button><button type="button" class="ex-btn ghost" data-close="1">رجوع</button></div></div>';
  ov.body.innerHTML=h;
  ov.body.querySelector('[data-again]').onclick=function(){idx=0;right=0;paint();};
  ov.body.querySelector('[data-close]').onclick=function(){ov.close();};
 }
 paint();
}

/* ---------- mock runner ---------- */
function mockTitle(m){return String((m&&m.name)||'').replace(/^الاختبار التجريبي/,'محاكاة');}
function startMock(t,m){
 var ov=openOv(mockTitle(m));
 /* timed mock = lesson-like mode: the shell hides the bottom nav while it runs */
 try{document.body.classList.add('ed-mock-live');ov.onClose=function(){document.body.classList.remove('ed-mock-live');};}catch(e){}
 var parts=m.parts,pi=0,ii=0;
 var answers={},items=[],order=[];
 parts.forEach(function(p,pidx){p.items.forEach(function(it,idx){items.push({part:p,partIdx:pidx,idx:idx,it:it});});});
 var total=items.length;
 var totalSec=(m.minutes||20)*60,left=totalSec;
 var finished=false,timer=null;
 var perPartSec=[];parts.forEach(function(p){perPartSec.push(Math.max(30,Math.round(totalSec*p.items.length/total)));});
 var partLeft=perPartSec[0];
 var head=null;
 function tick(){
  if(finished)return;
  left--;partLeft--;
  if(head){var c=head.querySelector('.ex-clock');if(c){c.textContent=fmt(partLeft);c.classList.toggle('warn',partLeft<=60);}
   var p=head.querySelector('.ex-prog');if(p)p.textContent='القسم '+(pi+1)+' من '+parts.length+' · '+fmt(left)+' متبقٍ';}
  if(partLeft<=0){nextPart(true);}
  else if(left<=0){finish(true);}
 }
 function startTimer(){if(timer)clearInterval(timer);timer=setInterval(tick,1000);}
 function stopTimer(){if(timer){clearInterval(timer);timer=null;}}

 function partIntro(){
  stopTimer();
  var p=parts[pi];
  var ins=String(p.instructions||'').replace(/\s*يمكنك عرض النص بعد المحاولة\.?/,' النص غير متاح أثناء المحاكاة.');
  ov.body.innerHTML='<div class="ex-partintro"><span class="ex-mockflag">وضع المحاكاة</span><h3>'+E(p.name)+'</h3><p>'+E(ins)+'</p><p><b>'+p.items.length+' أسئلة</b> · <b>'+fmt(perPartSec[pi])+'</b></p><p class="ex-prog">القسم '+(pi+1)+' من '+parts.length+'</p><p class="ex-mocknote">لن يظهر التصحيح ولا الشرح ولا أي عدد صحيح أثناء المحاكاة؛ النتيجة تظهر بعد التسليم فقط.</p><button type="button" class="ex-btn wide" data-begin="1">ابدأ هذا القسم</button></div>';
  ov.body.querySelector('[data-begin]').onclick=function(){partLeft=perPartSec[pi];startTimer();renderQ();};
 }
 function renderQ(){
  var p=parts[pi];
  if(ii>=p.items.length){nextPart(false);return;}
  var item=p.items[ii];
  ov.body.innerHTML='<div class="ex-mockhead"><span class="ex-clock">'+fmt(partLeft)+'</span><span class="ex-prog">'+E(p.name)+' · سؤال '+(ii+1)+' من '+p.items.length+'</span><span class="ex-mockflag" style="margin-inline-start:auto">وضع المحاكاة</span><button type="button" class="ex-btn ghost" style="min-height:38px;padding:0 12px" data-skip="1">تخطي</button></div><div id="exQ"></div>';
  head=ov.body.querySelector('.ex-mockhead');
  var host=ov.body.querySelector('#exQ');
  var it=Object.assign({},item,{skill:p.skill||p.name});
  var key=pi+':'+ii;
  var w=renderItem(host,it,{mock:true,onAnswer:function(itm,ok){
   answers[key]={ok:ok,type:itm.type,ungraded:(ok===null)};
   var nxt=document.createElement('button');nxt.type='button';nxt.className='ex-btn wide';nxt.textContent=(ii+1<p.items.length?'السؤال التالي':'القسم التالي');
   nxt.onclick=function(){ii++;renderQ();};
   host.appendChild(nxt);
  }});
  ov.body.querySelector('[data-skip]').onclick=function(){answers[key]={ok:false,skipped:true,type:it.type};ii++;renderQ();};
  ov.body.scrollTop=0;
 }
 function nextPart(timeUp){
  ii=0;pi++;
  if(pi>=parts.length){finish(false);return;}
  if(timeUp)toast('انتهى وقت القسم، انتقلنا للقسم التالي');
  partIntro();
 }
 function finish(timeUp){
  if(finished)return;finished=true;stopTimer();
  var res=grade(t,m,parts,items,answers);
  res.kind='mock';res.at=Date.now();res.timeUp=!!timeUp;res.mins=Math.max(1,Math.round((totalSec-left)/60));
  var s=st();if(!s.attempts[t.id])s.attempts[t.id]=[];s.attempts[t.id].push(res);persist(s);
  try{if(typeof window.__edRecordXp==='function')window.__edRecordXp(Math.round(20+res.pct/2),'exam-mock');}catch(e){}
  ov.close();showReport(t,res);
 }
 function confirmClose(){
  if(finished){ov.close();return;}
  if(confirm('إذا خرجت الآن لن تُحفظ المحاولة. تريد الخروج؟')){stopTimer();finished=true;ov.close();}
 }
 var _prevClose=ov.onClose;ov.onClose=function(){if(timer){clearInterval(timer);timer=null;}if(typeof _prevClose==='function'){try{_prevClose();}catch(e){}}};
 var oldBack=ov.el.querySelector('[data-ex=back]');oldBack.onclick=confirmClose;
 partIntro();
}

/* ---------- grading ---------- */
function grade(t,m,parts,items,answers){
 var bySkill={},right=0,total=0,ungraded=0;
 items.forEach(function(x,i){
  var key=x.partIdx+':'+x.idx;
  var a=answers[key];
  var skill=x.part.skill||x.part.name;
  if(!bySkill[skill])bySkill[skill]={r:0,n:0};
  if(a&&a.ungraded){ungraded++;return;}
  bySkill[skill].n++;total++;
  if(a&&a.ok){bySkill[skill].r++;right++;}
 });
 var pct=total?Math.round(100*right/total):0;
 var band=bandFor(t,pct);
 var cefr=cefrFor(pct);
 var skills=Object.keys(bySkill).map(function(k){return {name:k,pct:bySkill[k].n?Math.round(100*bySkill[k].r/bySkill[k].n):0,r:bySkill[k].r,n:bySkill[k].n};}).filter(function(x){return x.n>0;});
 skills.sort(function(a,b){return b.pct-a.pct;});
 return {test:t.id,mock:m.id,mockName:mockTitle(m),pct:pct,right:right,total:total,ungraded:ungraded,band:band,cefr:cefr,skills:skills,at:Date.now()};
}
function bandFor(t,pct){
 var b=t.bands||[];var out=b.length?b[0][1]:String(pct)+'٪';
 for(var i=0;i<b.length;i++)if(pct>=b[i][0])out=b[i][1];
 return out;
}
function cefrFor(pct){
 if(pct>=92)return 'C2';if(pct>=80)return 'C1';if(pct>=66)return 'B2';if(pct>=50)return 'B1';if(pct>=33)return 'A2';return 'A1';
}

function renderReportHtml(t,r,full){
 var col=r.pct>=80?'#16a34a':r.pct>=60?'#0f766e':r.pct>=40?'#d97706':'#dc2626';
 var h='<div class="ex-card"><div class="ex-score"><div class="ex-ring" style="background:'+col+'"><b>'+E(r.band)+'</b><small>تقديري</small></div><div style="flex:1;min-width:160px"><h4 style="margin:0">'+E(t.ar)+' · '+E(r.mockName||'')+'</h4><p>'+r.right+' من '+r.total+' ('+r.pct+'٪) · المستوى التقديري وفق CEFR: <b>'+E(r.cefr)+'</b></p><p style="font-size:.8rem;opacity:.75">'+arDate(r.at)+'</p></div></div></div>';
 if(r.ungraded)h+='<div class="ex-note">أسئلة الكتابة والتحدث ('+r.ungraded+') غير محتسبة في النسبة لأن تصحيحها آلي تقديري؛ تدرّب عليها في تبويب «تدرّب» لتحصل على ملاحظات فورية.</div>';
 h+='<div class="ex-card"><h4>أداؤك في كل مهارة</h4>';
 r.skills.forEach(function(s){
  h+='<div class="ex-skill"><div class="ex-sk-h"><span>'+E(s.name)+'</span><span>'+s.r+'/'+s.n+' · '+s.pct+'٪</span></div><div class="ex-bar"><i style="width:'+s.pct+'%;background:'+(s.pct>=70?'#16a34a':s.pct>=45?'#0f766e':'#dc2626')+'"></i></div></div>';
 });
 h+='</div>';
 var strong=r.skills.filter(function(s){return s.pct>=70;}),weak=r.skills.filter(function(s){return s.pct<60;});
 h+='<div class="ex-card"><h4>نقاط القوة والضعف</h4>';
 if(strong.length)h+='<p>💪 <b>قوة:</b> '+E(strong.map(function(s){return s.name;}).join('، '))+'</p>';
 if(weak.length)h+='<p>📌 <b>يحتاج تركيزاً:</b> '+E(weak.map(function(s){return s.name;}).join('، '))+'</p>';
 if(!strong.length&&!weak.length)h+='<p>أداؤك متوازن في كل المهارات. استمر في التدريب المنتظم.</p>';
 h+='</div>';
 var rec=recommend(r);
 if(rec.length){
  h+='<div class="ex-card"><h4>دروس مقترحة من منهجك</h4>';
  rec.forEach(function(l){h+='<button type="button" class="ex-part" data-lesson="'+E(l.id)+'"><span class="ex-pico">📖</span><span class="ex-ptx"><b>'+E(l.ar||l.en)+'</b><small>'+E(l.level)+' · '+E(l.en)+'</small></span></button>';});
  h+='</div>';
 }
 if(full){
  h+='<div class="ex-card" data-ai-plan></div>';
  h+='<div class="ex-note">الدرجة تقديرية ومحسوبة من إجاباتك في المحاكاة وقد تختلف عن الاختبار الرسمي. للاستعداد الجاد راجع الشرح في كل قسم وكرر المحاكاة.</div>';
  if(r.kind==='mock'){
   h+='<div class="ex-row"><button type="button" class="ex-btn" data-cert="1">🎓 استخرج شهادة إتمام تعليمية</button></div>';
  }
 }
 return h;
}
function bindReport(el,t){
 var plan=el.querySelector('[data-ai-plan]');
 if(plan){
  var s0=st();var hh=(s0.attempts[t.id]||[]).filter(function(a){return a.kind==='mock';});
  if(hh.length){
   var last=hh[hh.length-1];
   var weak=last.skills.filter(function(x){return x.pct<70;}).map(function(x){return x.name+' ('+x.pct+'%)';}).join('، ')||'لا يوجد ضعف واضح';
   var pr='أنا أتدرب على '+t.ar+' ('+t.en+') في التطبيق. نتيجتي التقديرية في المحاكاة: '+last.band+' (المستوى التقديري وفق CEFR: '+last.cefr+')، ونسبي في المهارات: '+last.skills.map(function(x){return x.name+': '+x.pct+'%';}).join('، ')+'. المهارات الأضعف: '+weak+'.\nاكتب لي بالعربية خطة مذاكرة عملية قصيرة (5 نقاط كحد أقصى) لهذا الاختبار، مع تركيز على المهارات الأضعف، ونصيحة عن استراتيجية الوقت. لا تكرر التحذير من أن النتيجة تقديرية أكثر من مرة واحدة.';
   aiBox(plan,'exam_coach',pr,'خطة المدرس الذكي','🤖 خطة مذاكرة من المدرس الذكي');
  }
 }

 el.querySelectorAll('[data-lesson]').forEach(function(b){b.onclick=function(){
  try{if(typeof window.openLesson==='function'){window.openLesson(b.getAttribute('data-lesson'));}else toast('افتح الدرس من الخريطة');}catch(e){}
 };});
 var c=el.querySelector('[data-cert]');if(c)c.onclick=function(){openCert(t);};
}
function recommend(r){
 var out=[];try{
  var L=(typeof LESSONS!=='undefined'&&LESSONS)?LESSONS:[];
  if(!L.length)return out;
  var weak=r.skills.length?r.skills[r.skills.length-1].name:'';
  var map={Reading:['reading','read','passage','text'],Listening:['listen','audio','dialog','hear'],Writing:['writ','essay','letter','email'],Speaking:['speak','talk','conversation','pron'],Grammar:['grammar','verb','tense','sentence'],Vocabulary:['vocab','word','mean'],'Use of English':['grammar','vocab','cloze'],'Structure':['grammar','sentence'],'Listening & Reading':['read','listen']};
  var keys=map[weak]||[];
  for(var i=0;i<L.length;i++){
   var l=L[i];if(r.cefr&&l.level&&l.level!==r.cefr&&l.level!==nextLv(r.cefr))continue;
   var txt=((l.en||'')+' '+(l.ar||'')+' '+((l.vocab||[]).map(function(v){return v.en;}).join(' '))).toLowerCase();
   var hit=false;for(var k=0;k<keys.length;k++)if(txt.indexOf(keys[k])>=0){hit=true;break;}
   if(hit){out.push(l);if(out.length>=3)break;}
  }
  if(out.length<3){for(var j=0;j<L.length&&out.length<3;j++){if(L[j].level===r.cefr&&out.indexOf(L[j])<0)out.push(L[j]);}}
 }catch(e){}
 return out;
}
function nextLv(lv){var a=['A1','A2','B1','B2','C1','C2'];var i=a.indexOf(lv);return i>=0&&i<5?a[i+1]:lv;}

function showReport(t,r){
 var ov=openOv('تقرير الجاهزية');
 ov.body.innerHTML=renderReportHtml(t,r,true);
 bindReport(ov.body,t);
 ov.el.querySelector('[data-ex=back]').onclick=function(){ov.close();};
}

/* ---------- certificate ---------- */
function certName(){var n=ls(LS);if(!n){try{n=(typeof S!=='undefined'&&S&&S.certName)||'';}catch(e){}}return (n||'').trim()||'طالب في مدار';}
function openCert(t){
 var s=st();var hist=(s.attempts[t.id]||[]).filter(function(a){return a.kind==='mock';});
 if(!hist.length){toast('أكمل اختباراً تجريبياً أولاً');return;}
 var last=hist[hist.length-1];
 var ov=openOv('شهادة إتمام تعليمية');
 function paintCert(){
 var name=certName();
 var h='<div class="ex-cert"><div class="ex-seal">🎓</div><small>منصة مدار لتعليم الإنجليزية</small><h3>شهادة إتمام تعليمية</h3><p style="line-height:1.9">تشهد هذه الوثيقة أن<br><b style="font-size:1.15rem">'+E(name)+'</b><br>أكمل اختباراً تجريبياً في قسم الاختبارات العالمية</p>'+
  '<p><b>'+E(t.ar)+' — '+E(t.en)+'</b><br>'+E(last.mockName||'')+'<br>النتيجة التقديرية: <b>'+E(last.band)+'</b> · المستوى وفق CEFR: <b>'+E(last.cefr)+'</b></p>'+
  '<p style="font-size:.82rem;opacity:.8">'+arDate(last.at)+'</p>'+
  '<small>هذه شهادة إتمام تعليمية داخل التطبيق فقط، وليست شهادة معتمدة دولياً ولا نتيجة رسمية لأي اختبار. النتائج تقديرية للتدريب.</small></div>';
 h+='<div class="ex-card"><h4>اسم الشهادة</h4><input type="text" class="ex-input" id="exCertName" value="'+E(name)+'" placeholder="اكتب اسمك كما تريده في الشهادة"><div class="ex-row"><button type="button" class="ex-btn" id="exCertSave">حفظ الاسم وتحديث الشهادة</button></div></div>';
 ov.body.innerHTML=h;
 ov.body.querySelector('#exCertSave').onclick=function(){var v=ov.body.querySelector('#exCertName').value.trim();ls(LS,v);try{if(typeof S!=='undefined'&&S){S.certName=v;if(typeof save==='function')save();}}catch(e){}paintCert();toast('تم حفظ الاسم');};
 }
 paintCert();
}

/* ---------- home entry ---------- */
function injectHome(){
 if(document.body.getAttribute('data-tab')!=='home'){var old=document.getElementById('edExamHomeBtn');if(old&&old.parentNode&&old.parentNode.closest&&!old.closest('.edr-page'))return;return;}
 var page=document.querySelector('#page .edr-page');if(!page)return;
 var card=page.querySelector('.edr-card');if(!card)return;
 var b=document.getElementById('edExamHomeBtn');
 if(!b){
  b=document.createElement('button');b.type='button';b.id='edExamHomeBtn';
  b.innerHTML='<span class="ex-eic">🎯</span><span><b>الاختبارات العالمية</b><small>IELTS · TOEFL · PTE · Duolingo · Cambridge · TOEIC</small></span>';
  b.onclick=function(){openList();};
 }
 if(b.parentNode!==page||b.previousElementSibling!==card)page.insertBefore(b,card.nextSibling);
}
/* Add a readiness block to the existing "تقرير المهارات" screen without
   changing how that screen works. Shows the latest indicative result per
   exam and a button that opens the exam report tab. */
function injectReport(){
 try{
  var rp=document.querySelector('#page .rp');if(!rp)return;
  var h2=rp.querySelector('h2');if(!h2||h2.textContent.indexOf('تقرير المهارات')<0)return;
  if(rp.querySelector('#edExamReportCard'))return;
  var s=st();var rows=[];
  TESTS.forEach(function(t){var h=(s.attempts[t.id]||[]).filter(function(a){return a.kind==='mock';});if(h.length)rows.push({t:t,a:h[h.length-1],n:h.length});});
  var d=document.createElement('div');d.id='edExamReportCard';d.style.cssText='margin:14px 0;border:1px solid var(--line,#d6deea);border-radius:16px;padding:12px 14px;background:var(--paper,#fff)';
  var h='<h3 style="margin:0 0 6px">🎯 الاختبارات العالمية</h3>';
  if(!rows.length){
   h+='<p style="margin:4px 0;line-height:1.8;font-size:.9rem;opacity:.85">ما عندك نتائج محاكاة بعد. جرّب اختباراً تجريبياً واحداً على الأقل عشان يظهر هنا مستوى الجاهزية ونقاط القوة والضعف.</p>';
  } else {
   h+='<table class="ex-table">';
   rows.forEach(function(r){h+='<tr><td>'+E(r.t.ar)+'</td><td>آخر نتيجة تقديرية: <b>'+E(r.a.band)+'</b> · CEFR تقديري: <b>'+E(r.a.cefr)+'</b> · '+r.a.pct+'٪ · '+r.n+' محاولة</td></tr>';});
   h+='</table><p style="font-size:.78rem;opacity:.75;line-height:1.7;margin:6px 0 0">تقديرات تدريبية من أسئلة التطبيق، وليست درجات رسمية.</p>';
  }
  h+='<div style="margin-top:8px"><button type="button" class="ex-btn" id="edExamOpenBtn">فتح قسم الاختبارات العالمية</button></div>';
  d.innerHTML=h;
  rp.appendChild(d);
  d.querySelector('#edExamOpenBtn').onclick=function(){openList();};
 }catch(e){}
}
function boot(){
 injectCss();
 try{new MutationObserver(function(){injectHome();injectReport();}).observe(document.body,{childList:true,subtree:true,attributes:true,attributeFilter:['data-tab']});}catch(e){}
 setInterval(function(){injectHome();injectReport();},1200);injectHome();injectReport();
 window.__edExamPrep={open:openList,openTest:openTest,tests:function(){return TESTS.map(function(t){return t.id;});},state:st};
}
if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',boot);else boot();
})();
