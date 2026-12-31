-- 15: ميزانية يومية لكل ميزة ذكاء + تنبيهات 50% / 80% / 95%
-- الهدف: سقف واضح لكل ميزة على مستوى المشروع (لا لكل طالب) حتى لا يستهلك
-- استعمالٌ كثيف لميزة واحدة حصة المزوّد ويُسقط بقية الميزات، مع رسالة انشغال
-- صادقة عند بلوغ السقف بدل خطأ المزوّد الغامض.
-- لا تغيير على الحصة اليومية لكل طالب (ai_usage / ed_ai_consume) ولا على المجانية.
--
-- الإعدادات في app_settings (قابلة للتغيير من لوحة Supabase بلا نشر):
--   ai_budget_total          سقف كل الميزات معًا في اليوم (0 = بلا سقف)
--   ai_budget_tutor_chat     المحادثة والدروس مع المدرس الذكي
--   ai_budget_writing_check  تصحيح الكتابة
--   ai_budget_speaking_check فحص المحادثة/النطق
--   ai_budget_exam           ميزات الامتحانات الدولية (مجانية حاليًا)
--   ai_budget_voice_chat     المحادثة الصوتية
--   ai_budget_why_wrong      «ليش غلط؟» (له أيضًا سقف خاص في الدالة WHY_WRONG_DAILY_CAP)
--   ai_budget_dictionary     القاموس/ترجمة الكلمة
-- القيمة 0 تعني «بلا سقف» (يُحسب الاستهلاك فقط). القيم الافتراضية أدناه سخية
-- جدًا مقارنة بالاستهلاك الحالي (بضعة نداءات يوميًا) فلا تغيّر شيئًا اليوم.

create table if not exists public.ed_ai_budget_daily (
  feature text not null,
  day date not null default current_date,
  used integer not null default 0,
  primary key (feature, day)
);

create table if not exists public.ed_ai_alerts (
  id bigserial primary key,
  feature text not null,
  day date not null,
  threshold integer not null,
  used integer not null,
  cap integer not null,
  created_at timestamptz not null default now(),
  unique (feature, day, threshold)
);

alter table public.ed_ai_budget_daily enable row level security;
alter table public.ed_ai_alerts enable row level security;
revoke all on table public.ed_ai_budget_daily from public, anon, authenticated;
revoke all on table public.ed_ai_alerts from public, anon, authenticated;
grant all on table public.ed_ai_budget_daily to service_role;
grant all on table public.ed_ai_alerts to service_role;
grant usage, select on sequence public.ed_ai_alerts_id_seq to service_role;

insert into public.app_settings(key, value, updated_at) values
  ('ai_budget_total', to_jsonb(2000), now()),
  ('ai_budget_tutor_chat', to_jsonb(1000), now()),
  ('ai_budget_writing_check', to_jsonb(400), now()),
  ('ai_budget_speaking_check', to_jsonb(150), now()),
  ('ai_budget_exam', to_jsonb(400), now()),
  ('ai_budget_voice_chat', to_jsonb(150), now()),
  ('ai_budget_why_wrong', to_jsonb(300), now()),
  ('ai_budget_dictionary', to_jsonb(300), now())
on conflict (key) do nothing;

-- تُنادى مرة واحدة قبل كل توليد ذكاء. تُرجع allowed=false عند بلوغ سقف الميزة
-- أو السقف الكلي، وقائمة التنبيهات الجديدة (50/80/95%) إن كانت هذه أول مرة يُبلغ فيها.
create or replace function public.ed_ai_budget_hit(p_feature text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_feature text := lower(coalesce(nullif(btrim(p_feature), ''), 'other'));
  v_day date := current_date;
  v_cap int;
  v_total_cap int;
  v_used int;
  v_total int;
  v_t int;
  v_alerts jsonb := '[]'::jsonb;
begin
  if v_feature not in ('tutor_chat','writing_check','speaking_check','exam','voice_chat','why_wrong','dictionary') then
    v_feature := 'other';
  end if;
  v_cap := public.ed_setting_int('ai_budget_' || v_feature, 0);
  v_total_cap := public.ed_setting_int('ai_budget_total', 0);

  insert into public.ed_ai_budget_daily(feature, day, used) values (v_feature, v_day, 1)
  on conflict (feature, day) do update set used = public.ed_ai_budget_daily.used + 1
  returning used into v_used;

  select coalesce(sum(used), 0) into v_total
    from public.ed_ai_budget_daily where day = v_day;

  if v_cap > 0 then
    foreach v_t in array array[50, 80, 95] loop
      if v_used * 100 >= v_cap * v_t then
        insert into public.ed_ai_alerts(feature, day, threshold, used, cap)
          values (v_feature, v_day, v_t, v_used, v_cap)
          on conflict (feature, day, threshold) do nothing;
        if found then
          v_alerts := v_alerts || jsonb_build_object('feature', v_feature, 'threshold', v_t, 'used', v_used, 'cap', v_cap);
        end if;
      end if;
    end loop;
  end if;

  if v_total_cap > 0 then
    foreach v_t in array array[50, 80, 95] loop
      if v_total * 100 >= v_total_cap * v_t then
        insert into public.ed_ai_alerts(feature, day, threshold, used, cap)
          values ('__total__', v_day, v_t, v_total, v_total_cap)
          on conflict (feature, day, threshold) do nothing;
        if found then
          v_alerts := v_alerts || jsonb_build_object('feature', '__total__', 'threshold', v_t, 'used', v_total, 'cap', v_total_cap);
        end if;
      end if;
    end loop;
  end if;

  return jsonb_build_object(
    'allowed', (v_cap = 0 or v_used <= v_cap) and (v_total_cap = 0 or v_total <= v_total_cap),
    'feature', v_feature,
    'used', v_used, 'limit', v_cap,
    'total_used', v_total, 'total_limit', v_total_cap,
    'alerts', v_alerts
  );
end $function$;

-- لقطة اليوم (للمراقبة من لوحة Supabase أو أي أداة إدارة): الاستهلاك + السقوف + التنبيهات
create or replace function public.ed_ai_budget_today()
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $function$
  select jsonb_build_object(
    'day', current_date,
    'total', (select coalesce(sum(used), 0) from public.ed_ai_budget_daily where day = current_date),
    'total_cap', public.ed_setting_int('ai_budget_total', 0),
    'usage', (select coalesce(jsonb_object_agg(feature, jsonb_build_object('used', used, 'cap', public.ed_setting_int('ai_budget_' || feature, 0))), '{}'::jsonb)
                from public.ed_ai_budget_daily where day = current_date),
    'alerts', (select coalesce(jsonb_agg(jsonb_build_object('feature', feature, 'threshold', threshold, 'used', used, 'cap', cap, 'at', created_at) order by created_at), '[]'::jsonb)
                 from public.ed_ai_alerts where day = current_date)
  );
$function$;

revoke all on function public.ed_ai_budget_hit(text) from public, anon, authenticated;
revoke all on function public.ed_ai_budget_today() from public, anon, authenticated;
grant execute on function public.ed_ai_budget_hit(text) to service_role;
grant execute on function public.ed_ai_budget_today() to service_role;
