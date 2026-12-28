#!/usr/bin/env python3
"""Rebuild the 8 Diploma English audio packs inside GitHub Actions.

Downloads every stored clip from the public Supabase Storage bucket
tts-audio (keys derived exactly as the app/TTS function derive them),
assembles .edpack files in the same edpack1 layout the app unpacks,
and verifies each pack's fingerprint and SHA-256 against
expected-summary.json. Any mismatch fails the job, so a Release is
only ever published with packs identical to the locally verified ones.
"""
import base64
import collections
import concurrent.futures
import gzip
import hashlib
import json
import os
import struct
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "dist")
BASE = "https://seerwlfzfbiunhghynch.supabase.co/storage/v1/object/public/tts-audio/"
VERSION = "2026.12.28.1"
VM = {"female": ("Ruth", "generative"), "male": ("Stephen", "generative"),
      "child-female": ("Ivy", "neural"), "child-male": ("Justin", "neural"),
      "youth-female": ("Kimberly", "neural"), "youth-male": ("Kevin", "neural"),
      "elder-female": ("Joanna", "neural"), "elder-male": ("Matthew", "neural")}
TITLES = {"A1": "المستوى A1", "A2": "المستوى A2", "B1": "المستوى B1",
          "B2": "المستوى B2", "C1": "المستوى C1", "C2": "المستوى C2",
          "general": "الصوتيات العامة", "placement": "صوتيات اختبار تحديد المستوى"}
ORDER = ["A1", "A2", "B1", "B2", "C1", "C2", "general", "placement"]


def storage_key(text, voice):
    name, eng = VM[voice]
    h = hashlib.sha256(f"en|{name}|{text}".encode()).hexdigest()
    return f"v1/{name}-{eng}/{h}.mp3"


def fetch(key):
    url = BASE + key
    last = None
    for attempt in range(5):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "ed-audio-packs-ci"})
            with urllib.request.urlopen(req, timeout=60) as r:
                data = r.read()
            if len(data) < 100:
                raise IOError(f"suspiciously small clip {key}: {len(data)}B")
            return key, data
        except Exception as e:  # noqa: BLE001 - retry any transient failure
            last = e
            time.sleep(2 * (attempt + 1))
    raise RuntimeError(f"failed to download {key}: {last}")


def main():
    compact = json.loads(gzip.decompress(base64.b64decode(
        open(os.path.join(HERE, "classification.compact.json.gz.b64"), "rb").read())))
    expected = json.load(open(os.path.join(HERE, "expected-summary.json"), encoding="utf-8"))
    exp = {p["pack"]: p for p in expected["packs"]}
    voices, pack_ids = compact["voices"], compact["packs"]
    rows = [{"text": t, "voice": voices[v], "pack": pack_ids[p]}
            for t, v, p in compact["rows"]]
    assert len(rows) == 40077, len(rows)

    pack_rows = collections.defaultdict(list)
    for r in rows:
        pack_rows[r["pack"]].append(r)
    for i in compact["placement"]:
        pack_rows["placement"].append(rows[i])

    keys = sorted({storage_key(r["text"], r["voice"]) for r in rows})
    print(f"downloading {len(keys)} unique clips from Supabase Storage", flush=True)
    clips = {}
    done = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=32) as pool:
        for key, data in pool.map(fetch, keys):
            clips[key] = data
            done += 1
            if done % 5000 == 0:
                print(f"  {done}/{len(keys)}", flush=True)
    print(f"downloaded {len(clips)} clips, "
          f"{sum(len(v) for v in clips.values()) / 1048576:.1f} MiB", flush=True)

    os.makedirs(OUT, exist_ok=True)
    for pid in ORDER:
        files = []
        seen = set()
        for r in pack_rows[pid]:
            k = storage_key(r["text"], r["voice"])
            if k in seen:
                continue
            seen.add(k)
            data = clips[k]
            files.append({"key": k, "text": r["text"], "voice": r["voice"],
                          "size": len(data),
                          "sha256": hashlib.sha256(data).hexdigest()})
        files.sort(key=lambda f: f["key"])
        fp_src = "\n".join(f"{f['key']} {f['size']} {f['sha256']}" for f in files)
        fingerprint = hashlib.sha256(fp_src.encode()).hexdigest()
        fname = f"audio-{pid.lower()}-{fingerprint[:8]}.edpack"
        pvoices = sorted({f["voice"] for f in files})
        meta = {"pack": pid, "title_ar": TITLES[pid], "version": VERSION,
                "fingerprint": fingerprint, "file_count": len(files),
                "clips_bytes": sum(f["size"] for f in files),
                "missing_count": 0, "voices": pvoices,
                "files": [[f["text"], pvoices.index(f["voice"]), f["size"]] for f in files],
                "missing_files": []}
        header = json.dumps(meta, ensure_ascii=False, separators=(",", ":")).encode()
        path = os.path.join(OUT, fname)
        with open(path, "wb") as out:
            out.write(b"EDPACK1\n")
            out.write(struct.pack("<I", len(header)))
            out.write(header)
            for f in files:
                out.write(clips[f["key"]])
        pack_bytes = os.path.getsize(path)
        pack_sha = hashlib.sha256(open(path, "rb").read()).hexdigest()
        e = exp[pid]
        ok = (fingerprint == e["fingerprint"] and fname == e["file"]
              and pack_bytes == e["pack_bytes"] and pack_sha == e["pack_sha256"]
              and len(files) == e["file_count"] and e["missing_count"] == 0)
        print(pid, len(files), f"{pack_bytes / 1048576:.2f} MiB", fname,
              "MATCH" if ok else "MISMATCH", flush=True)
        if not ok:
            print(f"expected {e}", file=sys.stderr)
            print(f"got fingerprint={fingerprint} bytes={pack_bytes} sha={pack_sha}",
                  file=sys.stderr)
            sys.exit(1)

    with open(os.path.join(OUT, "packs-manifest-summary.json"), "w", encoding="utf-8") as fh:
        json.dump(expected, fh, ensure_ascii=False, indent=1)
    print("ALL 8 PACKS VERIFIED AGAINST EXPECTED SUMMARY")


if __name__ == "__main__":
    main()
