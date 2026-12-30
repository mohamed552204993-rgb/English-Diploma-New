/* ===== PHASE-C (2026-12-30): varied exercises for the 1026 skills lessons =====
   Adds up to four generated exercises per skills lesson beyond three-option MCQ:
   translation AR->EN by ordering, sentence ordering, fill in the blank,
   listening dictation, word-meaning matching, meaning choice, odd-one-out.
   Each item carries an explanation, is graded together with the lesson quiz,
   and wrong answers go to the mistake book. */
(function(){
if(window.__edX)return;
function esc(s){return String(s==null?'':s).replace(/[&<>"]/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c];});}
function norm(s){return String(s||'').toLowerCase().replace(/[’‘]/g,"'").replace(/[^a-z0-9' ]+/g,' ').replace(/\s+/g,' ').trim();}
function ws(s){return String(s||'').trim().split(/\s+/).filter(function(x){return x;});}
function shuffle(a){for(var i=a.length-1;i>0;i--){var j=Math.floor(Math.random()*(i+1));var t=a[i];a[i]=a[j];a[j]=t;}return a;}
function sentences(txt){var out=[],m,re=/[^.!?]+[.!?]?/g;while((m=re.exec(String(txt||'')))){var s=m[0].trim();if(s)out.push(s);}return out;}
function play(t,slow){try{if(typeof window.speak==='function')window.speak(t,!!slow);}catch(e){}}

var POOL=null;
function poolWords(){
 if(POOL)return POOL;
 POOL=[];
 try{
  var src=(window.__edSkillsData)||[];
  for(var i=0;i<src.length;i++){
   var L=src[i];if(!L||!L.words)continue;
   for(var k=0;k<L.words.length;k++){var w=L.words[k];if(w&&w[0]&&w[1])POOL.push([w[0],w[1],L.id,L.level||'']);}
  }
 }catch(e){}
 return POOL;
}
function pickSentence(l,min,max,used){
 var cand=[];
 if(l.lines){for(var i=0;i<l.lines.length;i++){var t=l.lines[i][1];var n=ws(t).length;if(n>=min&&n<=max)cand.push({en:t,ar:l.lines[i][2]||''});}}
 var txt=l.text||l.model;
 if(txt){var ss=sentences(txt);for(var j=0;j<ss.length;j++){var n2=ws(ss[j]).length;if(n2>=min&&n2<=max)cand.push({en:ss[j],ar:''});}}
 cand=cand.filter(function(c){return !used[c.en];});
 return cand.length?cand[Math.floor(Math.random()*cand.length)]:null;
}
function blankWord(s,W){
 var arr=ws(s),idx=[];
 for(var i=0;i<arr.length;i++){
  var w=arr[i].replace(/[^A-Za-z']/g,'');if(w.length<3)continue;
  var hit=false;
  for(var k=0;k<(W||[]).length;k++){if(norm(W[k][0])===norm(w)){hit=true;break;}}
  if(hit)idx.push(i);
 }
 if(!idx.length){for(var i2=0;i2<arr.length;i2++){var w2=arr[i2].replace(/[^A-Za-z']/g,'');if(w2.length>=4)idx.push(i2);}}
 if(!idx.length)return null;
 var p=idx[Math.floor(Math.random()*idx.length)];
 return {i:p,word:arr[p].replace(/[^A-Za-z']/g,'')};
}
function meaningOf(l,w){
 var arr=l.words||[];
 for(var i=0;i<arr.length;i++){if(norm(arr[i][0])===norm(w))return arr[i][1];}
 return '';
}
/* ---------------- item generator ---------------- */
function items(l){
 var out=[],used={},seen={};
 function push(it){if(!it||out.length>=4)return;var key=it.t+'|'+it.q;if(seen[key])return;seen[key]=1;out.push(it);}
 var W=l.words||[];
 if(l.lines&&l.lines.length){
  var c1=pickSentence(l,5,9,used);
  if(c1&&c1.ar){used[c1.en]=1;push({t:'tr',q:'ترجم إلى الإنجليزية: <b>'+esc(c1.ar)+'</b>',s:c1.en,why:'الجملة الصحيحة: <span class="en" dir="ltr">'+esc(c1.en)+'</span>'});}
  var c2=pickSentence(l,5,10,used);
  if(c2){var b2=blankWord(c2.en,W);
   if(b2){used[c2.en]=1;
    var q2=ws(c2.en).map(function(x,i){return i===b2.i?'____':x;}).join(' ');
    var mn=meaningOf(l,b2.word);
    push({t:'fill',q:'أكمل الفراغ بالكلمة الصحيحة: <span class="en" dir="ltr">'+esc(q2)+'</span>'+(mn?' <span style="opacity:.8">('+esc(mn)+')</span>':''),s:b2.word,why:'الجملة كاملة: <span class="en" dir="ltr">'+esc(c2.en)+'</span>'+(c2.ar?'<br>'+esc(c2.ar):'')});}}
  if(l.lines.length>=3){
   var cand=l.lines.filter(function(ln){var n=ws(ln[1]).length;return n>=3&&n<=8&&!used[ln[1]];});
   if(cand.length){var c3=cand[Math.floor(Math.random()*cand.length)];used[c3[1]]=1;
    push({t:'dict',q:'استمع ثم اكتب الجملة التي سمعتها:',s:c3[1],why:'النص: <span class="en" dir="ltr">'+esc(c3[1])+'</span>'+(c3[2]?'<br>'+esc(c3[2]):'')});}
  }
 } else {
  var c4=pickSentence(l,5,9,used);
  if(c4){used[c4.en]=1;push({t:'order',q:'رتّب الكلمات لتكوين جملة صحيحة:',s:c4.en,why:'الجملة الصحيحة: <span class="en" dir="ltr">'+esc(c4.en)+'</span>'});}
  var c5=pickSentence(l,5,12,used);
  if(c5){var b5=blankWord(c5.en,W);
   if(b5){used[c5.en]=1;
    var q5=ws(c5.en).map(function(x,i){return i===b5.i?'____':x;}).join(' ');
    var mn5=meaningOf(l,b5.word);
    push({t:'fill',q:'أكمل الفراغ بالكلمة الصحيحة: <span class="en" dir="ltr">'+esc(q5)+'</span>'+(mn5?' <span style="opacity:.8">('+esc(mn5)+')</span>':''),s:b5.word,why:'الجملة كاملة: <span class="en" dir="ltr">'+esc(c5.en)+'</span>'});}}
 }
 if(W.length>=4){
  var pairs=[],seenAr={};
  for(var i=0;i<W.length&&pairs.length<4;i++){
   var w=W[i];if(!w||!w[0]||!w[1])continue;var k=String(w[1]).replace(/\s+/g,' ').trim();if(seenAr[k])continue;seenAr[k]=1;pairs.push([w[0],w[1]]);
  }
  if(pairs.length===4)push({t:'match',q:'صِل كل كلمة إنجليزية بمعناها العربي:',pairs:pairs,why:'راجع معاني الكلمات في قسم «كلمات الدرس».'});
 }
 if(!l.lines&&!(l.text||l.model)&&W.length>=4){
  var w0=W[Math.floor(Math.random()*W.length)];
  var opts=[w0[0]],guard={};guard[norm(w0[0])]=1;
  var pool=poolWords();
  for(var tries=0;tries<60&&opts.length<3;tries++){
   var c=pool[Math.floor(Math.random()*pool.length)];
   if(!c||guard[norm(c[0])])continue;
   if(c[1]&&norm(c[1])===norm(w0[1]))continue;
   if(l.level&&c[3]&&c[3]!==l.level)continue;
   guard[norm(c[0])]=1;opts.push(c[0]);
  }
  if(opts.length===3){
   var sh=shuffle(opts.slice());
   push({t:'mcar',q:'اختر الكلمة الإنجليزية التي تعني: <b>'+esc(w0[1])+'</b>',o:sh,a:sh.indexOf(w0[0]),ans:w0[0],why:'<span class="en" dir="ltr">'+esc(w0[0])+'</span> = '+esc(w0[1])});
  }
 }
 if(out.length<4&&W.length>=3){
  var inL={},three=[];
  for(var z=0;z<W.length&&three.length<3;z++){var kk=norm(W[z][0]);if(!kk||inL[kk])continue;inL[kk]=1;three.push(W[z][0]);}
  var pool2=poolWords(),odd=null;
  for(var t2=0;t2<80&&!odd;t2++){var c2=pool2[Math.floor(Math.random()*pool2.length)];if(!c2)break;var k3=norm(c2[0]);if(!k3||inL[k3])continue;if(c2[3]&&l.level&&c2[3]!==l.level)continue;odd=c2[0];}
  if(three.length===3&&odd){
   var o4=shuffle(three.concat([odd]));
   push({t:'odd',q:'أي كلمة <b>لا تنتمي</b> إلى كلمات هذا الدرس؟',o:o4,a:o4.indexOf(odd),ans:odd,why:'الكلمات الثلاث الأخرى من كلمات درس «'+esc(l.title||'')+'»، أما <span class="en" dir="ltr">'+esc(odd)+'</span> فمن درس آخر.'});
  }
 }
 return out;
}
/* ---------------- render ---------------- */
function html(l){
 var its=items(l);
 if(!its.length)return '';
 try{if(window.__edX)window.__edX._last={id:l.id,items:its};}catch(e){}
 var h='<div class="card edXCard" id="edXCard" style="margin-top:10px"><h3>تدريبات متنوعة <small style="font-weight:400;opacity:.75">(تُحسب في نتيجتك)</small></h3>';
 h+='<p class="note" style="margin:4px 0 10px">تمارين من أنواع مختلفة: ترتيب، ترجمة، إكمال فراغ، إملاء، مطابقة.</p>';
 its.forEach(function(it,idx){
  h+='<div class="edXItem" data-x-item="'+idx+'" style="margin:14px 0;padding-bottom:10px;border-bottom:1px solid rgba(128,128,128,.18)">';
  h+='<div class="edXQ" style="line-height:1.9"><b>'+(idx+1)+'.</b> '+it.q+'</div>';
  if(it.t==='order'||it.t==='tr'){
   var parts=ws(it.s),chips=shuffle(parts.map(function(w,i){return {w:w,i:i};}));
   h+='<div class="edXAns" data-x-ans="'+idx+'" dir="ltr" style="min-height:40px;display:flex;flex-wrap:wrap;gap:6px;padding:6px;border:1px dashed rgba(128,128,128,.45);border-radius:10px;margin:8px 0"></div>';
   h+='<div class="edXBank" data-x-bank="'+idx+'" dir="ltr" style="display:flex;flex-wrap:wrap;gap:6px;margin:6px 0">'+chips.map(function(c){return '<button type="button" class="dsbtn edXchip" data-x-w="'+c.i+'" data-x-i="'+idx+'">'+esc(c.w)+'</button>';}).join('')+'</div>';
  } else if(it.t==='fill'||it.t==='dict'){
   if(it.t==='dict')h+='<div style="margin:6px 0"><button type="button" class="dsbtn" data-x-play="'+idx+'">🔊 استمع</button> <button type="button" class="dsbtn" data-x-slow="'+idx+'">🐢 بطيء</button></div>';
   h+='<input class="edXIn" data-x-in="'+idx+'" dir="ltr" autocomplete="off" autocapitalize="off" spellcheck="false" placeholder="اكتب هنا…" style="width:100%;box-sizing:border-box;padding:10px;border-radius:10px;margin:8px 0">';
  } else if(it.t==='match'){
   var en=shuffle(it.pairs.map(function(p,i){return i;})),ar=shuffle(it.pairs.map(function(p,i){return i;}));
   h+='<div style="display:flex;gap:8px;margin:8px 0">';
   h+='<div style="flex:1;display:flex;flex-direction:column;gap:6px">'+en.map(function(i){return '<button type="button" class="dsbtn edXmw" data-x-mw="'+i+'" data-x-i="'+idx+'" dir="ltr">'+esc(it.pairs[i][0])+'</button>';}).join('')+'</div>';
   h+='<div style="flex:1;display:flex;flex-direction:column;gap:6px">'+ar.map(function(i){return '<button type="button" class="dsbtn edXmm" data-x-mm="'+i+'" data-x-i="'+idx+'">'+esc(it.pairs[i][1])+'</button>';}).join('')+'</div>';
   h+='</div>';
  } else if(it.t==='mcar'||it.t==='odd'){
   h+='<div style="display:flex;flex-direction:column;gap:6px;margin:8px 0">'+it.o.map(function(o,j){return '<button type="button" class="dsbtn edXopt" data-x-opt="'+j+'" data-x-i="'+idx+'" dir="ltr">'+esc(o)+'</button>';}).join('')+'</div>';
  }
  if(it.t==='order'||it.t==='tr'||it.t==='fill'||it.t==='dict'){
   h+='<button type="button" class="dsbtn" data-x-check="'+idx+'">تحقق</button>';
  }
  h+='<div class="edXfb note" data-x-fb="'+idx+'" hidden style="margin-top:6px;line-height:1.9"></div>';
  h+='</div>';
 });
 h+='</div>';
 return h;
}
/* ---------------- bind + grade ---------------- */
function st(el,l){
 if(!el._edX){
  var its=(window.__edX&&window.__edX._last&&window.__edX._last.id===l.id)?window.__edX._last.items:items(l);
  el._edX={l:l,items:its,s:null};
 }
 return el._edX;
}
function initState(x){
 if(x.s)return x.s;
 x.s=x.items.map(function(it){
  var s={it:it,ok:null,done:false};
  if(it.t==='order'||it.t==='tr'){s.bank=shuffle(ws(it.s).map(function(w,i){return i;}));s.pool=s.bank.slice();s.picked=[];}
  if(it.t==='match'){s.mw=-1;s.mm=-1;s.done=false;s.wrong=false;s.matched={};}
  if(it.t==='mcar'||it.t==='odd'){s.opt=-1;}
  return s;
 });
 return x.s;
}
function fb(el,idx,ok,txt){
 var n=el.querySelector('[data-x-fb="'+idx+'"]');
 if(!n)return;
 n.hidden=false;
 n.innerHTML='<b style="color:'+(ok?'#0d9488':'#dc2626')+'">'+(ok?'✅ صحيح. ':'❌ غير صحيح. ')+'</b>'+txt;
}
function normInput(s){return norm(String(s||'').replace(/[.,!?;:"“”()]/g,' '));}
function bind(el,l){
 var x=st(el,l);if(!x.items.length)return;
 initState(x);
 var card=el.querySelector('#edXCard');if(!card)return;
 if(card._edXBound)return;
 card._edXBound=1;
 card.addEventListener('click',function(ev){
  var t=ev.target;if(!t||!t.closest)return;
  var b=t.closest('button');if(!b)return;
  if(b.getAttribute('data-x-play')!=null){var ip=x.items[+b.getAttribute('data-x-play')];if(ip)play(ip.s,false);return;}
  if(b.getAttribute('data-x-slow')!=null){var is=x.items[+b.getAttribute('data-x-slow')];if(is)play(is.s,true);return;}
  var i=b.getAttribute('data-x-i');
  if(i==null&&b.getAttribute('data-x-check')!=null)i=b.getAttribute('data-x-check');
  if(i==null)return;
  i=+i;var s=x.s[i],it=x.items[i];if(!s||!it)return;
  if(b.classList.contains('edXchip')){
   if(s.done)return;
   var wi=+b.getAttribute('data-x-w');
   var pos=s.pool.indexOf(wi);if(pos<0)return;
   s.pool.splice(pos,1);s.picked.push(wi);
   renderOrder(el,i,s);return;
  }
  if(b.classList.contains('edXchipA')){
   if(s.done)return;
   var wi2=+b.getAttribute('data-x-w');
   var p2=s.picked.indexOf(wi2);if(p2<0)return;
   s.picked.splice(p2,1);s.pool.push(wi2);
   renderOrder(el,i,s);return;
  }
  if(b.getAttribute('data-x-check')!=null){
   if(s.done)return;
   if(it.t==='order'||it.t==='tr'){
    if(s.picked.length!==ws(it.s).length){if(typeof toast==='function')toast('رتّب كل الكلمات أولًا');return;}
    var ans=s.picked.map(function(k){return ws(it.s)[k];}).join(' ');
    s.done=true;s.ok=norm(ans)===norm(it.s);
    fb(el,i,s.ok,it.why);markChips(el,i,s.ok);
   } else if(it.t==='fill'||it.t==='dict'){
    var inp=el.querySelector('[data-x-in="'+i+'"]');
    var v=inp?inp.value:'';
    if(!v.trim()){if(typeof toast==='function')toast('اكتب إجابتك أولًا');return;}
    s.done=true;s.ok=normInput(v)===normInput(it.s);
    if(inp)inp.disabled=true;
    var chk=el.querySelector('[data-x-check="'+i+'"]');if(chk)chk.disabled=true;
    fb(el,i,s.ok,it.why);
   }
   return;
  }
  if(b.classList.contains('edXmw')){
   if(s.done)return;
   s.mw=+b.getAttribute('data-x-mw');
   card.querySelectorAll('.edXmw').forEach(function(n){n.classList.toggle('edXsel',n===b);});
   return;
  }
  if(b.classList.contains('edXmm')){
   if(s.done||s.mw<0)return;
   s.mm=+b.getAttribute('data-x-mm');
   if(s.mw===s.mm){
    s.matched[s.mw]=1;
    card.querySelectorAll('.edXmw[data-x-mw="'+s.mw+'"]').forEach(function(n){n.classList.remove('edXsel');n.disabled=true;n.style.opacity='.55';n.innerHTML='✅ '+n.innerHTML;});
    b.disabled=true;b.style.opacity='.55';b.innerHTML='✅ '+b.innerHTML;
    s.mw=-1;
    if(Object.keys(s.matched).length===4){s.done=true;s.ok=!s.wrong;fb(el,i,s.ok,s.ok?'أحسنت! ربطت كل الكلمات بمعانيها.':'ربطت كل الكلمات، لكن بعد محاولة خاطئة. راجع معاني الكلمات.');}
   } else {
    s.wrong=true;
    b.style.outline='2px solid #dc2626';
    setTimeout(function(){b.style.outline='';},700);
    if(typeof toast==='function')toast('ليست المطابقة الصحيحة، حاول مرة أخرى');
   }
   return;
  }
  if(b.classList.contains('edXopt')){
   if(s.done)return;
   var j=+b.getAttribute('data-x-opt');
   s.done=true;s.ok=(j===it.a);s.opt=j;
   card.querySelectorAll('.edXopt[data-x-i="'+i+'"]').forEach(function(n){
    var nj=+n.getAttribute('data-x-opt');
    if(nj===it.a)n.style.outline='2px solid #0d9488';
    else if(nj===j)n.style.outline='2px solid #dc2626';
    n.disabled=true;
   });
   fb(el,i,s.ok,it.why);
   return;
  }
 });
}
function renderOrder(el,i,s){
 var ans=el.querySelector('[data-x-ans="'+i+'"]'),bank=el.querySelector('[data-x-bank="'+i+'"]');
 if(!ans||!bank)return;
 var w=ws(s.it.s);
 ans.innerHTML=s.picked.map(function(k){return '<button type="button" class="dsbtn edXchipA" data-x-w="'+k+'" data-x-i="'+i+'">'+esc(w[k])+'</button>';}).join('');
 bank.innerHTML=s.pool.map(function(k){return '<button type="button" class="dsbtn edXchip" data-x-w="'+k+'" data-x-i="'+i+'">'+esc(w[k])+'</button>';}).join('');
}
function markChips(el,i,ok){
 el.querySelectorAll('.edXchipA[data-x-i="'+i+'"]').forEach(function(n){n.disabled=true;n.style.outline=ok?'2px solid #0d9488':'2px solid #dc2626';});
 el.querySelectorAll('.edXchip[data-x-i="'+i+'"]').forEach(function(n){n.disabled=true;});
}
function grade(el,l){
 var x=el._edX;if(!x||!x.items||!x.items.length)return {correct:0,total:0,wrong:[]};
 var s=x.s||initState(x);
 var correct=0,wrong=[];
 s.forEach(function(st,idx){
  var it=st.it;
  var ok=st.done&&st.ok===true;
  if(ok)correct++; else wrong.push(it);
  var n=el.querySelector('[data-x-fb="'+idx+'"]');
  if(n&&n.hidden){
   n.hidden=false;
   var truth=(it.t==='order'||it.t==='tr'||it.t==='fill'||it.t==='dict')?'الإجابة الصحيحة: <span class="en" dir="ltr">'+esc(it.s)+'</span>':((it.t==='mcar'||it.t==='odd')?'الإجابة الصحيحة: <span class="en" dir="ltr">'+esc(it.ans)+'</span>':'');
   n.innerHTML='<b style="color:#dc2626">❌ لم تُجب. </b>'+truth+'<br>'+(it.why||'');
  }
 });
 return {correct:correct,total:s.length,wrong:wrong};
}
try{
 var css='.edXCard .dsbtn{font-size:.9rem;padding:7px 12px;min-width:0;line-height:1.45}'+
 '.edXCard .edXchip,.edXCard .edXchipA{flex:0 0 auto}'+
 '.edXCard .edXAns .edXchipA{outline:2px solid rgba(13,148,136,.55);outline-offset:1px}'+
 '.edXCard .edXsel{outline:2px solid #0d9488;outline-offset:1px}'+
 '.edXCard .edXmw,.edXCard .edXmm{text-align:center}'+
 '.edXCard .edXQ{font-size:.98rem}'+
 '.edXCard .edXQ .en{display:block;direction:ltr;text-align:left;margin:4px 0}'+
 '.edXCard input.edXIn{font-size:1rem}';
 var stx=document.createElement('style');stx.id='ed-x-css';stx.textContent=css;document.head.appendChild(stx);
}catch(e){}
window.__edX={build:html,bind:bind,grade:grade,items:items};
})();
