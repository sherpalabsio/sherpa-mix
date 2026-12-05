"""Background downloader. One video at a time, so other apps on the box stay fast."""
import json
import logging
import subprocess
import threading
from pathlib import Path

import yt_dlp

from . import db

log = logging.getLogger(__name__)
_wake = threading.Event()
# Percent done of the item downloading right now, keyed by item id. In memory only.
progress: dict[int, int] = {}


def wake() -> None:
    _wake.set()


def fetch(url: str, youtube_id: str, out_dir: Path, on_progress=lambda pct: None) -> dict:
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
    raised_from = raise_quiet(Path(info["requested_downloads"][0]["filepath"]))
    upload_date = info.get("upload_date")  # "YYYYMMDD"
    return {
        "title": info.get("title"),
        "channel": info.get("channel") or info.get("uploader"),
        "published_on": f"{upload_date[:4]}-{upload_date[4:6]}-{upload_date[6:]}"
        if upload_date
        else None,
        "duration_seconds": info.get("duration"),
        "file_name": Path(info["requested_downloads"][0]["filepath"]).name,
        "raised_from_lufs": raised_from,
    }


# Normal YouTube videos sit around -14 LUFS (loudness); much quieter ones get raised to this.
TARGET = -16
QUIET = -20


def loudness(path: Path, extra: str = "") -> dict:
    """ffmpeg's loudness measurement of the file, as its JSON report."""
    out = subprocess.run(
        ["ffmpeg", "-hide_banner", "-nostats", "-i", str(path),
         "-af", f"loudnorm=I={TARGET}:TP=-1.5:LRA=11{extra}:print_format=json", "-f", "null", "-"],
        capture_output=True, text=True, check=True,
    ).stderr
    return json.loads(out[out.rindex("{"):out.rindex("}") + 1])


def raise_quiet(path: Path) -> float | None:
    """Make a very quiet file as loud as normal videos. Returns how loud it was, or None if left alone."""
    m = loudness(path)
    if float(m["input_i"]) >= QUIET:
        return None
    measured = (f":measured_I={m['input_i']}:measured_TP={m['input_tp']}:measured_LRA={m['input_lra']}"
                f":measured_thresh={m['input_thresh']}:offset={m['target_offset']}")
    tmp = path.with_suffix(".loud" + path.suffix)
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-i", str(path), "-vn",
         "-af", f"loudnorm=I={TARGET}:TP=-1.5:LRA=11{measured}", "-ar", "44100",
         "-c:a", "aac", "-b:a", "160k", str(tmp)],
        check=True,
    )
    tmp.replace(path)
    log.info("raised quiet audio %s from %s LUFS", path.name, m["input_i"])
    return float(m["input_i"])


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
