import logging
import os
import re
import shutil
from contextlib import asynccontextmanager
from pathlib import Path
from urllib.parse import urlparse

from fastapi import APIRouter, Depends, FastAPI, Header, HTTPException, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse
from pydantic import BaseModel

from . import claude, db, downloader, library


@asynccontextmanager
async def lifespan(_app):
    db.init()
    downloader.start()
    claude.start()
    library.find_all_covers()
    yield


# Our own info lines (hook cut, audio raised) go to the server log; other libraries stay quiet.
logging.basicConfig(format="%(asctime)s %(levelname)s %(name)s: %(message)s")
logging.getLogger("app").setLevel(logging.INFO)

app = FastAPI(title="sherpa_mix", lifespan=lifespan)
# The Chrome extension calls the server from its own page; every call still needs the password.
app.add_middleware(
    CORSMiddleware,
    allow_origin_regex=r"chrome-extension://[a-p]{32}",
    allow_methods=["GET", "POST", "DELETE"],
    allow_headers=["Authorization", "Content-Type"],
)


def require_token(authorization: str = Header("")) -> None:
    token = os.environ.get("SHERPA_MIX_TOKEN")
    if not token or authorization != f"Bearer {token}":
        raise HTTPException(401, "bad or missing token")


api = APIRouter(dependencies=[Depends(require_token)])

_ID = r"([A-Za-z0-9_-]{11})"
_ID_PATTERNS = [rf"[?&]v={_ID}", rf"youtu\.be/{_ID}", rf"/(?:shorts|live|embed)/{_ID}"]


def parse_youtube_id(url: str) -> str | None:
    host = urlparse(url).hostname or ""
    if not (host == "youtu.be" or host.endswith("youtube.com")):
        return None
    for pattern in _ID_PATTERNS:
        if m := re.search(pattern, url):
            return m.group(1)
    return None


ITEM_SELECT = """
select items.*, folders.name as folder from items join folders on folders.id = items.folder_id
"""


def stage(item: dict) -> str:
    """Where the item is on its way to the phone: waiting, downloading, failed, on_server, on_phone."""
    if item["status"] == "ready":
        return "on_phone" if item["on_phone_at"] else "on_server"
    return "waiting" if item["status"] == "queued" else item["status"]


def item_out(row) -> dict:
    item = dict(row)
    del item["folder_id"], item["file_name"]
    item["stage"] = stage(item)
    item["progress"] = downloader.progress.get(item["id"]) if item["status"] == "downloading" else None
    item["raising"] = item["id"] in downloader.raising
    item["processing"] = item["id"] in downloader.processing
    item["audio_url"] = f"/items/{item['id']}/audio" if item["status"] == "ready" else None
    item["has_captions"] = bool(row["file_name"]) and db.captions_path(row["file_name"]).exists()
    return item


def get_item(conn, item_id: int) -> dict:
    row = conn.execute(ITEM_SELECT + " where items.id = ?", (item_id,)).fetchone()
    if not row:
        raise HTTPException(404, "no such item")
    return item_out(row)


class AddItem(BaseModel):
    url: str
    folder: str
    title: str | None = None  # the browser tab's title, shown until the download fills in the real one


@api.post("/items", status_code=201)
def add_item(body: AddItem, response: Response) -> dict:
    youtube_id = parse_youtube_id(body.url)
    folder = body.folder.strip()
    if not youtube_id:
        raise HTTPException(422, "not a YouTube video link")
    if not folder:
        raise HTTPException(422, "folder is empty")

    with db.session() as conn:
        existing = conn.execute("select id from items where youtube_id = ?", (youtube_id,)).fetchone()
        if existing:
            response.status_code = 200
            return get_item(conn, existing["id"])

        conn.execute("insert into folders (name) values (?) on conflict (name) do nothing", (folder,))
        folder_id = conn.execute("select id from folders where name = ?", (folder,)).fetchone()["id"]
        position = conn.execute(
            "select coalesce(max(position), 0) + 1 from items where list = 'todo'"
        ).fetchone()[0]
        cur = conn.execute(
            "insert into items (youtube_id, url, folder_id, position, title) values (?, ?, ?, ?, ?)",
            (youtube_id, f"https://www.youtube.com/watch?v={youtube_id}", folder_id, position, body.title),
        )
        item = get_item(conn, cur.lastrowid)

    downloader.wake()
    return item


@api.get("/items")
def list_items(list: str = "todo", folder: str | None = None) -> list[dict]:
    if list not in ("todo", "listened"):
        raise HTTPException(422, "list must be todo or listened")
    order = "items.position" if list == "todo" else "items.listened_at desc"
    sql = ITEM_SELECT + " where items.list = ?"
    args = [list]
    if folder:
        sql += " and folders.name = ?"
        args.append(folder)
    with db.session() as conn:
        rows = conn.execute(f"{sql} order by {order}", args).fetchall()
    return [item_out(r) for r in rows]


@api.get("/items/{item_id}")
def show_item(item_id: int) -> dict:
    with db.session() as conn:
        return get_item(conn, item_id)


@api.get("/items/{item_id}/audio")
def item_audio(item_id: int) -> FileResponse:
    with db.session() as conn:
        row = conn.execute("select status, file_name from items where id = ?", (item_id,)).fetchone()
    if not row:
        raise HTTPException(404, "no such item")
    if row["status"] != "ready":
        raise HTTPException(409, f"audio not ready, status is {row['status']}")
    return FileResponse(db.audio_dir() / row["file_name"], media_type="audio/mp4")


@api.get("/items/{item_id}/captions")
def item_captions(item_id: int) -> FileResponse:
    """The video's captions as [start second, end second, text] lines, timed to the audio."""
    with db.session() as conn:
        row = conn.execute("select file_name from items where id = ?", (item_id,)).fetchone()
    if not row or not row["file_name"] or not db.captions_path(row["file_name"]).exists():
        raise HTTPException(404, "no captions")
    return FileResponse(db.captions_path(row["file_name"]), media_type="application/json")


@api.post("/items/{item_id}/retry")
def retry_item(item_id: int) -> dict:
    with db.session() as conn:
        conn.execute("update items set status = 'queued', error = null where id = ? and status = 'failed'", (item_id,))
        item = get_item(conn, item_id)
    downloader.wake()
    return item


@api.post("/items/{item_id}/on_phone")
def item_on_phone(item_id: int) -> dict:
    """The phone calls this once it has saved the audio file."""
    with db.session() as conn:
        conn.execute(
            "update items set on_phone_at = coalesce(on_phone_at, datetime('now')) where id = ? and status = 'ready'",
            (item_id,),
        )
        return get_item(conn, item_id)


@api.post("/items/{item_id}/listened")
def item_listened(item_id: int) -> dict:
    with db.session() as conn:
        conn.execute(
            "update items set list = 'listened', listened_at = coalesce(listened_at, datetime('now')) where id = ?",
            (item_id,),
        )
        return get_item(conn, item_id)


@api.post("/items/{item_id}/todo")
def item_back_to_todo(item_id: int) -> dict:
    with db.session() as conn:
        conn.execute("update items set list = 'todo', listened_at = null where id = ?", (item_id,))
        return get_item(conn, item_id)


@api.post("/items/{item_id}/credited")
def credit_item(item_id: int) -> dict:
    """Watched and liked on YouTube, so the author got the view."""
    return set_credit(item_id, "credited_at = coalesce(credited_at, datetime('now')), skipped_at = null")


@api.post("/items/{item_id}/skipped")
def skip_item(item_id: int) -> dict:
    """Not worth a view on YouTube."""
    return set_credit(item_id, "skipped_at = coalesce(skipped_at, datetime('now')), credited_at = null")


@api.post("/items/{item_id}/uncredited")
def uncredit_item(item_id: int) -> dict:
    """Back to still to decide."""
    return set_credit(item_id, "credited_at = null, skipped_at = null")


def set_credit(item_id: int, change: str) -> dict:
    with db.session() as conn:
        conn.execute(f"update items set {change} where id = ?", (item_id,))
        return get_item(conn, item_id)


@api.post("/items/{item_id}/pin")
def pin_item(item_id: int) -> dict:
    with db.session() as conn:
        conn.execute("update items set pinned_at = coalesce(pinned_at, datetime('now')) where id = ?", (item_id,))
        return get_item(conn, item_id)


@api.post("/items/{item_id}/unpin")
def unpin_item(item_id: int) -> dict:
    with db.session() as conn:
        conn.execute("update items set pinned_at = null where id = ?", (item_id,))
        return get_item(conn, item_id)


@api.delete("/items/{item_id}", status_code=204)
def delete_item(item_id: int) -> None:
    """Deletes the video, its notes and its audio file."""
    with db.session() as conn:
        row = conn.execute("select file_name from items where id = ?", (item_id,)).fetchone()
        if not row:
            return
        conn.execute("delete from items where id = ?", (item_id,))
    if row["file_name"]:
        db.remove_audio(row["file_name"])


class MoveItem(BaseModel):
    folder: str


@api.post("/items/{item_id}/move")
def move_item(item_id: int, body: MoveItem) -> dict:
    with db.session() as conn:
        get_item(conn, item_id)
        folder = conn.execute("select id from folders where name = ?", (body.folder.strip(),)).fetchone()
        if not folder:
            raise HTTPException(404, "no such folder")
        conn.execute("update items set folder_id = ? where id = ?", (folder["id"], item_id))
        return get_item(conn, item_id)


@api.get("/progress")
def progress(url: str | None = None) -> dict:
    """For the Chrome panel: everything still on its way to the phone and the last 5 that made it,
    newest added first.
    With url, also the folder and id of that video, if it was added."""
    youtube_id = parse_youtube_id(url) if url else None
    with db.session() as conn:
        current = conn.execute(ITEM_SELECT + " where items.youtube_id = ?", (youtube_id,)).fetchone()
        rows = [item_out(r) for r in conn.execute(ITEM_SELECT + " where items.list = 'todo' order by items.position")]
        done = [
            item_out(r)
            for r in conn.execute(ITEM_SELECT + " where items.on_phone_at is not null order by items.on_phone_at desc, items.id desc limit 5")
        ]
    pending = [i for i in rows if i["stage"] != "on_phone"]
    # Newest added on top. Ids grow with each add.
    items = sorted(pending + done, key=lambda i: -i["id"])
    counts = {s: 0 for s in ("waiting", "downloading", "failed", "on_server", "on_phone")}
    for i in rows:
        counts[i["stage"]] += 1
    return {
        "counts": counts,
        "items": items,
        "folder": current["folder"] if current else None,
        "item_id": current["id"] if current else None,
    }


@api.get("/folders")
def list_folders() -> list[dict]:
    with db.session() as conn:
        return _folders(conn)


def _folders(conn) -> list[dict]:
    rows = conn.execute(
        """select folders.id, folders.name,
                  coalesce(sum(items.list = 'todo'), 0) as todo_count,
                  count(items.id) as item_count
           from folders left join items on items.folder_id = folders.id
           group by folders.id order by folders.name collate nocase"""
    ).fetchall()
    return [dict(r) for r in rows]


def _folder_exists(conn, folder_id: int) -> None:
    if not conn.execute("select 1 from folders where id = ?", (folder_id,)).fetchone():
        raise HTTPException(404, "no such folder")


class FolderName(BaseModel):
    name: str


@api.post("/folders", status_code=201)
def create_folder(body: FolderName) -> list[dict]:
    name = body.name.strip()
    if not name:
        raise HTTPException(422, "folder name is empty")
    with db.session() as conn:
        if conn.execute("select 1 from folders where name = ?", (name,)).fetchone():
            raise HTTPException(409, f"there is already a folder called {name}")
        conn.execute("insert into folders (name) values (?)", (name,))
        return _folders(conn)


@api.post("/folders/{folder_id}/rename")
def rename_folder(folder_id: int, body: FolderName) -> list[dict]:
    name = body.name.strip()
    if not name:
        raise HTTPException(422, "folder name is empty")
    with db.session() as conn:
        _folder_exists(conn, folder_id)
        if conn.execute("select 1 from folders where name = ? and id != ?", (name, folder_id)).fetchone():
            raise HTTPException(409, f"there is already a folder called {name}")
        conn.execute("update folders set name = ? where id = ?", (name, folder_id))
        return _folders(conn)


@api.delete("/folders/{folder_id}")
def delete_folder(folder_id: int) -> list[dict]:
    """Deletes the folder with all its videos, audio files included."""
    with db.session() as conn:
        _folder_exists(conn, folder_id)
        files = [r["file_name"] for r in conn.execute(
            "select file_name from items where folder_id = ? and file_name is not null", (folder_id,)
        )]
        conn.execute("delete from items where folder_id = ?", (folder_id,))
        conn.execute("delete from folders where id = ?", (folder_id,))
        for name in files:
            db.remove_audio(name)
        return _folders(conn)


class NewNote(BaseModel):
    id: str  # made by the phone, so a note added offline and sent twice is saved once
    item_id: int
    at_seconds: int
    text: str


NOTE_SELECT = "select id, item_id, at_seconds, text, created_at, original_text, claude_tries, claude_error from notes"


def _note_out(conn, row) -> dict:
    """The note with its thread. claude: null, waiting, thinking or failed."""
    note = dict(row)
    tries = note.pop("claude_tries")
    note["replies"] = claude.replies(conn, note["id"])
    note["claude"] = None
    if claude.question(note, note["replies"]):
        failed = tries >= claude.MAX_TRIES
        note["claude"] = "thinking" if note["id"] == claude.thinking else "failed" if failed else "waiting"
    return note


def _note(conn, note_id: str) -> dict:
    row = conn.execute(NOTE_SELECT + " where id = ?", (note_id,)).fetchone()
    if not row:
        raise HTTPException(404, "no such note")
    return _note_out(conn, row)


@api.get("/notes")
def list_notes() -> list[dict]:
    with db.session() as conn:
        return [_note_out(conn, r) for r in conn.execute(NOTE_SELECT + " order by item_id, at_seconds").fetchall()]


@api.post("/notes", status_code=201)
def add_note(body: NewNote) -> dict:
    text = body.text.strip()
    if not text:
        raise HTTPException(422, "note is empty")
    with db.session() as conn:
        get_item(conn, body.item_id)
        conn.execute(
            "insert into notes (id, item_id, at_seconds, text) values (?, ?, ?, ?) on conflict (id) do nothing",
            (body.id, body.item_id, max(0, body.at_seconds), text),
        )
        note = _note(conn, body.id)
    claude.wake()
    return note


class EditNote(BaseModel):
    at_seconds: int
    text: str


@api.post("/notes/{note_id}")
def edit_note(note_id: str, body: EditNote) -> dict:
    text = body.text.strip()
    if not text:
        raise HTTPException(422, "note is empty")
    with db.session() as conn:
        _note(conn, note_id)
        conn.execute("update notes set at_seconds = ?, text = ? where id = ?", (max(0, body.at_seconds), text, note_id))
        claude.forget_failure(conn, note_id)
        note = _note(conn, note_id)
    claude.wake()
    return note


class NewReply(BaseModel):
    id: str  # made by the phone, like a note's
    text: str


@api.post("/notes/{note_id}/replies", status_code=201)
def add_reply(note_id: str, body: NewReply) -> dict:
    """Adds my reply to the note's thread and returns the whole note."""
    text = body.text.strip()
    if not text:
        raise HTTPException(422, "reply is empty")
    with db.session() as conn:
        _note(conn, note_id)
        conn.execute(
            "insert into note_replies (id, note_id, author, text) values (?, ?, 'me', ?) on conflict (id) do nothing",
            (body.id, note_id, text),
        )
        claude.forget_failure(conn, note_id)
        note = _note(conn, note_id)
    claude.wake()
    return note


@api.post("/notes/{note_id}/retry")
def retry_note(note_id: str) -> dict:
    """Asks Claude again after it failed."""
    with db.session() as conn:
        _note(conn, note_id)
        claude.forget_failure(conn, note_id)
        note = _note(conn, note_id)
    claude.wake()
    return note


@api.delete("/notes/{note_id}", status_code=204)
def delete_note(note_id: str) -> None:
    with db.session() as conn:
        conn.execute("delete from notes where id = ?", (note_id,))


@api.get("/claude/usage")
def claude_usage(month: str | None = None) -> dict:
    """What Claude used on notes in a month ("2026-12", UTC, the newest one by default), per video,
    and what it would have cost on the API. The most expensive video first."""
    with db.session() as conn:
        months = [r[0] for r in conn.execute(
            "select distinct strftime('%Y-%m', created_at) as month from claude_calls order by month desc")]
        month = month or (months[0] if months else None)
        rows = conn.execute(
            """select claude_calls.*, items.title,
                 input_tokens + cache_write_tokens + cache_read_tokens + output_tokens as tokens
               from claude_calls left join items on items.id = item_id
               where strftime('%Y-%m', claude_calls.created_at) = ? order by claude_calls.id desc""",
            (month,)).fetchall()
    videos: dict[int, dict] = {}
    for row in rows:
        video = videos.setdefault(row["item_id"], {
            "item_id": row["item_id"], "title": row["title"], "cost_usd": 0, "calls": []})
        video["cost_usd"] += row["cost_usd"]
        video["calls"].append({k: row[k] for k in row.keys() if k not in ("item_id", "title")})
    return {"month": month, "months": months, "cost_usd": sum(r["cost_usd"] for r in rows),
            "videos": sorted(videos.values(), key=lambda v: -v["cost_usd"])}


@api.get("/usage")
def usage() -> dict:
    """Bytes used on the server by videos, music and audiobooks, and what's left on its disk."""
    with db.session() as conn:
        kinds = dict(conn.execute(
            "select lib_folders.kind, coalesce(sum(tracks.size_bytes), 0) from tracks"
            " join lib_folders on lib_folders.id = tracks.folder_id group by lib_folders.kind"
        ).fetchall())
    videos = sum(f.stat().st_size for f in db.audio_dir().iterdir() if f.is_file())
    music, books = kinds.get("music", 0), kinds.get("book", 0)
    return {"videos": videos, "music": music, "books": books, "total": videos + music + books,
            "free": shutil.disk_usage(db.data_dir()).free}


UPLOAD_PAGE = Path(__file__).parent / "upload.html"


@app.get("/upload", include_in_schema=False)
def upload_page() -> HTMLResponse:
    """The web page for adding music and audiobooks. It asks for the password itself."""
    return HTMLResponse(UPLOAD_PAGE.read_text())


CLAUDE_PAGE = Path(__file__).parent / "claude.html"


@app.get("/claude", include_in_schema=False)
def claude_page() -> HTMLResponse:
    """The web page with what Claude used. It asks for the password itself."""
    return HTMLResponse(CLAUDE_PAGE.read_text())


@app.get("/health")
def health() -> dict:
    return {"ok": True}


api.include_router(library.router)
app.include_router(api)
