"""SQLite storage. One file on disk, next to the downloaded audio."""
import os
import sqlite3
from contextlib import contextmanager
from pathlib import Path

SCHEMA = """
create table if not exists folders (
  id integer primary key,
  name text not null unique
);

create table if not exists items (
  id integer primary key,
  youtube_id text not null unique,
  url text not null,
  folder_id integer not null references folders(id),
  list text not null default 'todo' check (list in ('todo', 'listened')),
  position integer not null,
  status text not null default 'queued'
    check (status in ('queued', 'downloading', 'ready', 'failed')),
  error text,
  title text,
  channel text,
  published_on text,
  duration_seconds integer,
  file_name text,
  added_at text not null default (datetime('now')),
  on_phone_at text,
  listened_at text,
  pinned_at text
);

create table if not exists notes (
  id text primary key,
  item_id integer not null references items(id) on delete cascade,
  at_seconds integer not null,
  text text not null,
  created_at text not null default (datetime('now'))
);
"""


def data_dir() -> Path:
    return Path(os.environ.get("SHERPA_MIX_DATA_DIR", "data"))


def audio_dir() -> Path:
    return data_dir() / "audio"


def init() -> None:
    audio_dir().mkdir(parents=True, exist_ok=True)
    with session() as conn:
        conn.executescript(SCHEMA)
        columns = [r["name"] for r in conn.execute("pragma table_info(items)")]
        if "pinned_at" not in columns:
            conn.execute("alter table items add column pinned_at text")


@contextmanager
def session():
    """A connection that commits on success, rolls back on error, then closes."""
    conn = sqlite3.connect(data_dir() / "sherpa_mix.sqlite3", timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("pragma journal_mode = wal")
    conn.execute("pragma foreign_keys = on")
    try:
        with conn:
            yield conn
    finally:
        conn.close()
