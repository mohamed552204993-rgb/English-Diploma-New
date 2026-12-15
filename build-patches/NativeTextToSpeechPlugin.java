package com.englishdiploma.standalone;

import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.speech.tts.Voice;
import android.os.Bundle;
import com.getcapacitor.JSArray;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import java.util.ArrayDeque;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;

@CapacitorPlugin(name = "NativeTextToSpeech")
public class NativeTextToSpeechPlugin extends Plugin {
    private TextToSpeech tts;
    private volatile boolean initialized = false, ready = false;
    private final ArrayDeque<PluginCall> waiting = new ArrayDeque<>();
    private final ConcurrentHashMap<String, PluginCall> pending = new ConcurrentHashMap<>();

    @Override public void load() {
        tts = new TextToSpeech(getContext(), status -> {
            initialized = true;
            ready = status == TextToSpeech.SUCCESS && tts != null;
            if (ready) tts.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                @Override public void onStart(String id) {}
                @Override public void onDone(String id) { finish(id, null); }
                @Override public void onError(String id) { finish(id, "تعذر تشغيل الصوت على الجهاز"); }
                @Override public void onError(String id, int code) { onError(id); }
                @Override public void onStop(String id, boolean interrupted) { finish(id, null); }
            });
            getActivity().runOnUiThread(() -> {
                synchronized (waiting) {
                    while (!waiting.isEmpty()) {
                        PluginCall c = waiting.removeFirst();
                        if (ready) speakNow(c); else c.reject("محرك الصوت غير جاهز");
                    }
                }
            });
        });
    }

    @PluginMethod public void speak(PluginCall call) {
        String text = call.getString("text");
        if (text == null || text.trim().isEmpty()) { call.reject("Text is empty"); return; }
        if (!initialized) {
            synchronized (waiting) {
                if (waiting.size() >= 20) call.reject("قائمة انتظار الصوت ممتلئة");
                else waiting.addLast(call);
            }
            return;
        }
        if (!ready || tts == null) { call.reject("محرك تحويل النص إلى كلام غير متاح"); return; }
        speakNow(call);
    }

    private void speakNow(PluginCall call) {
        String text = call.getString("text");
        String tag = call.getString("lang", "en-US");
        String voiceName = call.getString("voiceName", "");
        float rate = (float)Math.max(.4, Math.min(1.5, call.getData().optDouble("rate", .9)));
        float pitch = (float)Math.max(.5, Math.min(2.0, call.getData().optDouble("pitch", 1.0)));
        float volume = (float)Math.max(0, Math.min(1, call.getData().optDouble("volume", 1.0)));
        getActivity().runOnUiThread(() -> {
            String id = UUID.randomUUID().toString();
            try {
                Locale locale = Locale.forLanguageTag(tag);
                int available = tts.isLanguageAvailable(locale);
                if (available < TextToSpeech.LANG_AVAILABLE) {
                    locale = Locale.US;
                    available = tts.isLanguageAvailable(locale);
                }
                if (available < TextToSpeech.LANG_AVAILABLE) {
                    call.reject("لا توجد لغة إنجليزية مثبتة في محرك الصوت"); return;
                }
                if (tts.setLanguage(locale) < TextToSpeech.LANG_AVAILABLE) {
                    call.reject("تعذر تفعيل لغة النطق: " + tag); return;
                }
                if (voiceName != null && !voiceName.trim().isEmpty()) {
                    Set<Voice> voices = tts.getVoices();
                    if (voices != null) for (Voice v : voices) {
                        if (voiceName.equals(v.getName()) && "en".equals(v.getLocale().getLanguage())) {
                            tts.setVoice(v); break;
                        }
                    }
                }
                tts.setSpeechRate(rate);
                tts.setPitch(pitch);
                Bundle params = new Bundle();
                params.putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, volume);
                pending.put(id, call);
                if (tts.speak(text, TextToSpeech.QUEUE_FLUSH, params, id) == TextToSpeech.ERROR) {
                    pending.remove(id); call.reject("فشل محرك الصوت في بدء النطق");
                }
            } catch (Exception e) {
                pending.remove(id); call.reject("Native speech failed: " + e.getMessage());
            }
        });
    }

    @PluginMethod public void getVoices(PluginCall call) {
        if (!ready || tts == null) { call.reject("قائمة الأصوات لا تزال قيد التحميل"); return; }
        JSArray arr = new JSArray();
        try {
            Set<Voice> voices = tts.getVoices();
            if (voices != null) for (Voice v : voices) {
                if (!"en".equalsIgnoreCase(v.getLocale().getLanguage())) continue;
                JSObject item = new JSObject();
                item.put("name", v.getName());
                item.put("lang", v.getLocale().toLanguageTag());
                item.put("quality", v.getQuality());
                item.put("latency", v.getLatency());
                item.put("networkConnectionRequired", v.isNetworkConnectionRequired());
                arr.put(item);
            }
            JSObject result = new JSObject(); result.put("voices", arr); call.resolve(result);
        } catch (Exception e) { call.reject("تعذر تحميل قائمة الأصوات: " + e.getMessage()); }
    }

    @PluginMethod public void stop(PluginCall call) {
        try {
            if (tts != null) tts.stop();
            for (PluginCall c : pending.values()) c.resolve();
            pending.clear(); call.resolve();
        } catch (Exception e) { call.reject("تعذر إيقاف الصوت: " + e.getMessage()); }
    }

    private void finish(String id, String error) {
        PluginCall c = pending.remove(id);
        if (c == null) return;
        getActivity().runOnUiThread(() -> { if (error == null) c.resolve(); else c.reject(error); });
    }

    @Override protected void handleOnDestroy() {
        synchronized (waiting) {
            while (!waiting.isEmpty()) waiting.removeFirst().reject("تم إغلاق التطبيق");
        }
        if (tts != null) { tts.stop(); tts.shutdown(); tts = null; }
        ready = false;
        super.handleOnDestroy();
    }
}