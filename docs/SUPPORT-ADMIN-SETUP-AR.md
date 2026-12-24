# الدعم الفني ولوحة الإدارة — الإعداد
1. شغّل `supabase/migrations/20261224_support_admin.sql` في SQL Editor بمشروع `seerwlfzfbiunhghynch`.
2. انشر Edge Function باسم `support` من `supabase/functions/support/index.ts` (Verify JWT: OFF — الدالة تتحقق بنفسها، وتسمح بتسجيل الأخطاء للضيوف).
3. الإيميل: بدون خدمة إيميل تبقى البلاغات والتنبيهات في `ed_email_queue` بحالة pending وتظهر في لوحة الإدارة. للإرسال الفعلي أضف سرّ `RESEND_API_KEY` (واختياري `SUPPORT_FROM`) في Function Secrets — لا تضع أي مفتاح في التطبيق أو GitHub.
4. الإدارة لحساب mohamed552204993@gmail.com فقط؛ زر اللوحة لا يظهر لغيره، والخادم يرفض غيره بـ403.
