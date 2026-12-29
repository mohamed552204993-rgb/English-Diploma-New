# تشخيص «تعذّر فتح ملف هذا الطالب الآن» — 29 ديسمبر 2026

المشروع: https://github.com/mohamed552204993-rgb/English-Diploma-New (فرع main، HEAD bb975e7)
Supabase: seerwlfzfbiunhghynch · مفتاح publishable: sb_publishable_5rLCTydWUpI7uNQo5nRQbA_4k90yixl
الحساب التجريبي: /workspace/apk_trial/creds.json (uid 735a9185-d577-42f2-942a-2703febdc678)

## الردود الحية (بعد تسجيل دخول حقيقي بكلمة المرور)
- `ed_social_profile` بجسم `{}` → **200** `{"ok": true, "profile": {user_id, username:"diploma_827aa0c3", display_name:"محمد", friend_code:"XVS-ZBRE6", hide_stats:false, profile_visibility:"everyone", friend_requests_from:"everyone", recordings_visibility:"public", bio:null, avatar_url:null}}` (ذاتي فقط، بلا إحصاءات).
- `ed_social_profile` بجسم `{"p_user": <أي uuid>}` (ذاتي أو 3 طلاب من لوحة المتصدرين) → **400** `{"code":"22P02","message":"invalid input syntax for type json","details":"Token \"profiles\" is invalid."}`.
- `ed_social_profile` بجسم `{"p_user": null}` → **400** `{"code":"P0001","message":"not_found"}`.
- `ed_social_profile` بلا مصادقة → **401** `42501 permission denied for function ed_social_profile`.
- GET على الدالة بلا جسم → **405** `25006 cannot execute INSERT in a read-only transaction` (أي أن النسخة الحية تكتب/تنشئ صفوفًا).
- `ed_social_card(p_user)` → 403 42501 permission denied · `ed_social_card(p_me,p_uid)` → 403 42501.
- `ed_social_search` → 404 PGRST202 (غير موجودة) · `ed_user_block` → 404 · `ed_sp_rows`/`ed_sp_profile_row`/`ed_sp_bool`/`ed_sp_are_friends`/`ed_sp_friends_count` → 404 (غير موجودة على الحي).
- تعمل على الحي: `ed_friend_code_lookup(p_code)` (200، ترجع user بلا stats: xp, level, relation, username, avatar_url, restricted, display_name, friends_count, last_active_at, requests_closed)، `ed_friend_suggestions()` (200، قائمة طلاب: xp, level, user_id, relation, username, avatar_url, display_name, friends_count, last_active_at, mutual_friends, requests_closed)، `ed_leaderboard_global()` (rows: rank, tier, is_me, user_id, total_xp, weekly_xp, avatar_url, display_name, tier_name_ar)، `ed_friend_requests_list()` → {ok, incoming:[], outgoing:[]}، `ed_friends_list()` → {ok, friends:[]}، `ed_my_friend_code()` → {ok, friend_code}، `ed_social_update_profile()` → 200 {ok, profile}.
- جداول REST: `profiles` 200 (user_id, display_name, referral_code, referred_by, created_at) · `progress` 200 (صف المستخدم فقط) · `ed_friendships`/`ed_friend_requests`/`ed_user_blocks`/`ed_xp_totals`/`ed_awards`/`ed_league_members` 200 · `ed_profiles`/`ed_certificates`/`ed_voice_posts` 403.

## السبب الجذري
1. النسخة الحية من `ed_social_profile(p_user)` ليست نسخة أي migration في المستودع: المستودع يعيد jsonb مسطحًا (ok/user_id/...)، والحي يعيد `{ok, profile}`. النسخة الحية:
   - تعمل فقط عند حذف الوسيط `p_user` من الجسم (ذاتي)؛
   - تفشل 400/22P02 لأي `p_user` غير فارغ بسبب تحويل `'profiles'` إلى json داخل جسمها؛
   - تفشل 400/not_found عند `p_user: null` صريحًا.
2. العميل يرسل دائمًا `{p_user: target}` (أو `{p_user: null}` للذات) في كل مسارات الفتح (المتصدرين، البحث، الأصدقاء، renderMe، renderPrivacy)؛ لذلك كل فتح لملف طالب (وحتى «ملفي») يفشل، بينما طلب الصداقة (ed_friend_request_send(p_user_id)) ينجح لأنه دالة أخرى.
3. `openProfileRpc` في كتلة profile-open-root يجرّب ed_social_profile ثم ed_social_card(p_user) ثم ed_social_card(p_me,p_uid) — والثلاثة تفشل (400 ثم 403 ثم 403)، فيرجع آخر فشل ويظهر التوست.

## الملفات ذات الصلة
- docs/app/index.html (10.6MB) — نسخة الويب المنشورة على GitHub Pages (/docs).
- build-patches/patch-html.mjs — مصدر بناء APK (يطبّق التعديلات على www/index.html من الـzip).
- supabase/migrations/20261229_social_profile_card.sql (النسخة الصحيحة غير المنشورة فعليًا)، 20261229_social_rpc_align.sql، 20261227_social.sql (ed_social_profile القديمة).

## الحل المُنفَّذ (29 ديسمبر 2026)
1. **إصلاح جذري في قاعدة البيانات** — `supabase/migrations/20261229_social_profile_live_fix.sql`:
   يعيد تعريف `public.ed_social_profile(p_user uuid default null)` بنسخة لا تلمس جدول `profiles` مباشرة، تقرأ من الدوال المساعدة الموجودة (`ed_sp_rows`/`ed_sp_profile_row`/`ed_sp_bool`/`ed_sp_are_friends`/`ed_sp_friends_count`) داخل كتل محمية، وتعيد الغلاف `{ok:true, profile:{...}}` بنفس المفاتيح (ok, user_id, display_name, username, avatar_url, relation, restricted, requests_closed, bio, joined_at, last_active_at, xp, total_xp, level, friends_count, progress_pct, stats{...}, certificates, awards, settings).
   - `p_user` فارغ → ملف المستدعي (نفس سلوك النسخة الحية `{}`).
   - uuid غير موجود → `{ok:false, error:'not_found'}` (200) بدل 400.
   - EXECUTE لـ authenticated و service_role فقط (revoke من public/anon)، ثم `notify pgrst, 'reload schema'`.
   - **مُختبرة على PostgreSQL 16 محليًا** (`local_sql_test.sh`): قبلها 22P02 لكل uuid، بعدها 200 لـ Hezam (relation request_sent، A1→A2، xp 241، دروس 60، أوسمة) ولـ لميس (restricted=true عند visibility=friends) وللملف الذاتي (settings + stats: 167 درسًا، 100%)، والمجهول uuid → ok:false، و anon → permission denied، وإعادة التطبيق idempotent، وتعمل حتى مع غياب جداول profiles/ed_* (table-agnostic).
   - **تحتاج تشغيلًا يدويًا** من SQL Editor في مشروع Supabase (لا يوجد وصول لتنفيذ SQL من هنا).
2. **إصلاح فوري في العميل** (يعمل قبل تشغيل الـmigration) — الطبقة `english-diploma-profile-live-fallback` في `docs/app/index.html` (و`build-patches/profile-live-fallback.layer.html` + `build-patches/patch-html.mjs` لبناء APK):
   - تغلّف `__edVoiceShare.rpc` أخيرًا لـ `ed_social_profile`: تجرّب `ed_social_profile(p_user)` ثم `ed_social_card(p_user)` ثم **تجميع حي** من الدوال التي تعمل فعلًا على الخادم (`ed_search_users` بتلميح الاسم، `ed_friend_suggestions`، `ed_friends_list`، `ed_friend_requests_list`، `ed_leaderboard_global`، `ed_my_league`، `ed_friend_code_lookup`) وتُخزّن البطاقات في ذاكرة مؤقتة بحسب user_id؛ وللملف الذاتي: `ed_social_profile({})` + صف `progress` + عدد الأصدقاء.
   - تعيد الغلاف `{ok:true, status:200, j:<البطاقة المسطحة>}` الذي تتوقعه كل دوال الواجهة (renderMe/renderPrivacy/openProfile/openStudent).
   - تُرفع طبقة الملف (`[data-p-back]`) فوق نافذة المجتمع (`#edSocOv` عند 100060) لأنها كانت تُفتح خلفها (z-index 100001).
   - `p_name` أُضيف إلى جسم الطلب في مساري openStudent لتلميح البحث.
   - رُفع كاش `docs/app/sw.js` إلى v46.
3. **الاختبار الحي (Playwright + Chromium، حساب تجريبي مسجل، 412×915، عربي)**:
   - المتصدرون: النقر على Mohammed Hezam → بطاقة «Mohammed Hezam · A2 · 241 XP · ⏳ طلب الصداقة قيد الانتظار» (لقطة: shot_profile_from_lb.png).
   - البحث: «hezam» → النتيجة «طلب مرسل» → النقر على الاسم → بطاقة الملف كاملة (A2، 241 XP، دروس —، أصدقاء 0، حظر/إبلاغ) (shot_profile_from_search.png).
   - اقتراحات الأصدقاء: النقر على «الملف الشخصي» لـ Test Inviter → بطاقة A2/127 XP مع «إضافة صديق» (shot_profile_from_suggestions.png).
   - «ملفي» و«الخصوصية»: تُعرض بيانات المستدعي كاملة (C2، 100%، سلسلة 2، إعدادات الخصوصية بثلاث قوائم) (shot_me.png / shot_privacy.png).
   - بلا تلميح: Test Invitee 1224 (A1/40) ولميس (A1/50) تُفتح من التجميع؛ uuid مجهول يعيد ok:false.
   - لا أخطاء JS، والدروس تفتح طبيعيًا (دخان: فتح مستوى A2 ثم درس «الماضي البسيط»).
   - نفس الاختبارات نجحت على `www/index.html` الناتج من `patch-html.mjs` (بناء APK): 10,683,712 بايت ويحتوي الطبقة.
## تطبيق الـmigration على القاعدة الحية (29 ديسمبر 2026، بعد تفعيل موصل Supabase)
- طُبّقت على المشروع الحي `seerwlfzfbiunhghynch` (Postgres 17.12) عبر MCP Supabase `apply_migration` باسم `fix_ed_social_profile_live` ثم `fix_ed_social_profile_avatar_enrichment` — كلتاهما رجعت `{"success":true}`.
- ما تغيّر على الحي:
  - حُذف الـoverload الصفري `ed_social_profile()` القديم (كان يسبب «function is not unique» مع الوسيط الافتراضي)، وبقيت دالة واحدة `ed_social_profile(p_user uuid default null)`.
  - الدالة الجديدة table-agnostic وتقرأ أيضاً الصورة من `auth.users.raw_user_meta_data` (روابط https فقط) إن لم تكن في صف الملف.
  - الصلاحيات: `authenticated` و`service_role` فقط (anon → 401 42501).
- **التحقق الحي عبر PostgREST بجلسة مصادقة حقيقية** (الحساب التجريبي uid 735a9185…):
  - `ed_social_profile({p_user: Hezam})` → 200 `ok:true` · display_name «Mohammed Hezam» · level A2 · xp 241 · lessons_done 28 · progress_pct 17 · relation `request_sent` · awards (كأس الأسبوع الفضي، صعود للدوري البرونزي) · avatar_url من Google ✓ (كان قبل التطبيق 400 22P02).
  - `ed_social_profile({p_user: لميس})` → 200 ok:true · A1 · 50 XP · relation none · avatar Google ✓.
  - `ed_social_profile({})` و`{p_user:null}` → 200 ok:true · relation self · C2 · lessons 167 · 100% · settings (friend_requests_from/profile_visibility/recordings_visibility/hide_stats) ✓.
  - `ed_social_profile({p_user: uuid مجهول})` → 200 `{ok:false, error:"not_found"}` ✓.
  - anon → 401 42501 permission denied ✓.
  - `ed_social_update_profile` بالقيم الحالية → 200 ok:true (لم تتأثر بحذف الـoverload الصفري) ✓، و`ed_search_users` → 200 قائمة سليمة ✓.
- **الاختبار الحي للواجهة بعد التطبيق** (Playwright 412×915، `test_profile_ui.py` + فحص الشبكة): فتح ملف Hezam من المتصدرون أرسل `POST /rpc/ed_social_profile` → 200 وعرض البطاقة «Mohammed Hezam · A2 · 241 XP · نسبة التقدم 17% · طلب الصداقة قيد الانتظار» (لقطة: `profile_fix_artifacts/shot_live_after_migration.png`)، وكذلك من البحث والاقتراحات، و«ملفي»/«الخصوصية»، بلا أخطاء JS. لا استدعاء ناجحاً آخر للـfallback القديم (الاستدعاء الوحيد لـed_social_profile هو 200).
- طلب الصداقة التجريبي المرسل لـHezam بقي قائمًا (relation request_sent) ولم يُعد إنشاء أي حساب.

## الحالة
- مكتمل: إصلاح قاعدة البيانات مطبَّق على الحي ومُتحقق منه بجلسة حقيقية + طبقة العميل في `docs/app/index.html` و`patch-html.mjs` + اختبار حي بالنقر على كل مسارات الفتح + حزمة الملفات.
- متبقٍ: رفع `docs/app/index.html` (و`sw.js` v46) إلى GitHub Pages — توكن GitHub الحالي للقراءة فقط (403)، فالملفات جاهزة في `/workspace/profile_fix_artifacts/english-diploma-profile-fix-20261229.zip` والمستودع المحلي (فرع `fix-profile-live-fallback-20261229`).
