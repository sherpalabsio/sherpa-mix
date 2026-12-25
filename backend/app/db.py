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
  pinned_at text,
  credited_at text,
  skipped_at text,
  raised_from_lufs real,
  hook_note text
);

-- Music and audiobooks, uploaded by hand. A folder is an album or playlist, or one book.
-- Ids never come back after a delete, so the phone can't mix up an old file with a new one.
create table if not exists lib_folders (
  id integer primary key autoincrement,
  kind text not null check (kind in ('music', 'book')),
  name text not null,
  unique (kind, name)
);

create table if not exists tracks (
  id integer primary key autoincrement,
  folder_id integer not null references lib_folders(id) on delete cascade,
  name text not null,
  original_name text not null,
  file_name text,
  size_bytes integer,
  duration_seconds integer,
  added_at text not null default (datetime('now')),
  unique (folder_id, original_name)
);

create table if not exists notes (
  id text primary key,
  item_id integer not null references items(id) on delete cascade,
  at_seconds integer not null,
  text text not null,
  created_at text not null default (datetime('now')),
  original_text text,
  claude_tries integer not null default 0,
  claude_retry_at text,
  claude_error text
);

-- The thread under a note.
create table if not exists note_replies (
  id text primary key,
  note_id text not null references notes(id) on delete cascade,
  author text not null check (author in ('me', 'claude')),
  text text not null,
  created_at text not null default (datetime('now'))
);

-- One row per call to Claude, kept when the note is deleted. The cost is what the API would
-- have charged; the calls themselves run on a subscription.
create table if not exists claude_calls (
  id integer primary key,
  note_id text not null,
  item_id integer not null,
  question text not null,
  model text not null,
  input_tokens integer not null default 0,
  cache_write_tokens integer not null default 0,
  cache_read_tokens integer not null default 0,
  output_tokens integer not null default 0,
  web_searches integer not null default 0,
  cost_usd real not null default 0,
  ms integer,
  error text,
  created_at text not null default (datetime('now'))
);
"""


def data_dir() -> Path:
    return Path(os.environ.get("SHERPA_MIX_DATA_DIR", "data"))


def audio_dir() -> Path:
    return data_dir() / "audio"


def captions_path(file_name: str) -> Path:
    return audio_dir() / (Path(file_name).stem + ".captions.json")


def remove_audio(file_name: str) -> None:
    """Deletes a video's audio file and its captions."""
    (audio_dir() / file_name).unlink(missing_ok=True)
    captions_path(file_name).unlink(missing_ok=True)


def library_dir() -> Path:
    return data_dir() / "library"


def init() -> None:
    audio_dir().mkdir(parents=True, exist_ok=True)
    library_dir().mkdir(parents=True, exist_ok=True)
    with session() as conn:
        conn.executescript(SCHEMA)
        columns = [r["name"] for r in conn.execute("pragma table_info(items)")]
        if "pinned_at" not in columns:
            conn.execute("alter table items add column pinned_at text")
        if "credited_at" not in columns:
            conn.execute("alter table items add column credited_at text")
        if "skipped_at" not in columns:
            conn.execute("alter table items add column skipped_at text")
        # How loud a very quiet video was before the server raised it to normal; null if left alone.
        if "raised_from_lufs" not in columns:
            conn.execute("alter table items add column raised_from_lufs real")
        # What the downloader did about a hook at the start, for debugging a file that wasn't cut.
        if "hook_note" not in columns:
            conn.execute("alter table items add column hook_note text")
        # Claude on notes: what the note said before Claude replaced it, and failed tries.
        columns = [r["name"] for r in conn.execute("pragma table_info(notes)")]
        if "original_text" not in columns:
            conn.execute("alter table notes add column original_text text")
            conn.execute("alter table notes add column claude_tries integer not null default 0")
            conn.execute("alter table notes add column claude_retry_at text")
            conn.execute("alter table notes add column claude_error text")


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
