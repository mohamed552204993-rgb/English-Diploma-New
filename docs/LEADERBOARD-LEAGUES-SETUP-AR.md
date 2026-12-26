# لوحة الصدارة والدوريات الأسبوعية والجوائز وأكواد الخصم — الإعداد

1. شغّل `supabase/migrations/20261226_leaderboard_leagues_rewards.sql` مرة واحدة
   في SQL Editor بمشروع `seerwlfzfbiunhghynch`. آمن لإعادة التشغيل، ولا يحتوي
   أي مفتاح سري. عند التشغيل تُزرع نقاط XP الحالية من `progress.data.xp`
   في المجموع العالمي فقط (لا في الأسبوع الحالي).
   الدوريات الثمانية بالترتيب (tier من 0 إلى 7): الحجري (Stone)،
   البرونزي (Bronze)، الحديدي (Iron)، الفضي (Silver)، الذهبي (Gold)،
   البلاتيني (Platinum)، الماسي (Diamond)، دوري الأبطال (Champions).
2. لا حاجة لأي مهمة مجدولة: أول استدعاء في أسبوع جديد يُنهي الأسابيع
   الماضية تلقائياً (صعود أول 10، هبوط آخر 5، كؤوس وجواهر).
3. إنشاء كود خصم/جواهر/أيام احترافية (من حساب الإدارة فقط، عبر SQL Editor):
   `select public.ed_create_redeem_code('WELCOME20','discount_percent',20,100,null);`
   الأنواع: `discount_percent` (1–100)، `pro_days` (1–365)، `gems` (1–10000).
   كود الخصم يُحفظ بحالة `pending_payment` لأن الدفع الشهري لم يُبنَ بعد؛
   لا يُخصم شيء ولا يُمنح احترافي مقابل خصم.

## دوال الواجهة (RPC) — كلها للمستخدم المسجّل فقط وتعيد jsonb

- `ed_record_xp(p_event_key text, p_source text, p_xp int, p_meta jsonb)`
  مصادر وحدود: `answer`≤2، `lesson_complete`/`curr_lesson`≤30،
  `unit_exam`≤40، `level_exam`/`daily_champion`≤100، `streak_bonus`≤20،
  `other`≤10، وسقف 500 XP/يوم. `p_event_key` ثابت لكل حدث (منع التكرار).
- `ed_leaderboard_global(p_limit int)` — `{ok, rows[{rank,display_name,
  total_xp,weekly_xp,tier,tier_name_ar,is_me}], me, total_players}`
- `ed_leaderboard_weekly(p_limit int)` — نفس الشكل بنقاط الأسبوع.
- `ed_my_league()` — `{ok, season{week_start,week_end,ends_at}, tier,
  tier_name_ar/en, group_size, group_capacity:30, promotion_zone:10,
  relegation_zone:5, my_rank, my_weekly_xp, my_total_xp,
  rows[{rank,display_name,weekly_xp,is_me,zone}], awards[]}`
- `ed_my_awards(p_limit int)` — جوائز الطالب.
- `ed_redeem_code(p_code text)` — خصم/أيام/جواهر؛ كود دعوة صديق يُعرَف
  ويعيد `reason:'referral_code'` مع إرشاد لخانة الدعوة، ولا يُستهلك هنا.
- `ed_finalize_week(p_week_start date)` — إدارة/خدمة فقط.

لا تُعرض أي إيميلات أو معرّفات مستخدمين آخرين في أي لوحة، ولا توجد
حسابات وهمية: كل الصفوف من مستخدمين حقيقيين ونقاطهم الفعلية.
