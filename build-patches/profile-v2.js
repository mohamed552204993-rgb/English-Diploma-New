<script id="english-diploma-profile-v2">
(function(){
'use strict';
/* 2026-12-30: one colourful, interactive student-profile screen shared by
   every entry point (leaderboard rows/podium, friends list, search,
   suggestions, friend-code lookup and "ملفي"). It reads the same live
   profile card from window.__edVoiceShare.rpc('ed_social_profile') and
   keeps every action that existed before: add friend, accept / reject,
   remove friend, block / unblock, report, back. */
if(window.__edProfileV2)return;window.__edProfileV2=true;
function esc(s){return String(s==null?'':s).replace(/[&<>"']/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c];});}
function vs(){return window.__edVoiceShare||null;}
function rpc(fn,body){var v=vs();return v&&v.rpc?v.rpc(fn,body):Promise.resolve({ok:false,status:0,j:null});}
function toast2(t){try{if(typeof window.toast==='function')window.toast(t);}catch(e){}}
function errText(r){
 var v=vs();var m=(r&&r.j&&(r.j.message||r.j.error))||'';
 if(/already_friends/.test(m))return 'أنتم أصدقاء أصلاً 🤝';
 if(/already_sent/.test(m))return 'أرسلت له طلباً من قبل، بانتظار رده.';
 if(/request_received_already/.test(m))return 'هو أرسل لك طلباً، اقبله من الطلبات الواردة.';
 if(/requests_closed/.test(m))return 'هذا الطالب أغلق استقبال طلبات الصداقة.';
 if(/blocked/.test(m))return 'لا يمكن إتمام هذا الإجراء بسبب الحظر.';
 if(/not_friends/.test(m))return 'لستم أصدقاء.';
 if(/not_found/.test(m))return 'لم يعد الطلب موجوداً.';
 try{if(v&&v.errText)return v.errText(r);}catch(e){}
 return 'تعذّر إتمام الطلب الآن.';
}
function fmtDate(iso){try{return new Date(iso).toLocaleDateString('ar-EG-u-nu-latn',{day:'numeric',month:'long',year:'numeric'});}catch(e){return'';}}
var LV={A1:['#0d9488','lv-a1'],A2:['#2563eb','lv-a2'],B1:['#4f46e5','lv-b1'],B2:['#7c3aed','lv-b2'],C1:['#db2777','lv-c1'],C2:['#d97706','lv-c2']};
function lvKey(l){l=String(l||'').toUpperCase();return LV[l]?LV[l][1]:'lv-a1';}
function lvTint(l){l=String(l||'').toUpperCase();return LV[l]?LV[l][0]:'#0d9488';}
function num(v){return (typeof v==='number'&&isFinite(v))?v:(typeof v==='string'&&v!==''&&isFinite(Number(v))?Number(v):null);}
function fmtNum(v){var n=num(v);if(n==null)return (v==null||v==='')?'—':String(v);return String(n);}
function avImg(p){
 var u=p&&p.avatar_url;
 if(u&&/^https:/.test(String(u)))return '<img src="'+esc(u)+'" alt="" loading="lazy" onerror="this.remove()">';
 return '';
}
function chips(p){
 var r=p.relation||'';var a=[];
 if(r==='self')a.push('<span class="edpv-chip self">👤 هذا أنت</span>');
 else if(r==='friend')a.push('<span class="edpv-chip friend">🤝 صديق</span>');
 else if(r==='request_sent')a.push('<span class="edpv-chip sent">⏳ طلب مرسل</span>');
 else if(r==='request_received')a.push('<span class="edpv-chip recv">📩 أرسل لك طلباً</span>');
 else if(r==='blocked_by_me')a.push('<span class="edpv-chip blocked">⛔ محظور</span>');
 else a.push('<span class="edpv-chip">👋 زميل في ديبلوما</span>');
 if(p.requests_closed&&r!=='friend'&&r!=='self')a.push('<span class="edpv-chip">🔒 لا يستقبل طلبات</span>');
 return a.join('');
}
function metaHtml(p){
 var m=[];
 if(p.joined_at)m.push('<span>🗓️ انضم في '+esc(fmtDate(p.joined_at))+'</span>');
 if(p.last_active_at)m.push('<span>🟢 آخر نشاط '+esc(fmtDate(p.last_active_at))+'</span>');
 return m.length?'<div class="edpv-meta">'+m.join('')+'</div>':'';
}
function statsHtml(st,pct){
 var cells=[
  ['c-indigo','🎓',fmtNum(st.level||'A1'),'المستوى الحالي',''],
  ['c-amber','⚡',fmtNum(st.xp),'نقاط الخبرة XP',''],
  ['c-emerald','📈',(pct!=null?pct+'%':'—'),'نسبة التقدّم',(pct!=null?'<span class="mb"><i style="--w:'+esc(pct)+'%"></i></span>':'')],
  ['c-red','🔥',fmtNum(st.streak_days),'سلسلة الأيام',''],
  ['c-sky','🤝',fmtNum(st.friends_count),'الأصدقاء',''],
  ['c-violet','🏅',fmtNum(st.levels_passed),'مستويات مجتازة','']
 ];
 return '<div class="edpv-stats">'+cells.map(function(c,i){
  return '<div class="edpv-stat '+c[0]+'" style="animation-delay:'+(40+i*45)+'ms"><span class="ic">'+c[1]+'</span><b>'+esc(c[2])+'</b><span class="lb">'+c[3]+'</span>'+c[4]+'</div>';
 }).join('')+'</div>';
}
function awardMedal(a){
 var k=String((a&&(a.kind||a.type))||'');
 if(/gold|champion|first/.test(k))return '🏆';
 if(/silver/.test(k))return '🥈';
 if(/bronze/.test(k))return '🥉';
 if(/promot|league|tier|up/.test(k))return '🚀';
 if(/streak/.test(k))return '🔥';
 if(/exam|perfect|score/.test(k))return '🎯';
 return '🏅';
}
function awardsHtml(p){
 var list=Array.isArray(p.awards)?p.awards:[];
 return '<div class="edpv-sec" style="animation-delay:120ms"><h3>🏆 الأوسمة والشارات'+(list.length?'<span class="edpv-count">'+list.length+'</span>':'')+'</h3>'+
  (list.length?'<div class="edpv-awards">'+list.map(function(a){
   var t=(a&&(a.title_ar||a.title||a.name||a.kind))||'وسام';
   var dt=a&&(a.created_at||a.awarded_at||a.date);
   return '<div class="edpv-award"><span class="m">'+awardMedal(a)+'</span><span class="tx"><b>'+esc(t)+'</b>'+(dt?'<small>'+esc(fmtDate(dt))+'</small>':'')+'</span></div>';
  }).join('')+'</div>':'<div class="edpv-empty"><span class="e">🏅</span>لا أوسمة أو شارات بعد.</div>')+'</div>';
}
function certsHtml(p){
 var list=Array.isArray(p.certificates)?p.certificates:[];
 return '<div class="edpv-sec" style="animation-delay:180ms"><h3>📜 الشهادات'+(list.length?'<span class="edpv-count">'+list.length+'</span>':'')+'</h3>'+
  (list.length?'<div class="edpv-certs">'+list.map(function(c){
   var dt=c&&(c.issued_at||c.created_at);
   return '<div class="edpv-cert"><span class="m">🎓</span><span class="tx"><b>شهادة مستوى '+esc((c&&c.level)||'')+'</b>'+(dt?'<small>'+esc(fmtDate(dt))+'</small>':'')+'</span></div>';
  }).join('')+'</div>':'<div class="edpv-empty"><span class="e">📜</span>لا شهادات بعد.</div>')+'</div>';
}
function actionsHtml(p){
 var r=p.relation||'none';var b=[];
 if(r==='self')return '';
 if(r==='friend'){
  b.push('<button type="button" class="btn edpv-danger" data-p-remove>💔 حذف صديق</button>');
  b.push('<button type="button" class="btn edpv-danger" data-p-block>⛔ حظر</button>');
  b.push('<button type="button" class="btn ghost" data-p-report>🚩 إبلاغ</button>');
 }else if(r==='blocked_by_me'){
  b.push('<button type="button" class="btn edpv-main" data-p-unblock>🔓 رفع الحظر</button>');
 }else if(r==='request_sent'){
  b.push('<button type="button" class="btn" disabled>⏳ طلب الصداقة قيد الانتظار</button>');
  b.push('<button type="button" class="btn ghost" data-p-block>⛔ حظر</button>');
  b.push('<button type="button" class="btn ghost" data-p-report>🚩 إبلاغ</button>');
 }else if(r==='request_received'){
  b.push('<button type="button" class="btn edpv-main" data-p-accept>✅ قبول الصداقة</button>');
  b.push('<button type="button" class="btn ghost" data-p-reject>رفض</button>');
  b.push('<button type="button" class="btn ghost" data-p-block>⛔ حظر</button>');
  b.push('<button type="button" class="btn ghost" data-p-report>🚩 إبلاغ</button>');
 }else{
  if(p.requests_closed)b.push('<span class="edpv-note">🔒 هذا الطالب أغلق استقبال طلبات الصداقة</span>');
  else b.push('<button type="button" class="btn edpv-main" data-p-add>➕ إضافة صديق</button>');
  b.push('<button type="button" class="btn ghost" data-p-block>⛔ حظر</button>');
  b.push('<button type="button" class="btn ghost" data-p-report>🚩 إبلاغ</button>');
 }
 return b.length?'<div class="edpv-actions">'+b.join('')+'</div>':'';
}
function html(p,withActions){
 p=p||{};
 var st=(p.stats&&typeof p.stats==='object')?p.stats:null;
 var lvl=(st&&st.level)||p.level||'A1';
 var pct=null;
 if(st){
  if(st.progress_pct!=null)pct=num(st.progress_pct);
  else if(num(st.lessons_done)!=null)pct=Math.min(100,Math.round(num(st.lessons_done)/167*100));
 }
 var nm=String(p.display_name||'طالب');
 var h='<div class="edpv-hero '+lvKey(lvl)+'">'+
  '<div class="edpv-av"><span class="edpv-avimg"><span class="ph">'+esc(nm.trim().charAt(0)||'ط')+'</span>'+avImg(p)+'</span><i class="edpv-lvlchip">'+esc(lvl)+'</i></div>'+
  '<h2 class="edpv-name" dir="auto">'+esc(nm)+'</h2>'+
  (p.username?'<div class="edpv-user">@'+esc(p.username)+'</div>':'')+
  '<div class="edpv-chips">'+chips(p)+'</div>'+
  (p.bio?'<p class="edpv-bio" dir="auto">'+esc(p.bio)+'</p>':'')+
  (pct!=null?'<div class="edpv-prog"><div class="lb"><span>التقدّم في المسار</span><span>'+esc(pct)+'%</span></div><div class="bar"><i style="--w:'+esc(pct)+'%"></i></div></div>':'')+
  metaHtml(p)+
 '</div>';
 if(p.restricted){
  h+='<div class="edpv-sec" style="animation-delay:90ms"><div class="edpv-empty"><span class="e">🔒</span>هذا الملف خاص، يراه الأصدقاء فقط.</div></div>';
  if(withActions)h+=actionsHtml(p);
  return h;
 }
 if(withActions)h+=actionsHtml(p);
 if(st)h+=statsHtml(st,pct);
 else h+='<div class="edpv-sec" style="animation-delay:90ms"><div class="edpv-empty"><span class="e">🔒</span>الإحصائيات مخفية من صاحب الملف.</div></div>';
 h+=awardsHtml(p)+certsHtml(p);
 return h;
}
function topBar(title){
 return '<div class="edpv-top"><button type="button" class="edpv-back" data-p-back>← رجوع</button><span class="edpv-title">'+esc(title||'ملف الطالب')+'</span></div>';
}
var CUR=null,KEYH=null;
function closeOv(){
 if(CUR&&CUR.parentNode)CUR.parentNode.removeChild(CUR);
 CUR=null;
 if(KEYH){try{document.removeEventListener('keydown',KEYH);}catch(e){}KEYH=null;}
}
function refreshSocial(){
 if(document.getElementById('edSocOv')){try{if(window.__edSocialUI&&window.__edSocialUI.refresh)window.__edSocialUI.refresh();}catch(e){}}
}
function bindBack(ov){var b=ov.querySelector('[data-p-back]');if(b)b.onclick=function(){closeOv();};}
function rowsOf(j){
 if(Array.isArray(j))return j;
 if(j&&typeof j==='object'){
  var ks=['rows','friends','users','results','data','items','profiles','students','matches','list'];
  for(var i=0;i<ks.length;i++)if(Array.isArray(j[ks[i]]))return j[ks[i]];
  if(j.user&&typeof j.user==='object')return [j.user];
  if(j.user_id||j.id)return [j];
 }
 return [];
}
async function resolveName(name){
 var nm=String(name||'').trim();if(nm.length<2)return null;
 var tries=[['ed_search_users',{p_query:nm}],['ed_social_search',{p_q:nm}],['ed_social_search',{p_query:nm}],['ed_social_search',{p_search:nm}],['ed_friend_code_lookup',{p_code:nm}]];
 for(var i=0;i<tries.length;i++){
  var r=null;try{r=await rpc(tries[i][0],tries[i][1]);}catch(e){}
  if(!r||!r.ok||!r.j||r.j.ok===false)continue;
  var rows=rowsOf(r.j);
  var exact=rows.filter(function(u){return u&&(u.display_name||u.name)===nm;})[0]||rows[0];
  if(exact&&(exact.user_id||exact.id))return exact.user_id||exact.id;
 }
 return null;
}
function findReq(inc,uid){
 for(var i=0;i<(inc||[]).length;i++){
  var x=inc[i]||{};var u=(x.user&&typeof x.user==='object')?x.user:{};
  if((u.user_id||u.id)===uid||x.user_id===uid||x.requester_id===uid||x.from_id===uid||x.sender_id===uid)return x;
 }
 return null;
}
async function open(userId,name){
 var nm=name||null;
 closeOv();
 var ov=document.createElement('div');
 ov.className='edpv-ov';ov.setAttribute('data-edpv','1');
 ov.innerHTML='<div class="edpv-wrap">'+topBar('ملف الطالب')+'<div class="edpv-load"><span class="edpv-sp"></span>جارٍ فتح الملف…</div></div>';
 document.body.appendChild(ov);CUR=ov;
 bindBack(ov);
 KEYH=function(e){if(e.key==='Escape'&&CUR===ov)closeOv();};
 document.addEventListener('keydown',KEYH);
 var uid=userId||null;
 if(!uid)uid=await resolveName(nm);
 if(CUR!==ov)return;
 if(!uid){
  ov.querySelector('.edpv-wrap').innerHTML=topBar('ملف الطالب')+'<div class="edpv-sec"><div class="edpv-empty"><span class="e">😕</span>تعذّر العثور على هذا الطالب.</div></div>';
  bindBack(ov);return;
 }
 var r=null;try{r=await rpc('ed_social_profile',{p_user:uid,p_name:nm});}catch(e){}
 if(CUR!==ov)return;
 if(!r||!r.ok||!r.j||r.j.ok===false){
  ov.querySelector('.edpv-wrap').innerHTML=topBar('ملف الطالب')+'<div class="edpv-sec"><div class="edpv-empty"><span class="e">😕</span>'+esc(errText(r))+'</div></div>';
  bindBack(ov);
  toast2('تعذّر فتح ملف هذا الطالب الآن');
  return;
 }
 var p=r.j;
 var self=(p.relation==='self');
 ov.innerHTML='<div class="edpv-wrap">'+topBar(self?'ملفي الشخصي':'ملف الطالب')+'<div class="edpv-body">'+html(p,true)+'</div></div>';
 bindBack(ov);
 wire(ov,p,uid,nm);
}
function wire(ov,p,uid,nm){
 var q=function(s){return ov.querySelector(s);};
 function reload(){open(uid,nm);}
 function afterRemove(){closeOv();refreshSocial();}
 if(q('[data-p-add]'))q('[data-p-add]').onclick=async function(){
  var b=this;b.disabled=true;b.textContent='جارٍ الإرسال…';
  var rr=await rpc('ed_friend_request_send',{p_user:uid});
  if(rr&&rr.ok&&!(rr.j&&rr.j.ok===false)){toast2('✅ أُرسل طلب الصداقة');reload();}
  else{b.disabled=false;b.textContent='➕ إضافة صديق';toast2(errText(rr));}
 };
 async function respond(acc){
  var list=await rpc('ed_friend_requests_list',{});
  var inc=(list&&list.j&&(list.j.incoming||list.j.requests))||rowsOf(list&&list.j);
  var req=findReq(inc,uid);
  if(!req){toast2('لم يعد الطلب موجوداً');reload();return;}
  var rid=req.request_id||req.id;
  var rr=await rpc('ed_friend_request_respond',{p_request:rid,p_accept:acc});
  var good=rr&&rr.ok&&!(rr.j&&rr.j.ok===false);
  toast2(good?(acc?'🤝 صارت صداقتكما':'تم رفض الطلب'):errText(rr));
  if(good){refreshSocial();reload();}
 }
 if(q('[data-p-accept]'))q('[data-p-accept]').onclick=function(){respond(true);};
 if(q('[data-p-reject]'))q('[data-p-reject]').onclick=function(){respond(false);};
 if(q('[data-p-remove]'))q('[data-p-remove]').onclick=async function(){
  if(!window.confirm('تحذف هذا الصديق من قائمتك؟'))return;
  var rr=await rpc('ed_friend_remove',{p_user:uid});
  toast2(rr&&rr.ok?'تم حذف الصديق':errText(rr));
  if(rr&&rr.ok)afterRemove();
 };
 if(q('[data-p-block]'))q('[data-p-block]').onclick=async function(){
  if(!window.confirm('تحظر هذا المستخدم؟ لن يقدر يرسل لك طلبات ولا يشاهد منشوراتك.'))return;
  var rr=await rpc('ed_user_block',{p_user:uid,p_block:true});
  toast2(rr&&rr.ok?'⛔ تم الحظر':errText(rr));
  if(rr&&rr.ok)afterRemove();
 };
 if(q('[data-p-unblock]'))q('[data-p-unblock]').onclick=async function(){
  var rr=await rpc('ed_user_block',{p_user:uid,p_block:false});
  toast2(rr&&rr.ok?'تم رفع الحظر':errText(rr));
  if(rr&&rr.ok)reload();
 };
 if(q('[data-p-report]'))q('[data-p-report]').onclick=async function(){
  var reason=window.prompt('سبب الإبلاغ (اختياري):','');
  if(reason===null)return;
  var rr=await rpc('ed_user_report',{p_user:uid,p_reason:reason||null});
  toast2(rr&&rr.ok?'وصل بلاغك، شكراً':errText(rr));
 };
}
/* Leaderboard rows and podium cards carry [data-lb2-user]; the old
   lb-profile-fix layer listens on document (capture) and opens its flat
   card. A window-level capture listener runs first, so every leaderboard
   click opens this screen instead. */
window.addEventListener('click',function(e){
 var el=(e.target&&e.target.closest)?e.target.closest('[data-lb2-user]'):null;
 if(!el)return;
 e.preventDefault();e.stopPropagation();
 if(e.stopImmediatePropagation)e.stopImmediatePropagation();
 open(el.getAttribute('data-lb2-user')||'',el.getAttribute('data-lb2-name')||'');
},true);
function hookGlobals(){
 try{if(window.__edLb2&&window.__edLb2.openStudent)window.__edLb2.openStudent=function(u,n){return open(u,n);};}catch(e){}
 try{if(window.__edLbFixOpen)window.__edLbFixOpen=function(u,n){return open(u,n);};}catch(e){}
}
hookGlobals();setTimeout(hookGlobals,1200);setTimeout(hookGlobals,3500);
window.__edProfileV2={open:open,html:html,close:closeOv,wire:wire};
})();
</script>
