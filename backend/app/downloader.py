"""Background downloader. One video at a time, so other apps on the box stay fast."""
import json
import logging
import re
import subprocess
import threading
import time
from pathlib import Path

import yt_dlp
from yt_dlp.postprocessor.sponsorblock import SponsorBlockPP

from . import db

log = logging.getLogger(__name__)
_wake = threading.Event()
# Percent done of the item downloading right now, keyed by item id. In memory only.
progress: dict[int, int] = {}
# Ids of items being made louder right now. In memory only.
raising: set[int] = set()
# Ids of items downloaded and being worked on (silence cut, loudness check). In memory only.
processing: set[int] = set()


def wake() -> None:
    _wake.set()


def fetch(url: str, youtube_id: str, out_dir: Path, on_progress=lambda pct: None, on_raise=lambda: None,
          on_done=lambda: None) -> dict:
    """Download the audio as m4a (plays natively on iPhone). Returns the video's details."""
    opts = {
        "format": "bestaudio[ext=m4a]/bestaudio",
        "outtmpl": str(out_dir / f"{youtube_id}.%(ext)s"),
        "noplaylist": True,
        "quiet": True,
        "no_warnings": True,
        # YouTube hides some audio behind a puzzle; this lets yt-dlp fetch the solver (runs on deno).
        "remote_components": ["ejs:github"],
        "postprocessors": [{"key": "FFmpegExtractAudio", "preferredcodec": "m4a"}],
        "progress_hooks": [lambda d: _report(d, on_progress, on_done)],
    }
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(url, download=True)
        lines, why = fetch_captions(ydl, info)
        parts, sponsor_note = sponsor_parts(ydl, info)
    path = Path(info["requested_downloads"][0]["filepath"])
    notes = [sponsor_note]
    if parts:
        cut_parts(path, parts)
        lines = lines and shift_captions(lines, parts)
    if parts and parts[0][0] == 0:
        notes.append("start cut by SponsorBlock")
    else:  # our own guess at a hook, from the captions
        cut = cut_hook(path, lines)
        notes.append(f"cut {cut:.1f}s hook" if cut else why or "no hook found")
        lines = lines and shift_captions(lines, [(0, cut)])
    intro = cut_wordless_start(path, lines)
    if intro:
        notes.append(f"cut {intro:.1f}s before the first words")
        lines = shift_captions(lines, [(0, intro)])
    silence = trim_silent_start(path)
    if lines is not None:
        save_captions(path, shift_captions(lines, [(0, silence)]))
    hook_note = "; ".join(notes)
    log.info("cuts for %s: %s", youtube_id, hook_note)
    raised_from = raise_quiet(path, on_raise)
    upload_date = info.get("upload_date")  # "YYYYMMDD"
    return {
        "title": info.get("title"),
        "channel": info.get("channel") or info.get("uploader"),
        "published_on": f"{upload_date[:4]}-{upload_date[4:6]}-{upload_date[6:]}"
        if upload_date
        else None,
        "duration_seconds": round(duration(path)),
        "file_name": Path(info["requested_downloads"][0]["filepath"]).name,
        "raised_from_lufs": raised_from,
        "hook_note": hook_note,
    }


# Normal YouTube videos sit around -14 LUFS (loudness); much quieter ones get raised to this.
TARGET = -16
QUIET = -20


# Long files are measured on short slices spread over the whole file, not listened to in full.
SLICES = 10
SLICE = 15


def duration(path: Path) -> float:
    return float(subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
        capture_output=True, text=True, check=True,
    ).stdout)


def loudness(path: Path) -> float:
    """How loud the file is overall, in LUFS."""
    length = duration(path)
    if length <= SLICES * SLICE * 2:
        inputs, af = ["-i", str(path)], ["-af", "ebur128=framelog=quiet"]
    else:
        inputs = []
        for i in range(SLICES):
            inputs += ["-ss", f"{length * (i + 0.5) / SLICES - SLICE / 2:.1f}", "-t", str(SLICE), "-i", str(path)]
        af = ["-filter_complex", f"concat=n={SLICES}:v=0:a=1,ebur128=framelog=quiet"]
    out = subprocess.run(
        ["ffmpeg", "-hide_banner", "-nostats", *inputs, *af, "-f", "null", "-"],
        capture_output=True, text=True, check=True,
    ).stderr
    return float(re.findall(r"I:\s+(-?[\d.]+) LUFS", out)[-1])


def raise_quiet(path: Path, on_raise=lambda: None) -> float | None:
    """Make a very quiet file as loud as normal videos. Returns how loud it was, or None if left alone."""
    before = loudness(path)
    if before >= QUIET:
        return None
    on_raise()
    tmp = path.with_suffix(".loud" + path.suffix)
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-i", str(path), "-vn",
         "-af", f"volume={TARGET - before:.1f}dB,alimiter=limit=0.84:level=false",  # peaks kept under -1.5 dB
         "-c:a", "aac", "-b:a", "160k", str(tmp)],
        check=True,
    )
    tmp.replace(path)
    log.info("raised quiet audio %s from %s LUFS", path.name, before)
    return before


CAPTION_TRIES = 3


def save_captions(path: Path, lines: list[tuple[float, float, str]]) -> None:
    """Keep the captions next to the audio."""
    db.captions_path(path.name).write_text(json.dumps([list(line) for line in lines]))


def shift_captions(lines: list[tuple[float, float, str]], parts: list[tuple[float, float]]) -> list:
    """Caption times after these (start, end) parts were cut out. Lines said only in a cut part go."""
    def move(t: float) -> float:
        gone = 0
        for start, end in parts:
            if t >= end:
                gone += end - start
            elif t > start:
                return start - gone
        return t - gone

    moved = [(round(move(start), 2), round(move(end), 2), text) for start, end, text in lines]
    return [line for line in moved if line[1] - line[0] > 0.2]


# Everything people can mark on SponsorBlock as skippable.
SKIP = ["sponsor", "selfpromo", "interaction", "intro", "outro", "preview", "hook", "filler", "music_offtopic"]


def sponsor_parts(ydl, info: dict) -> tuple[list[tuple[float, float]], str]:
    """Parts people marked on SponsorBlock to skip, joined where they touch, in order; and a note."""
    try:
        _, info = SponsorBlockPP(ydl, SKIP).run(info)
    except Exception as e:
        return [], f"SponsorBlock failed: {str(e)[:200]}"
    marks = [c for c in info.get("sponsorblock_chapters") or [] if c.get("type") == "skip"]
    parts = []
    for start, end in sorted((c["start_time"], c["end_time"]) for c in marks):
        if parts and start <= parts[-1][1]:
            parts[-1] = (parts[-1][0], max(parts[-1][1], end))
        else:
            parts.append((start, end))
    if not parts:
        return [], "no SponsorBlock marks"
    total = sum(end - start for start, end in parts)
    # A bad mark could swallow the video; then trust none of them.
    if info.get("duration") and total > info["duration"] / 2:
        return [], f"SponsorBlock marks ignored, they cover {total:.0f}s"
    kinds = ", ".join(sorted({c["category"] for c in marks}))
    return parts, f"SponsorBlock cut {len(parts)} parts, {total:.0f}s ({kinds})"


def cut_parts(path: Path, parts: list[tuple[float, float]]) -> None:
    """Cut these (start, end) seconds out of the audio."""
    length = duration(path)
    keep, pos = [], 0.0
    for start, end in parts:
        if start > pos:
            keep.append((pos, start))
        pos = end
    if pos < length - 0.5:
        keep.append((pos, length))
    listing = path.with_suffix(".parts.txt")
    listing.write_text("".join(f"file '{path.name}'\ninpoint {a:.3f}\noutpoint {b:.3f}\n" for a, b in keep))
    tmp = path.with_suffix(".cut" + path.suffix)
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", str(listing), "-c", "copy", str(tmp)],
        check=True,
    )
    listing.unlink()
    tmp.replace(path)


def add_missing_captions() -> None:
    """Videos downloaded before captions were kept get them now. Whatever was cut from the start
    back then is the difference between the video's length on YouTube and the file's."""
    with db.session() as conn:
        rows = conn.execute(
            "select id, url, file_name from items where status = 'ready' and hook_note is null"
            " and file_name is not null"
        ).fetchall()
    for row in rows:
        path = db.audio_dir() / row["file_name"]
        if not path.exists():
            continue
        try:
            with yt_dlp.YoutubeDL({"quiet": True, "no_warnings": True, "skip_download": True,
                                   "remote_components": ["ejs:github"]}) as ydl:
                info = ydl.extract_info(row["url"], download=False)
                lines, why = fetch_captions(ydl, info)
        except Exception as e:
            lines, why = None, f"no details from YouTube: {str(e)[:200]}"
        if lines is not None:
            cut = (info.get("duration") or 0) - duration(path)
            save_captions(path, shift_captions(lines, [(0, cut if cut > 1 else 0)]))
        note = "older download, captions added later" if lines is not None else why
        if why and why.startswith(("captions failed", "no details")):
            log.info("captions for older item %s: %s; trying again next start", row["id"], why)
            time.sleep(30)
            continue
        with db.session() as conn:
            conn.execute("update items set hook_note = ? where id = ?", (note, row["id"]))
        log.info("captions for older item %s: %s", row["id"], note)
        time.sleep(5)  # gentle on YouTube


def fetch_captions(ydl, info: dict) -> tuple[list[tuple[float, float, str]] | None, str | None]:
    """The video's captions as (start second, end second, text) lines; uploaded ones first, then
    YouTube's automatic ones. Without captions: None and the reason."""
    lang = info.get("language") or "en"
    track = None
    for source in ("subtitles", "automatic_captions"):
        tracks = info.get(source) or {}
        found = tracks.get(lang) or tracks.get(f"{lang}-orig") or tracks.get("en")
        track = next((t for t in found or [] if t.get("ext") == "json3"), None)
        if track:
            break
    if not track:
        return None, f"no captions ({lang})"
    for attempt in range(CAPTION_TRIES):
        try:
            events = json.loads(ydl.urlopen(track["url"]).read())["events"]
            break
        except Exception as e:
            log.warning("captions for %s failed (try %d): %s", info.get("id"), attempt + 1, e)
            if attempt == CAPTION_TRIES - 1:
                return None, f"captions failed {CAPTION_TRIES} times: {str(e)[:200]}"
            time.sleep(2 ** (attempt + 1))
    lines = []
    for e in events:
        text = " ".join("".join(s.get("utf8", "") for s in e.get("segs") or []).split())
        if text:
            start = e["tStartMs"] / 1000
            lines.append((start, start + e.get("dDurationMs", 0) / 1000, text))
    return lines, None


# A hook is clips from later in the video played at the start. Opening lines that are said
# again later count as hook; the hook ends after HOOK_GAP seconds with no such line.
HOOK_SEARCH = 180
HOOK_GAP = 20
# Shorter "hooks" are usually the video's own opening lines, said again at the end.
HOOK_MIN = 20


def _words(text: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", text.lower())


def find_hook_end(lines: list[tuple[float, float, str]]) -> float:
    """Second where the real video starts after a hook, or 0 if there is no hook."""
    later = [w for t, _, text in lines if t > HOOK_SEARCH for w in _words(text)]
    seen = {tuple(later[i:i + 4]) for i in range(len(later) - 3)}
    repeats = 0
    last = None
    for i, (t, _, text) in enumerate(lines):
        if t > HOOK_SEARCH or (last is not None and t - lines[last][0] > HOOK_GAP) or (last is None and t > 10):
            break
        w = _words(text)
        grams = [tuple(w[j:j + 4]) for j in range(len(w) - 3)]
        if grams and sum(g in seen for g in grams) >= len(grams) / 2:
            repeats += 1
            last = i
    if repeats < 3 or last + 1 >= len(lines) or lines[last + 1][0] < HOOK_MIN:
        return 0
    return lines[last + 1][0]


def cut_hook(path: Path, lines: list[tuple[float, float, str]] | None) -> float:
    """Cut a hook at the start. Returns the seconds cut (0 if none)."""
    cut = find_hook_end(lines) if lines else 0
    if not cut:
        return 0
    cut_start(path, cut)
    log.info("cut a %.1fs hook from the start of %s", cut, path.name)
    return cut


def cut_start(path: Path, seconds: float) -> None:
    """Cut this many seconds off the start of the audio."""
    tmp = path.with_suffix(".start" + path.suffix)
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-ss", f"{seconds:.2f}", "-i", str(path), "-vn", "-c", "copy", str(tmp)],
        check=True,
    )
    tmp.replace(path)


# Intro music, applause: when the first words come this late or later, the audio starts just before them.
WORDLESS_START = 3
WORDS_LEAD_IN = 1
# First words later than this: more likely captions with a hole than an intro, so nothing is cut.
# Seen for real: fn2wEFmxPjc talks from the start, its captions begin at 58s. Real intros were under 15s.
WORDLESS_MAX = 30


def first_words(lines: list[tuple[float, float, str]]) -> float:
    """Second where talking starts. Sounds like [Music], (applause) and song lines are not talking."""
    for start, _, text in lines:
        if re.search(r"\w", re.sub(r"\[.*?\]|\(.*?\)|♪.*?(♪|$)", "", text)):
            return start
    return 0


def cut_wordless_start(path: Path, lines: list[tuple[float, float, str]] | None) -> float:
    """Cut everything before the first words. Returns the seconds cut (0 if none)."""
    start = first_words(lines) if lines else 0
    if not WORDLESS_START <= start <= WORDLESS_MAX:
        return 0
    cut = start - WORDS_LEAD_IN
    cut_start(path, cut)
    log.info("cut %.1fs before the first words of %s", cut, path.name)
    return cut


# A silent start this long or longer gets cut, keeping a short lead-in before the sound.
SILENT_START = 3
LEAD_IN = 0.5


def trim_silent_start(path: Path) -> float:
    """Cut a long silent stretch at the start. Returns the seconds cut (0 if none)."""
    out = subprocess.run(
        ["ffmpeg", "-hide_banner", "-nostats", "-i", str(path), "-t", "600",
         "-af", "silencedetect=noise=-60dB:d=1", "-f", "null", "-"],
        capture_output=True, text=True, check=True,
    ).stderr
    m = re.search(r"silence_start: (-?[\d.]+)\s.*?silence_end: ([\d.]+)", out, re.S)
    if not m or float(m[1]) > 0.1 or float(m[2]) < SILENT_START:
        return 0
    cut = float(m[2]) - LEAD_IN
    cut_start(path, cut)
    log.info("cut %.1fs of silence from the start of %s", cut, path.name)
    return cut


def _report(d: dict, on_progress, on_done) -> None:
    if d.get("status") == "finished":
        on_done()
    total = d.get("total_bytes") or d.get("total_bytes_estimate")
    if d.get("status") == "downloading" and total:
        on_progress(int(d.get("downloaded_bytes", 0) * 100 / total))


def process_one(fetch=fetch) -> bool:
    """Download the oldest queued item. Returns False when nothing is queued."""
    with db.session() as conn:
        item = conn.execute(
            "select id, url, youtube_id from items where status = 'queued' order by id limit 1"
        ).fetchone()
        if not item:
            return False
        conn.execute("update items set status = 'downloading', error = null where id = ?", (item["id"],))

    try:
        meta = fetch(
            item["url"], item["youtube_id"], db.audio_dir(),
            on_progress=lambda pct: progress.__setitem__(item["id"], pct),
            on_raise=lambda: raising.add(item["id"]),
            on_done=lambda: processing.add(item["id"]),
        )
    except Exception as e:
        log.exception("download failed for item %s", item["id"])
        with db.session() as conn:
            conn.execute(
                "update items set status = 'failed', error = ? where id = ?", (str(e)[:500], item["id"])
            )
        return True
    finally:
        progress.pop(item["id"], None)
        raising.discard(item["id"])
        processing.discard(item["id"])

    with db.session() as conn:
        updated = conn.execute(
            """update items set status = 'ready', title = :title, channel = :channel,
               published_on = :published_on, duration_seconds = :duration_seconds,
               file_name = :file_name, raised_from_lufs = :raised_from_lufs,
               hook_note = :hook_note where id = :id""",
            {"raised_from_lufs": None, "hook_note": None, **meta, "id": item["id"]},
        ).rowcount
    if not updated:  # deleted (with its folder) while downloading: drop the file too
        db.remove_audio(meta["file_name"])
    return True


def _run_forever() -> None:
    while True:
        if not process_one():
            _wake.wait(timeout=60)
            _wake.clear()


def start() -> None:
    # A download cut off by a restart starts over.
    with db.session() as conn:
        conn.execute("update items set status = 'queued' where status = 'downloading'")
    threading.Thread(target=_run_forever, name="downloader", daemon=True).start()
    threading.Thread(target=add_missing_captions, name="old-captions", daemon=True).start()
