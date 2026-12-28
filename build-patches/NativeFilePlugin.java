package com.englishdiploma.standalone;

import android.content.ContentValues;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.provider.MediaStore;
import android.util.Base64;
import androidx.core.content.FileProvider;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicBoolean;

@CapacitorPlugin(name = "NativeFile")
public class NativeFilePlugin extends Plugin {

    private byte[] decode(PluginCall call) {
        String data = call.getString("data", "");
        int comma = data.indexOf(',');
        if (data.startsWith("data:") && comma >= 0) data = data.substring(comma + 1);
        return Base64.decode(data, Base64.DEFAULT);
    }

    private String safeName(PluginCall call) {
        String name = call.getString("filename", "English-Diploma-certificate.pdf");
        name = name.replaceAll("[\\\\/:*?\"<>|]", "-");
        return name.isEmpty() ? "English-Diploma-certificate.pdf" : name;
    }

    @PluginMethod
    public void save(PluginCall call) {
        try {
            byte[] bytes = decode(call);
            String filename = safeName(call);
            String mime = call.getString("mime", "application/pdf");
            String savedTo;
            if (Build.VERSION.SDK_INT >= 29) {
                ContentValues values = new ContentValues();
                values.put(MediaStore.Downloads.DISPLAY_NAME, filename);
                values.put(MediaStore.Downloads.MIME_TYPE, mime);
                values.put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS);
                values.put(MediaStore.Downloads.IS_PENDING, 1);
                Uri uri = getContext().getContentResolver()
                        .insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values);
                if (uri == null) { call.reject("Could not create file in Downloads"); return; }
                try (OutputStream out = getContext().getContentResolver().openOutputStream(uri)) {
                    if (out == null) { call.reject("Could not open Downloads file"); return; }
                    out.write(bytes);
                }
                values.clear();
                values.put(MediaStore.Downloads.IS_PENDING, 0);
                getContext().getContentResolver().update(uri, values, null, null);
                savedTo = "Downloads/" + filename;
            } else {
                File dir = getContext().getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS);
                if (dir == null) dir = getContext().getFilesDir();
                if (!dir.exists()) dir.mkdirs();
                File file = new File(dir, filename);
                try (FileOutputStream out = new FileOutputStream(file)) { out.write(bytes); }
                savedTo = file.getAbsolutePath();
            }
            JSObject result = new JSObject();
            result.put("path", savedTo);
            result.put("filename", filename);
            call.resolve(result);
        } catch (Exception e) {
            call.reject("Save failed: " + e.getMessage());
        }
    }

    @PluginMethod
    public void share(PluginCall call) {
        try {
            byte[] bytes = decode(call);
            String filename = safeName(call);
            String mime = call.getString("mime", "application/pdf");
            File dir = new File(getContext().getCacheDir(), "shared");
            if (!dir.exists()) dir.mkdirs();
            File file = new File(dir, filename);
            try (FileOutputStream out = new FileOutputStream(file)) { out.write(bytes); }
            Uri uri = FileProvider.getUriForFile(
                    getContext(), getContext().getPackageName() + ".fileprovider", file);
            Intent intent = new Intent(Intent.ACTION_SEND);
            intent.setType(mime);
            intent.putExtra(Intent.EXTRA_STREAM, uri);
            intent.putExtra(Intent.EXTRA_TITLE, filename);
            String text = call.getString("text", "");
            if (!text.isEmpty()) intent.putExtra(Intent.EXTRA_TEXT, text);
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            Intent chooser = Intent.createChooser(intent, filename);
            chooser.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            getActivity().startActivity(chooser);
            JSObject result = new JSObject();
            result.put("shared", true);
            call.resolve(result);
        } catch (Exception e) {
            call.reject("Share failed: " + e.getMessage());
        }
    }

    /* ===== Audio packs (2026-12-28): native pack download =====
       GitHub Release assets send no CORS headers, so an in-page fetch
       is blocked inside the app. This downloads natively instead:
       Range-resumable (the partial file stays in cacheDir/audio-packs
       across pause/failure/app restart), real cancel (disconnect),
       progress events "audioPackProgress" {filename, bytes, total}.
       The finished file is read back by JS via convertFileSrc, with
       readPackChunk (base64) as a fallback. No secrets involved. */
    private final ConcurrentHashMap<String, AtomicBoolean> packCancel =
            new ConcurrentHashMap<>();
    private final ConcurrentHashMap<String, HttpURLConnection> packConn =
            new ConcurrentHashMap<>();

    private File packFile(String filename) {
        String name = filename.replaceAll("[\\\\/:*?\"<>|]", "-");
        File dir = new File(getContext().getCacheDir(), "audio-packs");
        if (!dir.exists()) dir.mkdirs();
        return new File(dir, name);
    }

    private void packProgress(String filename, long bytes, long total) {
        JSObject ev = new JSObject();
        ev.put("filename", filename);
        ev.put("bytes", bytes);
        ev.put("total", total);
        notifyListeners("audioPackProgress", ev);
    }

    @PluginMethod
    public void packStatus(PluginCall call) {
        String filename = call.getString("filename", "");
        File f = packFile(filename);
        JSObject r = new JSObject();
        r.put("filename", filename);
        r.put("bytes", f.exists() ? f.length() : 0);
        r.put("uri", Uri.fromFile(f).toString());
        call.resolve(r);
    }

    @PluginMethod
    public void cancelPackDownload(PluginCall call) {
        String filename = call.getString("filename", "");
        AtomicBoolean flag = packCancel.get(filename);
        if (flag != null) flag.set(true);
        HttpURLConnection conn = packConn.get(filename);
        if (conn != null) conn.disconnect();
        call.resolve();
    }

    @PluginMethod
    public void deletePackFile(PluginCall call) {
        String filename = call.getString("filename", "");
        File f = packFile(filename);
        if (f.exists()) f.delete();
        call.resolve();
    }

    @PluginMethod
    public void readPackChunk(PluginCall call) {
        try {
            String filename = call.getString("filename", "");
            long offset = call.getData().optLong("offset", 0L);
            int length = call.getData().optInt("length", 4194304);
            if (length <= 0 || length > 8388608) length = 4194304;
            File f = packFile(filename);
            byte[] buf = new byte[length];
            int read = 0;
            try (RandomAccessFile raf = new RandomAccessFile(f, "r")) {
                raf.seek(offset);
                while (read < length) {
                    int n = raf.read(buf, read, length - read);
                    if (n < 0) break;
                    read += n;
                }
            }
            byte[] exact = new byte[read];
            System.arraycopy(buf, 0, exact, 0, read);
            JSObject r = new JSObject();
            r.put("data", Base64.encodeToString(exact, Base64.NO_WRAP));
            r.put("bytes", read);
            r.put("total", f.length());
            call.resolve(r);
        } catch (Exception e) {
            call.reject("readPackChunk failed: " + e.getMessage());
        }
    }

    @PluginMethod
    public void downloadPack(PluginCall call) {
        final String url = call.getString("url", "");
        final String filename = call.getString("filename", "");
        final long expected = call.getData().optLong("expectedBytes", 0L);
        if (!url.startsWith("https://") || filename.isEmpty()) {
            call.reject("downloadPack: bad url/filename");
            return;
        }
        if (packCancel.containsKey(filename)) {
            call.reject("downloadPack: already running");
            return;
        }
        final AtomicBoolean cancelled = new AtomicBoolean(false);
        packCancel.put(filename, cancelled);
        new Thread(() -> {
            File file = packFile(filename);
            try {
                long have = file.exists() ? file.length() : 0;
                if (expected > 0 && have > expected) { file.delete(); have = 0; }
                if (expected > 0 && have == expected) {
                    packProgress(filename, have, expected);
                    JSObject done = new JSObject();
                    done.put("filename", filename);
                    done.put("bytes", have);
                    done.put("uri", Uri.fromFile(file).toString());
                    call.resolve(done);
                    return;
                }
                boolean retriedClean = false;
                while (true) {
                    HttpURLConnection conn =
                            (HttpURLConnection) new URL(url).openConnection();
                    packConn.put(filename, conn);
                    conn.setConnectTimeout(30000);
                    conn.setReadTimeout(60000);
                    conn.setRequestProperty("Accept-Encoding", "identity");
                    if (have > 0)
                        conn.setRequestProperty("Range", "bytes=" + have + "-");
                    int status = conn.getResponseCode();
                    if (cancelled.get()) {
                        conn.disconnect();
                        call.reject("CANCELLED");
                        return;
                    }
                    if (status == 416 && have > 0 && !retriedClean) {
                        conn.disconnect();
                        file.delete(); have = 0; retriedClean = true;
                        continue;
                    }
                    if (status != 200 && status != 206) {
                        conn.disconnect();
                        call.reject("downloadPack http " + status);
                        return;
                    }
                    boolean append = status == 206 && have > 0;
                    if (!append) have = 0;
                    long total = expected > 0 ? expected
                            : have + Math.max(0, conn.getContentLengthLong());
                    packProgress(filename, have, total);
                    long lastSent = 0;
                    try (InputStream in = conn.getInputStream();
                         FileOutputStream out =
                                 new FileOutputStream(file, append)) {
                        byte[] buf = new byte[65536];
                        int n;
                        while ((n = in.read(buf)) >= 0) {
                            if (cancelled.get()) break;
                            out.write(buf, 0, n);
                            have += n;
                            long now = System.currentTimeMillis();
                            if (now - lastSent >= 200) {
                                lastSent = now;
                                packProgress(filename, have, total);
                            }
                        }
                        out.flush();
                    } finally {
                        conn.disconnect();
                        packConn.remove(filename);
                    }
                    if (cancelled.get()) {
                        packProgress(filename, have, total);
                        call.reject("CANCELLED");
                        return;
                    }
                    if (expected > 0 && have != expected) {
                        call.reject("downloadPack size " + have + "/" + expected);
                        return;
                    }
                    packProgress(filename, have, total);
                    JSObject done = new JSObject();
                    done.put("filename", filename);
                    done.put("bytes", have);
                    done.put("uri", Uri.fromFile(file).toString());
                    call.resolve(done);
                    return;
                }
            } catch (Exception e) {
                if (cancelled.get()) call.reject("CANCELLED");
                else call.reject("downloadPack failed: " + e.getMessage());
            } finally {
                packCancel.remove(filename);
                packConn.remove(filename);
            }
        }, "ed-audio-pack-download").start();
    }
}
