import os
import re
from contextlib import asynccontextmanager
from urllib.parse import urlparse

from fastapi import APIRouter, Depends, FastAPI, Header, HTTPException, Response
from fastapi.responses import FileResponse
from pydantic import BaseModel

from . import db, downloader


@asynccontextmanager
async def lifespan(_app):
    db.init()
    downloader.start()
    yield


app = FastAPI(title="sherpa_mix", lifespan=lifespan)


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


def item_out(row) -> dict:
    item = dict(row)
    del item["folder_id"], item["file_name"]
    item["audio_url"] = f"/items/{item['id']}/audio" if item["status"] == "ready" else None
    return item


def get_item(conn, item_id: int) -> dict:
    row = conn.execute(ITEM_SELECT + " where items.id = ?", (item_id,)).fetchone()
    if not row:
        raise HTTPException(404, "no such item")
    return item_out(row)


class AddItem(BaseModel):
    url: str
    folder: str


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
            "insert into items (youtube_id, url, folder_id, position) values (?, ?, ?, ?)",
            (youtube_id, f"https://www.youtube.com/watch?v={youtube_id}", folder_id, position),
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


@api.get("/folders")
def list_folders() -> list[dict]:
    with db.session() as conn:
        rows = conn.execute(
            """select folders.name, count(items.id) as todo_count from folders
               left join items on items.folder_id = folders.id and items.list = 'todo'
               group by folders.id order by folders.name"""
        ).fetchall()
    return [dict(r) for r in rows]


@app.get("/health")
def health() -> dict:
    return {"ok": True}


app.include_router(api)
