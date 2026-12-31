-- 14: إحصائيات لوحة الإدارة بجملة واحدة (count) بدل جلب الجداول كاملة إلى دالة Edge
-- كانت admin_stats في دالة support Edge تجلب كل صفوف ed_support_tickets وed_error_events
-- وed_email_queue وsubscriptions وreferrals ثم تعدّها في JavaScript — يزداد الزمن والذاكرة
-- خطيًا مع عدد المستخدمين. الآن تعدّ قاعدة البيانات وتُرجع jsonb واحدًا.
-- نفس تعريف الأرقام السابق حرفيًا (pro_active = plan='pro' و current_period_end > now()).

create or replace function public.ed_admin_stats()
returns jsonb
language sql
stable
security definer
set search_path to 'public', 'auth'
as $function$
  select jsonb_build_object(
    'users',              (select count(*) from auth.users),
    'pro_active',         (select count(*) from public.subscriptions where plan = 'pro' and current_period_end > now()),
    'tickets_new',        (select count(*) from public.ed_support_tickets where status = 'new'),
    'tickets_total',      (select count(*) from public.ed_support_tickets),
    'errors_new',         (select count(*) from public.ed_error_events where status = 'new'),
    'errors_total',       (select count(*) from public.ed_error_events),
    'referrals_ok',       (select count(*) from public.referrals where status = 'rewarded'),
    'referrals_rejected', (select count(*) from public.referrals where status = 'rejected'),
    'email_pending',      (select count(*) from public.ed_email_queue where status = 'pending'),
    'email_sent',         (select count(*) from public.ed_email_queue where status = 'sent')
  );
$function$;

revoke all on function public.ed_admin_stats() from public, anon, authenticated;
grant execute on function public.ed_admin_stats() to service_role;
