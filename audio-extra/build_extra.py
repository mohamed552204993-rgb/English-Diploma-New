#!/usr/bin/env python3
"""Build the rolling section update packs from clips generated after the
base packs (2026.12.30.1) were cut.

The tts Edge Function records every English clip it stores for the
first time in public.ed_audio_new; ed_audio_new_list() returns that
queue (text, voice key as the app requests it, slow flag, storage key).
This script downloads those stored clips from the public tts-audio
bucket, classifies every clip by the app section it belongs to and
packs each section in the same edpack1 layout the app unpacks
([text, voice_index, size] for normal clips, [text, voice_index,
size, 1] for slow clips).

Sections (one small update pack per section that has new clips):
  A1..C2     the six CEFR levels
  general    العام / الأساسيات
  placement  اختبار تحديد المستوى
  exam       الاختبارات العالمية (التخصص)
  other      أخرى (no clear section)

Classification order for a clip:
  1. the base classification (audio-packs/classification.compact.*)
     knows the same (text, voice), or the same text with another voice;
  2. the text appears verbatim in the app content (docs/app/index.html:
     CEFR lessons, extended passages, exam data/prep, foundation);
  3. the clip is a fragment of a content text, or shares nearly all of
     its words with one content text (sentence split / light rewrite);
  4. clips recorded in the same session as an already-classified clip
     (within 15 minutes and sharing content words) inherit its section;
  5. otherwise "other".

The script writes audio-packs/extra-summary.json with one entry per
section pack and audio-extra/extra-state.txt for the workflow.

If the queue is empty nothing is built and the workflow stops.
"""
import base64
import collections
import concurrent.futures
import gzip
import hashlib
import json
import os
import re
import struct
import time
import urllib.request
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))  # repo/audio-extra
REPO = os.path.dirname(HERE)
OUT = os.path.join(HERE, "dist-extra")
APP_HTML = os.path.join(REPO, "docs", "app", "index.html")
BASE_CLASSIFICATION = os.path.join(REPO, "audio-packs",
                                   "classification.compact.json.gz.b64")
BASE = "https://seerwlfzfbiunhghynch.supabase.co/storage/v1/object/public/tts-audio/"
RPC = "https://seerwlfzfbiunhghynch.supabase.co/rest/v1/rpc/ed_audio_new_list"
ANON = "sb_publishable_5rLCTydWUpI7uNQo5nRQbA_4k90yixl"
RELEASE_TAG = "audio-extra"
RELEASE_BASE = ("https://github.com/mohamed552204993-rgb/English-Diploma-New/"
                "releases/download/" + RELEASE_TAG + "/")
SUMMARY_URL = ("https://raw.githubusercontent.com/mohamed552204993-rgb/"
               "English-Diploma-New/audio-extra/audio-packs/extra-summary.json")

LEVELS = ["A1", "A2", "B1", "B2", "C1", "C2"]
# most specific section first: used to break ties
PRIORITY = ["exam", "placement"] + LEVELS + ["general"]
PRIORITY_IDX = {p: i for i, p in enumerate(PRIORITY)}
TITLES = {
    "A1": "تحديث المستوى A1", "A2": "تحديث المستوى A2",
    "B1": "تحديث المستوى B1", "B2": "تحديث المستوى B2",
    "C1": "تحديث المستوى C1", "C2": "تحديث المستوى C2",
    "general": "تحديث الأساسيات", "placement": "تحديث اختبار تحديد المستوى",
    "exam": "تحديث الاختبارات العالمية", "other": "أصوات أخرى",
}
# stop words are ignored by the session-neighbour similarity rule
STOP = set("""a an the and or but if then than so to of in on at for with from by as
is am are was were be been being do does did have has had i you he she it we they me
him her them his its our your their this that these those there here what which who
whom whose when where why how not no yes up down out over under again about into""".split())


# --------------------------------------------------------------------------
# text helpers
# --------------------------------------------------------------------------
def norm(text):
    t = str(text).lower().replace("\u2019", "'").replace("\u2018", "'")
    t = re.sub(r"[^a-z0-9' ]+", " ", t)
    return re.sub(r"\s+", " ", t).strip()


def content_tokens(n):
    return {w for w in n.split() if len(w) > 2 and w not in STOP}


def pick(counter):
    if not counter:
        return None
    return max(counter.items(), key=lambda kv: (kv[1], -PRIORITY_IDX.get(kv[0], 99)))[0]


# --------------------------------------------------------------------------
# app content index (sections come from the app itself)
# --------------------------------------------------------------------------
def script_block(S, name):
    i = S.index('id="%s"' % name)
    a = S.index(">", i) + 1
    b = S.index("</script>", a)
    return a, b, S[a:b]


def build_content_index(html_path):
    S = open(html_path, encoding="utf-8").read()
    idx = collections.defaultdict(collections.Counter)
    used = []

    def add(text, pack):
        n = norm(text)
        if len(n) >= 2:
            idx[n][pack] += 1

    def walk(o, pack):
        if isinstance(o, str):
            add(o, pack)
        elif isinstance(o, list):
            for x in o:
                walk(x, pack)
        elif isinstance(o, dict):
            for k, v in o.items():
                if isinstance(v, str) and k in ("id", "section", "level"):
                    continue
                walk(v, pack)

    # CEFR lessons (dictionary, listening, reading, speaking, writing, ...)
    a, b, txt = script_block(S, "ed-curr-data")
    used.append((a, b))
    for L in json.loads(txt):
        walk({k: v for k, v in L.items()
              if k not in ("id", "section", "level", "title", "explain")}, L["level"])
    # extended reading / listening passages and their questions
    a, b, txt = script_block(S, "ed-extended-data")
    used.append((a, b))
    for L in json.loads(txt):
        walk({k: v for k, v in L.items()
              if k not in ("id", "kind", "level", "titleAr", "slot")}, L["level"])
    # dictionaries / core vocabulary belong to the general (foundation) section
    for nm in ("ed-extra-dict-data", "ed-core-vocab-data"):
        try:
            a, b, txt = script_block(S, nm)
        except ValueError:
            continue
        used.append((a, b))
        walk(json.loads(txt), "general")
    # international exams data + prep section
    a, b, txt = script_block(S, "ed-exam-data")
    used.append((a, b))
    m = re.search(r"=\s*", txt)
    walk(json.loads(txt[m.end():].strip().rstrip(";")), "exam")
    try:
        a, b, txt = script_block(S, "ed-exam-prep")
    except ValueError:
        a = b = None
    if a is not None:
        used.append((a, b))
        for m in re.finditer(r'"((?:[^"\\]|\\.)*)"|\'((?:[^\'\\]|\\.)*)\'', txt):
            t = m.group(1) or m.group(2) or ""
            if 2 <= len(t) < 300 and re.search(r"[A-Za-z]{2}", t) \
                    and not re.search(r"[\u0600-\u06FF]", t):
                add(t, "exam")
    # main CEFR curriculum literal: const CURR=[ {level:'A1', ...} ... ] ... const LESSONS=[]
    i0 = S.index("const CURR=[")
    i1 = S.index("const LESSONS=[]", i0)
    parts = re.split(r"\{level:'(A1|A2|B1|B2|C1|C2)'", S[i0:i1])
    for k in range(1, len(parts), 2):
        lv = parts[k]
        for m in re.finditer(r"'((?:[^'\\]|\\.)*)'", parts[k + 1]):
            t = m.group(1)
            if re.search(r"[A-Za-z]{2}", t) and not re.search(r"[\u0600-\u06FF]", t):
                add(t, lv)
    used.append((i0, i1))
    # everything else in the page = general (foundation, grammar, games, phrases)
    masked = list(S)
    for a, b in used:
        for i in range(a, b):
            masked[i] = " "
    gen = "".join(masked)
    for m in re.finditer(r'"((?:[^"\\]|\\.)*)"|\'((?:[^\'\\]|\\.)*)\'', gen):
        t = m.group(1) or m.group(2) or ""
        if 2 <= len(t) < 300 and re.search(r"[A-Za-z]{2}", t) \
                and not re.search(r"[\u0600-\u06FF]", t):
            add(t, "general")
    inv = collections.defaultdict(list)
    texts = list(idx)
    for i, n in enumerate(texts):
        for t in set(n.split()):
            inv[t].append(i)
    return idx, texts, inv


def load_base_classification(path):
    """(text, voice) -> pack and text -> Counter(pack) from the base packs."""
    c = json.loads(gzip.decompress(base64.b64decode(open(path, "rb").read())))
    packs = c["packs"]
    by_voice, by_text = {}, collections.defaultdict(collections.Counter)
    for t, v, p in c["rows"]:
        by_voice[(t, c["voices"][v])] = packs[p]
        by_text[t][packs[p]] += 1
    for i in c["placement"]:
        t, v, p = c["rows"][i]
        by_voice[(t, c["voices"][v])] = "placement"
    return by_voice, by_text


class Classifier:
    def __init__(self):
        self.idx, self.texts, self.inv = build_content_index(APP_HTML)
        self.by_voice, self.by_text = load_base_classification(BASE_CLASSIFICATION)

    def _content_votes(self, n):
        """vote packs for a clip text using exact / fragment / word matching."""
        if len(n) < 2:
            return None, "empty"
        if n in self.idx:
            return self.idx[n], "exact"
        toks = set(n.split())
        cand = collections.Counter()
        for t in toks:
            for i in self.inv.get(t, ()):
                cand[i] += 1
        # 1) the clip is a fragment of a longer content text
        votes = collections.Counter()
        pad = " " + n + " "
        for i, shared in cand.items():
            if shared < max(2, len(toks) * 0.6):
                continue
            c = self.texts[i]
            if (" " + c + " ").find(pad) >= 0:
                for p, k in self.idx[c].items():
                    votes[p] += float(k)
        if votes:
            return votes, "fragment"
        # 2) most of the clip's words occur in one content text (rewrite)
        need = max(3, int(0.8 * len(toks) + 0.999))
        for i, shared in cand.items():
            if shared < need:
                continue
            sc = shared / float(len(toks))
            for p, k in self.idx[self.texts[i]].items():
                votes[p] += sc * k
        if votes:
            return votes, "words"
        return None, "none"

    def classify(self, text, voice, slow=False):
        raw = text
        if slow and text.lower().endswith(" slow"):
            text = text[:-5]
        if (text, voice) in self.by_voice:
            return self.by_voice[(text, voice)], "base"
        if text in self.by_text:
            return pick(self.by_text[text]), "base-text"
        votes, how = self._content_votes(norm(text))
        if votes:
            return pick(votes), how
        return "other", "none"


def parse_ts(s):
    try:
        return datetime.fromisoformat(str(s).replace("Z", "+00:00")).timestamp()
    except Exception:  # noqa: BLE001
        return None


def classify_rows(cl, rows):
    """classify every queue row; returns {key: section}"""
    out, info = {}, {}
    for r in rows:
        sec, how = cl.classify(r["text"], r["voice"], bool(r.get("slow")))
        out[r["key"]] = sec
        info[r["key"]] = how
    # session rule: a clip recorded next to an already-classified clip in the
    # same session (15 min) that shares content words inherits that section.
    stamp = []
    for r in rows:
        ts = parse_ts(r.get("created_at"))
        stamp.append((r, ts, content_tokens(norm(r["text"]))))
    for r, ts, toks in stamp:
        if out[r["key"]] != "other" or ts is None or len(toks) < 2:
            continue
        best = None
        for r2, ts2, toks2 in stamp:
            if r2["key"] == r["key"] or ts2 is None:
                continue
            sec2 = out[r2["key"]]
            if sec2 == "other" or abs(ts - ts2) > 900:
                continue
            shared = len(toks & toks2)
            if shared >= 2 and (best is None or shared > best[0]):
                best = (shared, sec2, r2["key"])
        if best:
            out[r["key"]] = best[1]
            info[r["key"]] = "session:" + best[2][-12:]
    return out, info


# --------------------------------------------------------------------------
# Supabase queue + storage
# --------------------------------------------------------------------------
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


def is_section_summary(d):
    """new format: every pack is a per-section update pack (has a base)."""
    packs = (d or {}).get("packs") or []
    return bool(packs) and all(p.get("base") for p in packs)


def build_pack(section, files, clips, version):
    """write one edpack1 file and return its summary entry"""
    fp_src = "\n".join(f"{f['key']} {f['size']} {f['sha256']}" for f in files)
    fingerprint = hashlib.sha256(fp_src.encode()).hexdigest()
    pid = "extra-" + section
    fname = f"audio-extra-{section.lower()}-{fingerprint[:8]}.edpack"
    voices = sorted({f["voice"] for f in files})
    meta = {"pack": pid, "title_ar": TITLES[section], "version": version,
            "fingerprint": fingerprint, "file_count": len(files),
            "slow_count": sum(1 for f in files if f["slow"]),
            "normal_count": sum(1 for f in files if not f["slow"]),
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
    return {"pack": pid, "base": section, "title_ar": TITLES[section],
            "version": version, "fingerprint": fingerprint,
            "file_count": len(files), "clips_bytes": meta["clips_bytes"],
            "missing_count": 0, "file": fname, "pack_bytes": pack_bytes,
            "pack_sha256": pack_sha, "url": RELEASE_BASE + fname}


def main():
    rows = queue_rows()
    # keep queue order (oldest first)
    rows = [r for r in rows if r.get("key") and r.get("text") and r.get("voice")]
    if not rows:
        print("EXTRA_QUEUE_EMPTY", flush=True)
        with open(os.path.join(HERE, "extra-state.txt"), "w") as fh:
            fh.write("empty\n")
        return
    sig = queue_sig(rows)
    old_sig, old_summary = published_sig()
    if old_sig and old_sig == sig and is_section_summary(old_summary):
        print("EXTRA_UNCHANGED", len(rows), flush=True)
        with open(os.path.join(HERE, "extra-state.txt"), "w") as fh:
            fh.write("unchanged\n")
        return
    cl = Classifier()
    sections, info = classify_rows(cl, rows)
    counts = collections.Counter(sections.values())
    print("classification:", dict(counts), flush=True)
    keys = sorted({r["key"] for r in rows})
    print(f"extra queue: {len(rows)} entries, {len(keys)} clips", flush=True)
    clips = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=16) as pool:
        for key, data in pool.map(fetch, keys):
            if data is not None:
                clips[key] = data
    print(f"downloaded {len(clips)} clips, "
          f"{sum(len(v) for v in clips.values()) / 1048576:.1f} MiB", flush=True)
    by_section = collections.defaultdict(list)
    seen = set()
    for r in rows:
        key = r["key"]
        if key in seen or key not in clips:
            continue
        seen.add(key)
        data = clips[key]
        by_section[sections[key]].append({
            "key": key, "text": r["text"], "voice": r["voice"],
            "slow": bool(r.get("slow")), "size": len(data),
            "sha256": hashlib.sha256(data).hexdigest()})
    if not by_section:
        print("EXTRA_QUEUE_EMPTY (no stored clips)", flush=True)
        with open(os.path.join(HERE, "extra-state.txt"), "w") as fh:
            fh.write("empty\n")
        return
    version = time.strftime("%Y.%m.%d.%H%M", time.gmtime())
    order = PRIORITY + ["other"]
    packs = []
    # clean old build output so the Release only keeps current packs
    if os.path.isdir(OUT):
        for n in os.listdir(OUT):
            os.remove(os.path.join(OUT, n))
    for sec in order:
        files = by_section.get(sec)
        if not files:
            continue
        files.sort(key=lambda f: f["key"])
        entry = build_pack(sec, files, clips, version)
        packs.append(entry)
        print("EXTRA_PACK", entry["pack"], entry["file"], entry["file_count"],
              "files", f"{entry['pack_bytes'] / 1048576:.2f} MiB",
              entry["fingerprint"][:8], flush=True)
        for f in files:
            print("  ", sec, "|", f["text"][:90], "|", info[f["key"]], flush=True)
    summary = {"format": "ed-audio-packs", "version": version, "queue_sig": sig,
               "sections": counts, "packs": packs}
    with open(os.path.join(OUT, "extra-summary.json"), "w", encoding="utf-8") as fh:
        json.dump(summary, fh, ensure_ascii=False, indent=1)
    with open(os.path.join(HERE, "extra-state.txt"), "w") as fh:
        fh.write("built " + str(len(packs)) + " packs\n")
    print("EXTRA_PACKS_TOTAL", len(packs), dict(counts), flush=True)


if __name__ == "__main__":
    main()
