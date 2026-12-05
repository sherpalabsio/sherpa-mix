"""Background downloader. One video at a time, so other apps on the box stay fast."""
import logging
import re
import subprocess
import threading
from pathlib import Path

import yt_dlp

from . import db

log = logging.getLogger(__name__)
_wake = threading.Event()
# Percent done of the item downloading right now, keyed by item id. In memory only.
progress: dict[int, int] = {}
# Ids of items being made louder right now. In memory only.
raising: set[int] = set()
# Ids of items getting a silent start cut right now. In memory only.
trimming: set[int] = set()


def wake() -> None:
    _wake.set()


def fetch(url: str, youtube_id: str, out_dir: Path, on_progress=lambda pct: None, on_raise=lambda: None,
          on_trim=lambda: None) -> dict:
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
        "progress_hooks": [lambda d: _report(d, on_progress)],
    }
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(url, download=True)
    path = Path(info["requested_downloads"][0]["filepath"])
    cut = trim_silent_start(path, on_trim)
    raised_from = raise_quiet(path, on_raise)
    upload_date = info.get("upload_date")  # "YYYYMMDD"
    return {
        "title": info.get("title"),
        "channel": info.get("channel") or info.get("uploader"),
        "published_on": f"{upload_date[:4]}-{upload_date[4:6]}-{upload_date[6:]}"
        if upload_date
        else None,
        "duration_seconds": info.get("duration") and round(info["duration"] - cut),
        "file_name": Path(info["requested_downloads"][0]["filepath"]).name,
        "raised_from_lufs": raised_from,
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


# A silent start this long or longer gets cut, keeping a short lead-in before the sound.
SILENT_START = 3
LEAD_IN = 0.5


def trim_silent_start(path: Path, on_trim=lambda: None) -> float:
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
    on_trim()
    tmp = path.with_suffix(".trim" + path.suffix)
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-ss", f"{cut:.2f}", "-i", str(path), "-vn", "-c", "copy", str(tmp)],
        check=True,
    )
    tmp.replace(path)
    log.info("cut %.1fs of silence from the start of %s", cut, path.name)
    return cut


def _report(d: dict, on_progress) -> None:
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

    progress[item["id"]] = 0
    try:
        meta = fetch(
            item["url"], item["youtube_id"], db.audio_dir(),
            on_progress=lambda pct: progress.__setitem__(item["id"], pct),
            on_raise=lambda: raising.add(item["id"]),
            on_trim=lambda: (raising.discard(item["id"]), trimming.add(item["id"])),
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
        trimming.discard(item["id"])

    with db.session() as conn:
        updated = conn.execute(
            """update items set status = 'ready', title = :title, channel = :channel,
               published_on = :published_on, duration_seconds = :duration_seconds,
               file_name = :file_name, raised_from_lufs = :raised_from_lufs where id = :id""",
            {"raised_from_lufs": None, **meta, "id": item["id"]},
        ).rowcount
    if not updated:  # deleted (with its folder) while downloading: drop the file too
        (db.audio_dir() / meta["file_name"]).unlink(missing_ok=True)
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
