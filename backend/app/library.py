"""Music and audiobooks, uploaded from the web page. Each kind has folders; a folder holds audio files."""
import json
import re
import subprocess
import threading
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import FileResponse
from pydantic import BaseModel

from . import db

router = APIRouter(prefix="/library")

KINDS = ("music", "book")
# What the iPhone player can play.
AUDIO_TYPES = {
    ".mp3": "audio/mpeg",
    ".m4a": "audio/mp4",
    ".m4b": "audio/mp4",
    ".aac": "audio/aac",
    ".wav": "audio/wav",
    ".flac": "audio/flac",
    ".aif": "audio/aiff",
    ".aiff": "audio/aiff",
}


def natural_key(name: str) -> list:
    """"Part 2" before "Part 10"."""
    return [int(p) if p.isdigit() else p.lower() for p in re.split(r"(\d+)", name)]


def track_out(row) -> dict:
    return {
        "id": row["id"],
        "name": row["name"],
        "ext": Path(row["file_name"]).suffix,
        "size_bytes": row["size_bytes"],
        "duration_seconds": row["duration_seconds"],
    }


def cover_path(folder_id: int) -> Path:
    return db.library_dir() / f"cover-{folder_id}.jpg"


def _web_mark(folder_id: int) -> Path:
    """There when the book's title was already looked up online, so it's done only once."""
    return db.library_dir() / f"cover-{folder_id}.web"


def cover_version(folder_id: int) -> int | None:
    """Changes when the cover does, so the phone knows to fetch it again."""
    path = cover_path(folder_id)
    return int(path.stat().st_mtime) if path.exists() else None


def _embedded_cover(audio: Path, out: Path) -> bool:
    """The picture inside the audio file, if it has one."""
    temp = out.with_suffix(".tmp.jpg")
    try:
        subprocess.run(
            ["ffmpeg", "-v", "quiet", "-y", "-i", str(audio), "-an", "-frames:v", "1",
             "-vf", "scale=600:600:force_original_aspect_ratio=decrease", str(temp)],
            capture_output=True, timeout=60,
        )
        if temp.exists() and temp.stat().st_size > 0:
            temp.rename(out)
            return True
        return False
    except Exception:
        return False
    finally:
        temp.unlink(missing_ok=True)


def web_cover(title: str) -> bytes | None:
    """The cover of the first match for the title in Apple's audiobook store."""
    try:
        query = urllib.parse.urlencode({"term": title, "media": "audiobook", "limit": 1})
        with urllib.request.urlopen(f"https://itunes.apple.com/search?{query}", timeout=10) as res:
            results = json.load(res).get("results", [])
        if not results or not results[0].get("artworkUrl100"):
            return None
        url = results[0]["artworkUrl100"].replace("100x100bb", "600x600bb")
        with urllib.request.urlopen(url, timeout=20) as res:
            return res.read()
    except Exception:
        return None


def find_cover(folder_id: int) -> None:
    """For a book without a cover: the picture inside one of its files, or else one found by its title."""
    with db.session() as conn:
        folder = conn.execute("select * from lib_folders where id = ?", (folder_id,)).fetchone()
        files = [r["file_name"] for r in conn.execute(
            "select file_name from tracks where folder_id = ? and file_name is not null", (folder_id,))]
    if not folder or folder["kind"] != "book":
        return
    out = cover_path(folder_id)
    if out.exists() and not _web_mark(folder_id).exists():
        return
    for name in files:
        if _embedded_cover(db.library_dir() / name, out):
            _web_mark(folder_id).unlink(missing_ok=True)
            return
    if _web_mark(folder_id).exists():
        return
    _web_mark(folder_id).touch()
    data = web_cover(folder["name"])
    if data:
        out.write_bytes(data)


def in_background(fn, *args) -> None:
    threading.Thread(target=fn, args=args, daemon=True).start()


def _find_all_covers() -> None:
    with db.session() as conn:
        ids = [r["id"] for r in conn.execute("select id from lib_folders where kind = 'book'")]
    for folder_id in ids:
        find_cover(folder_id)


def find_all_covers() -> None:
    """Covers for books added before covers were a thing. Runs once at start, in the background."""
    in_background(_find_all_covers)


def _library(conn) -> list[dict]:
    folders = [dict(r) for r in conn.execute("select id, kind, name from lib_folders")]
    tracks = conn.execute("select * from tracks where file_name is not null").fetchall()
    for folder in folders:
        folder["cover"] = cover_version(folder["id"])
        rows = sorted((t for t in tracks if t["folder_id"] == folder["id"]), key=lambda t: natural_key(t["original_name"]))
        folder["tracks"] = [track_out(t) for t in rows]
    return sorted(folders, key=lambda f: (f["kind"], natural_key(f["name"])))


def _folder(conn, folder_id: int):
    row = conn.execute("select * from lib_folders where id = ?", (folder_id,)).fetchone()
    if not row:
        raise HTTPException(404, "no such folder")
    return row


@router.get("")
def library() -> list[dict]:
    """Every folder with its files in play order."""
    with db.session() as conn:
        return _library(conn)


class NewFolder(BaseModel):
    kind: str
    name: str


@router.post("/folders", status_code=201)
def create_folder(body: NewFolder) -> dict:
    """Makes the folder, or returns the one with that name already there."""
    name = body.name.strip()
    if body.kind not in KINDS:
        raise HTTPException(422, "kind must be music or book")
    if not name:
        raise HTTPException(422, "folder name is empty")
    with db.session() as conn:
        conn.execute("insert into lib_folders (kind, name) values (?, ?) on conflict do nothing", (body.kind, name))
        row = conn.execute("select id, kind, name from lib_folders where kind = ? and name = ?", (body.kind, name)).fetchone()
        return dict(row)


class FolderName(BaseModel):
    name: str


@router.post("/folders/{folder_id}/rename")
def rename_folder(folder_id: int, body: FolderName) -> list[dict]:
    name = body.name.strip()
    if not name:
        raise HTTPException(422, "folder name is empty")
    with db.session() as conn:
        folder = _folder(conn, folder_id)
        taken = conn.execute(
            "select 1 from lib_folders where kind = ? and name = ? and id != ?", (folder["kind"], name, folder_id)
        ).fetchone()
        if taken:
            raise HTTPException(409, f"there is already a folder called {name}")
        conn.execute("update lib_folders set name = ? where id = ?", (name, folder_id))
    # A cover found by the old title is looked up again by the new one.
    if _web_mark(folder_id).exists():
        _web_mark(folder_id).unlink()
        cover_path(folder_id).unlink(missing_ok=True)
        in_background(find_cover, folder_id)
    with db.session() as conn:
        return _library(conn)


@router.delete("/folders/{folder_id}")
def delete_folder(folder_id: int) -> list[dict]:
    """Deletes the folder and its files."""
    with db.session() as conn:
        _folder(conn, folder_id)
        files = [r["file_name"] for r in conn.execute("select file_name from tracks where folder_id = ?", (folder_id,))]
        conn.execute("delete from tracks where folder_id = ?", (folder_id,))
        conn.execute("delete from lib_folders where id = ?", (folder_id,))
        result = _library(conn)
    for name in files:
        if name:
            (db.library_dir() / name).unlink(missing_ok=True)
    cover_path(folder_id).unlink(missing_ok=True)
    _web_mark(folder_id).unlink(missing_ok=True)
    return result


def duration(path: Path) -> int | None:
    try:
        out = subprocess.run(
            ["ffprobe", "-v", "quiet", "-print_format", "json", "-show_format", str(path)],
            capture_output=True, text=True, timeout=60,
        ).stdout
        return round(float(json.loads(out)["format"]["duration"]))
    except Exception:
        return None


@router.post("/folders/{folder_id}/tracks", status_code=201)
async def upload_track(folder_id: int, name: str, request: Request) -> dict:
    """The request body is the file itself. Uploading the same file name again replaces it."""
    original = Path(name).name.strip()
    ext = Path(original).suffix.lower()
    if ext not in AUDIO_TYPES:
        raise HTTPException(422, f"not an audio file the phone can play: {original}")
    with db.session() as conn:
        _folder(conn, folder_id)

    temp = db.library_dir() / f"upload-{uuid.uuid4().hex}{ext}"
    try:
        size = 0
        with temp.open("wb") as f:
            async for chunk in request.stream():
                f.write(chunk)
                size += len(chunk)
        if size == 0:
            raise HTTPException(422, "the file is empty")
        seconds = duration(temp)
        with db.session() as conn:
            old = conn.execute(
                "select id, file_name from tracks where folder_id = ? and original_name = ?", (folder_id, original)
            ).fetchone()
            if old:
                conn.execute("delete from tracks where id = ?", (old["id"],))
            cur = conn.execute(
                "insert into tracks (folder_id, name, original_name, size_bytes, duration_seconds) values (?, ?, ?, ?, ?)",
                (folder_id, Path(original).stem, original, size, seconds),
            )
            file_name = f"{cur.lastrowid}{ext}"
            conn.execute("update tracks set file_name = ? where id = ?", (file_name, cur.lastrowid))
            temp.rename(db.library_dir() / file_name)
            row = conn.execute("select * from tracks where id = ?", (cur.lastrowid,)).fetchone()
        if old and old["file_name"]:
            (db.library_dir() / old["file_name"]).unlink(missing_ok=True)
        in_background(find_cover, folder_id)
        return track_out(row)
    finally:
        temp.unlink(missing_ok=True)


@router.get("/folders/{folder_id}/cover")
def folder_cover(folder_id: int) -> FileResponse:
    path = cover_path(folder_id)
    if not path.exists():
        raise HTTPException(404, "no cover")
    return FileResponse(path, media_type="image/jpeg")


@router.get("/tracks/{track_id}/audio")
def track_audio(track_id: int) -> FileResponse:
    """For the phone to download the whole file. It never plays from here."""
    with db.session() as conn:
        row = conn.execute("select file_name from tracks where id = ? and file_name is not null", (track_id,)).fetchone()
    if not row:
        raise HTTPException(404, "no such file")
    return FileResponse(db.library_dir() / row["file_name"], media_type=AUDIO_TYPES[Path(row["file_name"]).suffix])


class MoveTo(BaseModel):
    folder_id: int


@router.post("/tracks/{track_id}/move")
def move_track(track_id: int, body: MoveTo) -> list[dict]:
    """Puts the file in another folder. Its id stays, so the phone keeps its copy and its place in it."""
    with db.session() as conn:
        track = conn.execute("select * from tracks where id = ?", (track_id,)).fetchone()
        if not track:
            raise HTTPException(404, "no such file")
        folder = _folder(conn, body.folder_id)
        taken = conn.execute(
            "select 1 from tracks where folder_id = ? and original_name = ? and id != ?",
            (folder["id"], track["original_name"], track_id),
        ).fetchone()
        if taken:
            raise HTTPException(409, f"{folder['name']} already has a file called {track['original_name']}")
        conn.execute("update tracks set folder_id = ? where id = ?", (folder["id"], track_id))
    in_background(find_cover, folder["id"])
    with db.session() as conn:
        return _library(conn)


@router.delete("/tracks/{track_id}", status_code=204)
def delete_track(track_id: int) -> None:
    with db.session() as conn:
        row = conn.execute("select file_name from tracks where id = ?", (track_id,)).fetchone()
        if not row:
            return
        conn.execute("delete from tracks where id = ?", (track_id,))
    if row["file_name"]:
        (db.library_dir() / row["file_name"]).unlink(missing_ok=True)
