-- 12: جدولة تنظيف الصوتيات القديمة (pg_cron) + حذف على دفعات
-- السبب: ed_voice_cleanup كانت تحذف كل الصفوف القديمة في جملة واحدة (قد تحبس الجدول/التخزين
-- عند نمو البيانات)، ولم تكن مجدولة أصلًا. الآن تعمل يوميًا 03:15 UTC بدفعات محدودة.

create extension if not exists pg_cron;

-- فهارس لعمود created_at حتى لا تفحص عمليات الحذف/العد الجداول كاملة
create index if not exists ed_voice_posts_created_idx on public.ed_voice_posts (created_at);
create index if not exists ed_voice_replies_created_idx on public.ed_voice_replies (created_at) where audio_path is not null;

create or replace function public.ed_voice_cleanup()
returns integer
language plpgsql
security definer
set search_path to 'public', 'storage'
as $function$
declare
  n int;
  total int := 0;
  b int := 0;
  p_batch constant int := 200;       -- أقصى عدد صفوف في الدفعة
  p_max_batches constant int := 50;  -- أقصى دفعات لكل مرحلة في التشغيل الواحد (10,000 صف)
  v_cut timestamptz := now() - interval '30 days';
  v_orph timestamptz := now() - interval '24 hours';
begin
  -- 1) ملفات التخزين: صوتيات المنشورات/الردود الأقدم من 30 يومًا + الملفات اليتيمة الأقدم من 24 ساعة
  b := 0;
  loop
    b := b + 1;
    exit when b > p_max_batches;
    with victims as (
      select o.name
        from storage.objects o
       where o.bucket_id = 'student-voices'
         and (
           o.name in (select audio_path from public.ed_voice_posts where created_at < v_cut and audio_path is not null)
           or o.name in (select audio_path from public.ed_voice_replies where created_at < v_cut and audio_path is not null)
           or (
             o.created_at < v_orph
             and not exists (select 1 from public.ed_voice_posts p where p.audio_path = o.name)
             and not exists (select 1 from public.ed_voice_replies r where r.audio_path = o.name)
           )
         )
       limit p_batch
    ),
    del as (
      delete from storage.objects o
       where o.bucket_id = 'student-voices' and o.name in (select name from victims)
       returning 1
    )
    select count(*) into n from del;
    total := total + n;
    exit when n < p_batch;
  end loop;

  -- 2) الردود القديمة
  b := 0;
  loop
    b := b + 1;
    exit when b > p_max_batches;
    delete from public.ed_voice_replies
     where id in (select id from public.ed_voice_replies where created_at < v_cut order by created_at limit p_batch);
    get diagnostics n = row_count;
    total := total + n;
    exit when n < p_batch;
  end loop;

  -- 3) المنشورات القديمة
  b := 0;
  loop
    b := b + 1;
    exit when b > p_max_batches;
    delete from public.ed_voice_posts
     where id in (select id from public.ed_voice_posts where created_at < v_cut order by created_at limit p_batch);
    get diagnostics n = row_count;
    total := total + n;
    exit when n < p_batch;
  end loop;

  return total;
end $function$;

revoke all on function public.ed_voice_cleanup() from public, anon, authenticated;
grant execute on function public.ed_voice_cleanup() to service_role;

-- الجدولة اليومية 03:15 UTC (06:15 بتوقيت السعودية) — يُعاد تسجيلها بأمان
select cron.unschedule('ed_voice_cleanup_daily') where exists (select 1 from cron.job where jobname = 'ed_voice_cleanup_daily');
select cron.schedule('ed_voice_cleanup_daily', '15 3 * * *', $$select public.ed_voice_cleanup()$$);
