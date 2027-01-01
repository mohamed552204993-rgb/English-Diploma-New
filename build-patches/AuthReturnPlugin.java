package com.englishdiploma.standalone;
import android.content.Intent;
import android.net.Uri;
import androidx.browser.customtabs.CustomTabsIntent;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
/**
 * AuthReturn: يعيد نتيجة تسجيل الدخول (Google / البريد) إلى داخل التطبيق المثبّت.
 *  - openAuth(url): يفتح رابط Supabase/Google في Chrome Custom Tabs (متصفح حقيقي)
 *    بدل WebView، ثم يعود الرابط com.englishdiploma.standalone://auth-callback
 *    إلى التطبيق عبر intent-filter (onNewIntent أو getLaunchUrl عند البدء البارد).
 *  - getLaunchUrl(): يعيد رابط الإطلاق إن وُجد.
 * كل شيء داخل try/catch حتى لا يُسقط التطبيق بأي حال.
 */
@CapacitorPlugin(name = "AuthReturn")
public class AuthReturnPlugin extends Plugin {
    private String launchUrl() {
        try {
            Intent intent = getActivity().getIntent();
            if (intent == null) return null;
            Uri data = intent.getData();
            return data == null ? null : data.toString();
        } catch (Throwable t) {
            return null;
        }
    }
    @Override
    protected void handleOnNewIntent(Intent intent) {
        try { super.handleOnNewIntent(intent); } catch (Throwable ignored) {}
        try {
            if (intent == null) return;
            Uri data = intent.getData();
            String url = data == null ? null : data.toString();
            if (url == null || url.isEmpty()) return;
            try { getActivity().setIntent(intent); } catch (Throwable ignored) {}
            JSObject ret = new JSObject();
            ret.put("url", url);
            notifyListeners("authReturn", ret, true);
        } catch (Throwable ignored) {}
    }
    @PluginMethod
    public void getLaunchUrl(PluginCall call) {
        try {
            JSObject ret = new JSObject();
            ret.put("url", launchUrl());
            call.resolve(ret);
        } catch (Throwable t) {
            try { call.resolve(new JSObject()); } catch (Throwable ignored) {}
        }
    }
    @PluginMethod
    public void openAuth(PluginCall call) {
        try {
            String url = call.getString("url");
            if (url == null || url.isEmpty()) { call.reject("Missing url"); return; }
            Uri uri = Uri.parse(url);
            boolean opened = false;
            try {
                CustomTabsIntent.Builder builder = new CustomTabsIntent.Builder();
                builder.setShowTitle(true);
                CustomTabsIntent customTabs = builder.build();
                customTabs.launchUrl(getActivity(), uri);
                opened = true;
            } catch (Throwable t) {
                opened = false;
            }
            if (!opened) {
                try {
                    Intent view = new Intent(Intent.ACTION_VIEW, uri);
                    view.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                    getContext().startActivity(view);
                    opened = true;
                } catch (Throwable t) {
                    opened = false;
                }
            }
            if (!opened) { call.reject("Could not open browser"); return; }
            call.resolve();
        } catch (Throwable t) {
            try { call.resolve(); } catch (Throwable ignored) {}
        }
    }
}
