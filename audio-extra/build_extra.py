#!/usr/bin/env python3
"""Build the rolling "extra" audio pack from clips generated after the
base packs (2026.12.30.1) were cut.

The tts Edge Function records every English clip it stores for the
first time in public.ed_audio_new; ed_audio_new_list() returns that
queue (text, voice key as the app requests it, slow flag, storage key).
This script downloads those stored clips from the public tts-audio
bucket, packs them in the same edpack1 layout the app unpacks
([text, voice_index, size] for normal clips, [text, voice_index,
size, 1] for slow clips) and writes audio-packs/extra-summary.json.

If the queue is empty nothing is built and the workflow stops.
"""
import concurrent.futures
import hashlib
import json
import os
import struct
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))  # repo/audio-extra
OUT = os.path.join(HERE, "dist-extra")
BASE = "https://seerwlfzfbiunhghynch.supabase.co/storage/v1/object/public/tts-audio/"
RPC = "https://seerwlfzfbiunhghynch.supabase.co/rest/v1/rpc/ed_audio_new_list"
ANON = "sb_publishable_5rLCTydWUpI7uNQo5nRQbA_4k90yixl"
RELEASE_TAG = "audio-extra"
RELEASE_BASE = ("https://github.com/mohamed552204993-rgb/English-Diploma-New/"
                "releases/download/" + RELEASE_TAG + "/")
SUMMARY_URL = ("https://raw.githubusercontent.com/mohamed552204993-rgb/"
               "English-Diploma-New/audio-extra/audio-packs/extra-summary.json")


def queue_rows():
    req = urllib.request.Request(
        RPC,
        data=b"{}",
        headers={"apikey": ANON, "Authorization": "Bearer " + ANON,
                 "Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)


def fetch(key):
    url = BASE + key
    last = None
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "ed-audio-extra-ci"})
            with urllib.request.urlopen(req, timeout=60) as r:
                data = r.read()
            if len(data) < 100:
                raise IOError(f"suspiciously small clip {key}: {len(data)}B")
            return key, data
        except Exception as e:  # noqa: BLE001
            last = e
            if getattr(e, "code", None) == 404:
                return key, None
            time.sleep(1.5 * (attempt + 1))
    raise RuntimeError(f"failed to download {key}: {last}")


def queue_sig(rows):
    src = "\n".join(sorted(str(r["key"]) + "|" + str(r.get("created_at", "")) for r in rows))
    return hashlib.sha256(src.encode()).hexdigest()


def published_sig():
    try:
        req = urllib.request.Request(SUMMARY_URL, headers={"User-Agent": "ed-audio-extra-ci"})
        with urllib.request.urlopen(req, timeout=30) as r:
            d = json.load(r)
        return (d.get("queue_sig") or ""), d
    except Exception:  # noqa: BLE001 - first run: nothing published yet
        return "", None


def main():
    rows = queue_rows()
    # newest first would flip pack order; keep queue order (oldest first)
    rows = [r for r in rows if r.get("key") and r.get("text") and r.get("voice")]
    if not rows:
        print("EXTRA_QUEUE_EMPTY", flush=True)
        with open(os.path.join(HERE, "extra-state.txt"), "w") as fh:
            fh.write("empty\n")
        return
    sig = queue_sig(rows)
    old_sig, old_summary = published_sig()
    if old_sig and old_sig == sig and old_summary and old_summary.get("packs"):
        print("EXTRA_UNCHANGED", len(rows), flush=True)
        with open(os.path.join(HERE, "extra-state.txt"), "w") as fh:
            fh.write("unchanged\n")
        return
    keys = sorted({r["key"] for r in rows})
    print(f"extra queue: {len(rows)} entries, {len(keys)} clips", flush=True)
    clips = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=16) as pool:
        for key, data in pool.map(fetch, keys):
            if data is not None:
                clips[key] = data
    print(f"downloaded {len(clips)} clips, "
          f"{sum(len(v) for v in clips.values()) / 1048576:.1f} MiB", flush=True)
    files = []
    seen = set()
    for r in rows:
        key = r["key"]
        if key in seen or key not in clips:
            continue
        seen.add(key)
        data = clips[key]
        files.append({"key": key, "text": r["text"], "voice": r["voice"],
                      "slow": bool(r.get("slow")), "size": len(data),
                      "sha256": hashlib.sha256(data).hexdigest()})
    if not files:
        print("EXTRA_QUEUE_EMPTY (no stored clips)", flush=True)
        with open(os.path.join(HERE, "extra-state.txt"), "w") as fh:
            fh.write("empty\n")
        return
    files.sort(key=lambda f: f["key"])
    fp_src = "\n".join(f"{f['key']} {f['size']} {f['sha256']}" for f in files)
    fingerprint = hashlib.sha256(fp_src.encode()).hexdigest()
    fname = f"audio-extra-{fingerprint[:8]}.edpack"
    voices = sorted({f["voice"] for f in files})
    version = time.strftime("%Y.%m.%d.%H%M", time.gmtime())
    meta = {"pack": "extra", "title_ar": "أصوات جديدة", "version": version,
            "fingerprint": fingerprint, "file_count": len(files),
            "clips_bytes": sum(f["size"] for f in files),
            "missing_count": 0, "voices": voices,
            "files": [[f["text"], voices.index(f["voice"]), f["size"]]
                      + ([1] if f["slow"] else []) for f in files],
            "missing_files": []}
    header = json.dumps(meta, ensure_ascii=False, separators=(",", ":")).encode()
    os.makedirs(OUT, exist_ok=True)
    path = os.path.join(OUT, fname)
    with open(path, "wb") as out:
        out.write(b"EDPACK1\n")
        out.write(struct.pack("<I", len(header)))
        out.write(header)
        for f in files:
            out.write(clips[f["key"]])
    pack_bytes = os.path.getsize(path)
    pack_sha = hashlib.sha256(open(path, "rb").read()).hexdigest()
    summary = {"format": "ed-audio-packs", "version": version, "queue_sig": sig, "packs": [{
        "pack": "extra", "title_ar": "أصوات جديدة", "version": version,
        "fingerprint": fingerprint, "file_count": len(files),
        "clips_bytes": meta["clips_bytes"], "missing_count": 0,
        "file": fname, "pack_bytes": pack_bytes, "pack_sha256": pack_sha,
        "url": RELEASE_BASE + fname,
    }]}
    with open(os.path.join(OUT, "extra-summary.json"), "w", encoding="utf-8") as fh:
        json.dump(summary, fh, ensure_ascii=False, indent=1)
    with open(os.path.join(HERE, "extra-state.txt"), "w") as fh:
        fh.write("built " + fname + "\n")
    print("EXTRA_PACK", fname, len(files), "files", f"{pack_bytes / 1048576:.2f} MiB",
          fingerprint[:8], flush=True)


if __name__ == "__main__":
    main()
