// Support + admin + grouped error logging. Service-role only writes.
// Email: sends via Resend when RESEND_API_KEY secret exists; otherwise the
// message stays in ed_email_queue (pending) and is reported honestly.
const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY") || "";
const ADMIN_EMAIL = "mohamed552204993@gmail.com";
const cors = {"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization,apikey,content-type","Access-Control-Allow-Methods":"POST,OPTIONS"};
const J=(b:any,s=200)=>new Response(JSON.stringify(b),{status:s,headers:{...cors,"Content-Type":"application/json"}});
async function db(path:string,init:RequestInit={}){
  const r=await fetch(`${SUPABASE_URL}/rest/v1/${path}`,{...init,headers:{
    apikey:SERVICE,Authorization:`Bearer ${SERVICE}`,"Content-Type":"application/json",
    Prefer:"return=representation",...(init.headers||{})}});
  const t=await r.text(); let j:any=null; try{j=JSON.parse(t)}catch{}
  if(!r.ok) throw new Error(`db_${r.status}:${t.slice(0,200)}`);
  return j;
}
async function userOf(req:Request){
  const auth=req.headers.get("authorization")||"";
  if(!auth.startsWith("Bearer ")||auth.slice(7)===ANON) return null;
  const r=await fetch(`${SUPABASE_URL}/auth/v1/user`,{headers:{apikey:ANON||SERVICE,Authorization:auth}});
  if(!r.ok) return null; const u=await r.json();
  return u&&u.id?u:null;
}

async function authAdmin(path:string,init:RequestInit={}){
  const r=await fetch(`${SUPABASE_URL}/auth/v1/admin/${path}`,{...init,headers:{
    apikey:SERVICE,Authorization:`Bearer ${SERVICE}`,"Content-Type":"application/json",
    ...(init.headers||{})}});
  const t=await r.text(); let j:any=null; try{j=JSON.parse(t)}catch{}
  if(!r.ok) throw new Error(`auth_${r.status}:${t.slice(0,200)}`);
  return j;
}
async function resolveTarget(email:string){
  const r=await db("rpc/ed_admin_resolve_user",{method:"POST",
    body:JSON.stringify({p_email:email})});
  if(!r||!r.user_id) return null;
  return r;
}
// Admin actions target by user_id (never an email parsed from card
// text); the email is resolved server-side from auth.users and is
// only used for the typed confirmation + audit log.
async function resolveTargetById(userId:string){
  const r=await db("rpc/ed_admin_resolve_user_by_id",{method:"POST",
    body:JSON.stringify({p_user:userId})}).catch(()=>null);
  if(!r||!r.user_id||!r.email) return null;
  return r;
}
const UUID_RE=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// Per-isolate flood guard for unauthenticated log_error (the DB
// function additionally dedupes fingerprints and caps alerts).
const errBuckets=new Map<string,{start:number,n:number}>();
function errAllowed(req:Request){
  const ip=(req.headers.get("cf-connecting-ip")||
    (req.headers.get("x-forwarded-for")||"").split(",")[0]||"unknown").trim();
  const now=Date.now(),b=errBuckets.get(ip);
  if(!b||now-b.start>=60000){errBuckets.set(ip,{start:now,n:1});
    if(errBuckets.size>5000)errBuckets.clear();return true;}
  b.n++;return b.n<=30;
}
// Admin allowlist is public.ed_support_admins(email) on the live schema
// (there is no ed_admins table). Cached 60s; hardcoded owner email is
// only a fallback if the table read itself fails, to avoid lockout.
let adminCache:{at:number,emails:Set<string>}|null=null;
async function isAdmin(u:any){
  if(!u||!u.email) return false;
  const email=String(u.email).toLowerCase();
  try{
    if(!adminCache||Date.now()-adminCache.at>20000){
      const rows=await db("ed_support_admins?select=email");
      adminCache={at:Date.now(),emails:new Set((rows||[]).map((r:any)=>String(r.email||"").toLowerCase()))};
    }
    return adminCache.emails.has(email);
  }catch{ return email===ADMIN_EMAIL; }
}
// P2-11: إعادة تأكيد هوية المشرف قبل الإجراءات الخطرة (إنذار/حظر، رفع حظر،
// حذف حساب). تُقبل فقط شهادة وصول صدرت خلال 300 ثانية لنفس المستخدم
// ويُتحقق منها مع خدمة المصادقة (لا تُقبل شهادة منتهية أو لحساب آخر).
function jwtPayload(t:string){try{
  const p=t.split(".")[1]||"";const s=p.replace(/-/g,"+").replace(/_/g,"/");
  return JSON.parse(atob(s+"===".slice((s.length+3)%4)));
}catch{return null}}
async function freshReauth(tok:any,u:any){
  const t=clip(tok,4096); if(t.length<20||!u||!u.id) return false;
  const p=jwtPayload(t); if(!p||p.sub!==u.id) return false;
  const iat=Number(p.iat||0); if(!iat) return false;
  const age=Date.now()/1000-iat; if(age<-60||age>300) return false;
  try{
    const r=await fetch(`${SUPABASE_URL}/auth/v1/user`,{headers:{
      apikey:ANON||SERVICE,Authorization:`Bearer ${t}`}});
    if(!r.ok) return false; const j=await r.json(); return !!(j&&j.id===u.id);
  }catch{return false}
}
const REAUTH_ACTIONS:Record<string,boolean>={admin_warn:true,admin_unban:true,admin_delete_account:true};
async function rateHit(bucket:string,key:string,limit:number,win:number){
  try{
    const r=await db("rpc/ed_rate_hit",{method:"POST",body:JSON.stringify(
      {p_bucket:bucket,p_key:key,p_limit:limit,p_window_seconds:win})});
    return r===true||r==="true";
  }catch{return null}
}
const clip=(v:any,n:number)=>String(v??"").trim().slice(0,n);
async function queueEmail(subject:string,body:string,kind:string,ref:string){
  const rows=await db("ed_email_queue",{method:"POST",body:JSON.stringify(
    {to_email:ADMIN_EMAIL,subject,body,kind,ref})});
  const row=Array.isArray(rows)?rows[0]:rows;
  const key=Deno.env.get("RESEND_API_KEY");
  if(!key||!row) return {queued:true,sent:false,reason:"no_email_service"};
  try{
    const r=await fetch("https://api.resend.com/emails",{method:"POST",
      headers:{Authorization:`Bearer ${key}`,"Content-Type":"application/json"},
      body:JSON.stringify({from:Deno.env.get("SUPPORT_FROM")||"English Diploma <onboarding@resend.dev>",
        to:[ADMIN_EMAIL],subject,text:body})});
    if(!r.ok) throw new Error("resend_"+r.status);
    await db(`ed_email_queue?id=eq.${row.id}`,{method:"PATCH",
      body:JSON.stringify({status:"sent",attempts:1,sent_at:new Date().toISOString()})});
    return {queued:true,sent:true};
  }catch(e){
    await db(`ed_email_queue?id=eq.${row.id}`,{method:"PATCH",
      body:JSON.stringify({status:"failed",attempts:1,last_error:String(e).slice(0,200)})}).catch(()=>{});
    return {queued:true,sent:false,reason:"send_failed"};
  }
}
Deno.serve(async(req)=>{
  if(req.method==="OPTIONS") return new Response("ok",{headers:cors});
  if(req.method!=="POST") return J({ok:false,error:"method"},405);
  let b:any={}; try{b=await req.json()}catch{}
  const ALIAS:Record<string,string>={ticket_create:"create_ticket",submit_ticket:"create_ticket",
    tickets_mine:"my_tickets",me:"whoami",stats:"admin_stats",students:"admin_students",
    list:"admin_list",bans:"admin_bans",warn:"admin_warn",unban:"admin_unban",
    delete_account:"admin_delete_account",tickets:"admin_tickets",errors:"admin_errors"};
  const rawAction=clip(b.action,40);
  const action=ALIAS[rawAction]||rawAction, u=await userOf(req);
  try{
    if(action==="log_error"){
      if(!errAllowed(req)) return J({ok:false,error:"rate_limited"},429);
      const r=await db("rpc/ed_log_error",{method:"POST",body:JSON.stringify({
        p_kind:clip(b.kind,60)||"error",p_message:clip(b.message,500)||"unknown",
        p_page:clip(b.page,200),p_device:clip(b.device,200),p_app_version:clip(b.app_version,40)})});
      // Email only when the DB says alert (deduped fingerprint,
      // global alert cap); old DB shape falls back to first sight.
      let email=null;
      if(r&&(r.alert===true||(r.alert===undefined&&r.occurrences===1))){
        email=await queueEmail(`[English Diploma] خطأ جديد: ${clip(b.kind,60)}`,
          `النوع: ${clip(b.kind,60)}\nالرسالة: ${clip(b.message,500)}\nالصفحة: ${clip(b.page,200)}\nالوقت: ${new Date().toISOString()}`,
          "error",r.fingerprint);
      }
      return J({ok:true,...r,email});
    }
    if(!u) return J({ok:false,error:"unauthorized"},401);
    if(action==="create_ticket"){
      const ban=await db("rpc/ed_ban_status",{method:"POST",
        body:JSON.stringify({p_user:u.id})}).catch(()=>null);
      if(ban&&ban.banned) return J({ok:false,error:"account_banned"},403);
      const title=clip(b.title,140),body=clip(b.body,4000);
      if(title.length<3||body.length<5) return J({ok:false,error:"invalid"},400);
      // P1-10: حدود ذرية (عدّاد في قاعدة البيانات) بدل قراءة ثم إدراج —
      // 5 تذاكر/ساعة لكل مستخدم + 200/ساعة على مستوى المشروع.
      const uHit=await rateHit("support_ticket_user",u.id,5,3600);
      if(uHit===false) return J({ok:false,error:"rate_limited"},429);
      const gHit=await rateHit("support_ticket_global","all",200,3600);
      if(gHit===false) return J({ok:false,error:"rate_limited"},429);
      const rows=await db("ed_support_tickets",{method:"POST",body:JSON.stringify({
        user_id:u.id,user_email:u.email||null,
        user_name:clip(u.user_metadata?.full_name||u.user_metadata?.name,120)||null,
        category:clip(b.category,40)||"other",title,body,
        device:clip(b.device,200),app_version:clip(b.app_version,40),platform:clip(b.platform,20)})});
      const t=rows[0];
      const email=await queueEmail(`[English Diploma] بلاغ دعم ${t.ref}: ${title}`,
        `المرجع: ${t.ref}\nالطالب: ${t.user_name||"-"} (${t.user_email||"-"})\nالنوع: ${t.category}\nالعنوان: ${title}\n\n${body}\n\nالجهاز: ${t.device||"-"} · النسخة: ${t.app_version||"-"} · ${t.created_at}`,
        "ticket",t.ref);
      return J({ok:true,ticket:{ref:t.ref,status:t.status,created_at:t.created_at},email});
    }
    if(action==="my_tickets"){
      const rows=await db(`ed_support_tickets?user_id=eq.${u.id}&select=ref,category,title,status,admin_reply,created_at,updated_at&order=created_at.desc&limit=30`);
      return J({ok:true,tickets:rows,is_admin:await isAdmin(u)});
    }
    if(action==="whoami") return J({ok:true,email:u.email,is_admin:await isAdmin(u),version:"20261227-admin-delete-fix-v3"});
    if(action==="ban_status"){
      const r=await db("rpc/ed_ban_status",{method:"POST",
        body:JSON.stringify({p_user:u.id})}).catch(()=>null);
      return J({ok:true,...(r||{banned:false,warnings:0})});
    }
    // ---- admin only below ----
    if(!(await isAdmin(u))) return J({ok:false,error:"forbidden"},403);
    if(REAUTH_ACTIONS[action]&&!(await freshReauth(b.reauth_token,u)))
      return J({ok:false,error:"reauth_required"},401);
    if(action==="admin_stats"){
      // Fast path: one DB-side count (migration 14). Falls back to the old
      // row-fetching path only if the RPC is unavailable.
      const fast=await db("rpc/ed_admin_stats",{method:"POST",body:"{}"}).catch(()=>null);
      if(fast&&typeof fast==="object"&&!Array.isArray(fast)&&typeof fast.users==="number")
        return J({ok:true,stats:fast});
      const [tickets,errors,queue,users,subs,refs]=await Promise.all([
        db("ed_support_tickets?select=status"),db("ed_error_events?select=status,occurrences"),
        db("ed_email_queue?select=status"),
        db("rpc/ed_admin_users_count",{method:"POST",body:"{}"}).catch(()=>null),
        db("subscriptions?select=plan,status,current_period_end").catch(()=>[]),
        db("referrals?select=status").catch(()=>[])]);
      const now=Date.now();
      return J({ok:true,stats:{
        users:(typeof users==="number"?users:null),
        pro_active:(subs||[]).filter((s:any)=>s.plan==="pro"&&s.current_period_end&&new Date(s.current_period_end).getTime()>now).length,
        tickets_new:tickets.filter((t:any)=>t.status==="new").length,tickets_total:tickets.length,
        errors_new:errors.filter((e:any)=>e.status==="new").length,errors_total:errors.length,
        referrals_ok:(refs||[]).filter((r:any)=>r.status==="rewarded").length,
        referrals_rejected:(refs||[]).filter((r:any)=>r.status==="rejected").length,
        email_pending:queue.filter((q:any)=>q.status==="pending").length,
        email_sent:queue.filter((q:any)=>q.status==="sent").length}});
    }
    if(action==="admin_students"){
      const rows=await db("rpc/ed_admin_students",{method:"POST",
        body:JSON.stringify({p_pro_only:!!b.pro_only})});
      return J({ok:true,students:Array.isArray(rows)?rows:[]});
    }
    if(action==="admin_list"){
      const kind=clip(b.kind,30);
      if(kind==="students"||kind==="pro"){
        const rows=await db("rpc/ed_admin_students",{method:"POST",body:JSON.stringify({p_pro_only:kind==="pro"})});
        return J({ok:true,items:Array.isArray(rows)?rows:[]});
      }
      if(kind==="tickets_new") return J({ok:true,items:await db("ed_support_tickets?status=eq.new&select=ref,title,user_name,user_email,status,created_at&order=created_at.desc&limit=100")});
      if(kind==="errors_new") return J({ok:true,items:await db("ed_error_events?status=eq.new&select=kind,message,occurrences,last_seen&order=last_seen.desc&limit=100")});
      if(kind==="ref_ok"||kind==="ref_rej"){
        const rows=await db("rpc/ed_admin_referrals",{method:"POST",body:JSON.stringify({p_status:kind==="ref_ok"?"rewarded":"rejected"})});
        return J({ok:true,items:Array.isArray(rows)?rows:[]});
      }
      if(kind==="email_pending"||kind==="email_sent")
        return J({ok:true,items:await db(`ed_email_queue?status=eq.${kind==="email_pending"?"pending":"sent"}&select=subject,kind,ref,status,created_at,sent_at,last_error&order=created_at.desc&limit=100`)});
      return J({ok:false,error:"invalid"},400);
    }

    if(action==="admin_bans"){
      const rows=await db("rpc/ed_admin_bans",{method:"POST",body:"{}"});
      return J({ok:true,bans:Array.isArray(rows)?rows:[]});
    }
    if(action==="admin_warn"||action==="admin_unban"||action==="admin_delete_account"){
      const userId=clip(b.user_id,64);
      if(!UUID_RE.test(userId)) return J({ok:false,error:"invalid_target"},400);
      const target=await resolveTargetById(userId);
      if(!target) return J({ok:false,error:"user_not_found"},404);
      const email=String(target.email).toLowerCase();
      if(email===ADMIN_EMAIL) return J({ok:false,error:"invalid_target"},400);
      const adm=await db(`ed_support_admins?email=eq.${encodeURIComponent(email)}&select=email`).catch(()=>[]);
      if(Array.isArray(adm)&&adm.length) return J({ok:false,error:"cannot_moderate_admin"},400);
      if(action==="admin_warn"){
        const days=Number(b.days);
        if(days!==3&&days!==7) return J({ok:false,error:"invalid_days"},400);
        await authAdmin(`users/${target.user_id}`,{method:"PUT",
          body:JSON.stringify({ban_duration:days===3?"72h":"168h"})});
        await authAdmin(`users/${target.user_id}/logout`,{method:"POST",
          body:JSON.stringify({scope:"global"})}).catch(()=>{});
        const r=await db("rpc/ed_admin_record_ban",{method:"POST",body:JSON.stringify(
          {p_user:target.user_id,p_email:email,p_days:days,p_admin:u.email})});
        return J({ok:true,...r});
      }
      if(action==="admin_unban"){
        await authAdmin(`users/${target.user_id}`,{method:"PUT",
          body:JSON.stringify({ban_duration:"none"})});
        await db("rpc/ed_admin_record_unban",{method:"POST",body:JSON.stringify(
          {p_user:target.user_id,p_email:email,p_admin:u.email})});
        return J({ok:true});
      }
      // permanent deletion: typed-email confirmation is enforced here too
      if(clip(b.confirm_email,200).toLowerCase()!==email)
        return J({ok:false,error:"confirm_mismatch"},400);
      // Stage-labelled errors: the panel only shows «تعذّر الحذف», so
      // the response/log must say which step failed instead of a
      // generic 502. The account stays banned + email-blocked after
      // prepare, so retrying the same delete is always safe.
      let stage="prepare";
      try{
        const prep=await db("rpc/ed_admin_prepare_delete",{method:"POST",body:JSON.stringify(
          {p_user:target.user_id,p_email:email,p_admin:u.email})});
        // lock the account first so it cannot enter even if a later step fails
        await authAdmin(`users/${target.user_id}`,{method:"PUT",
          body:JSON.stringify({ban_duration:"876000h"})}).catch(()=>{});
        stage="storage";
        const paths=new Set<string>(Array.isArray(prep?.paths)
          ?prep.paths.filter((x:any)=>typeof x==="string") :[]);
        // Auth refuses to delete a user who still owns Storage
        // objects, including orphans no post/reply row points at
        // (upload succeeded, publish did not). List the student's
        // whole folder, not only the paths prepare returned.
        for(let offset=0;;offset+=1000){
          const lr=await fetch(`${SUPABASE_URL}/storage/v1/object/list/student-voices`,
            {method:"POST",headers:{apikey:SERVICE,Authorization:`Bearer ${SERVICE}`,
              "Content-Type":"application/json"},
             body:JSON.stringify({prefix:`${target.user_id}/`,limit:1000,offset})});
          if(!lr.ok) break; // fall back to prepare paths; delete below is verified
          const items=await lr.json().catch(()=>[]);
          if(!Array.isArray(items)||!items.length) break;
          for(const it of items)
            if(it&&typeof it.name==="string"&&it.id) paths.add(`${target.user_id}/${it.name}`);
          if(items.length<1000) break;
        }
        if(paths.size){
          const dr=await fetch(`${SUPABASE_URL}/storage/v1/object/student-voices`,
            {method:"DELETE",headers:{apikey:SERVICE,Authorization:`Bearer ${SERVICE}`,
              "Content-Type":"application/json"},
             body:JSON.stringify({prefixes:[...paths]})});
          if(!dr.ok) throw new Error(`storage_${dr.status}:${(await dr.text()).slice(0,200)}`);
        }
        stage="delete_user_data";
        await db("rpc/ed_admin_delete_user_data",{method:"POST",
          body:JSON.stringify({p_user:target.user_id})});
        stage="auth_delete";
        await authAdmin(`users/${target.user_id}`,{method:"DELETE"});
      }catch(e){
        return J({ok:false,error:`delete_${stage}_failed`,detail:String(e).slice(0,300)},502);
      }
      return J({ok:true,deleted:email});
    }
    if(action==="admin_tickets")
      return J({ok:true,tickets:await db("ed_support_tickets?select=*&order=created_at.desc&limit=50")});
    if(action==="admin_update_ticket"){
      const st=clip(b.status,20);
      if(!["new","in_progress","resolved","closed"].includes(st)) return J({ok:false,error:"invalid"},400);
      const rows=await db(`ed_support_tickets?ref=eq.${encodeURIComponent(clip(b.ref,40))}`,
        {method:"PATCH",body:JSON.stringify({status:st,admin_reply:clip(b.reply,2000)||null,updated_at:new Date().toISOString()})});
      return J({ok:true,ticket:rows[0]||null});
    }
    if(action==="admin_errors")
      return J({ok:true,errors:await db("ed_error_events?select=*&order=last_seen.desc&limit=50")});
    if(action==="admin_update_error"){
      const st=clip(b.status,20);
      if(!["new","in_progress","resolved"].includes(st)) return J({ok:false,error:"invalid"},400);
      await db(`ed_error_events?fingerprint=eq.${encodeURIComponent(clip(b.fingerprint,64))}`,
        {method:"PATCH",body:JSON.stringify({status:st})});
      return J({ok:true});
    }
    return J({ok:false,error:"unknown_action"},400);
  }catch(e){
    // L-5 (round-3 audit): never echo the raw exception text back to the client.
    // Log it server-side and return a generic error code.
    console.error("support_fn_error", e);
    return J({ok:false,error:"internal_error"},500);
  }
});
