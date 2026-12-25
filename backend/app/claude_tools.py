"""What Claude can use while answering a note: read-only SQL on the whole database, and the
videos' transcripts. Claude Code starts this as a separate program (an MCP server)."""
import json
import sqlite3

from mcp.server.mcpserver import MCPServer

from . import db

MAX_CHARS = 30_000

server = MCPServer("mix")


def _short(text: str) -> str:
    return text if len(text) <= MAX_CHARS else text[:MAX_CHARS] + "\n(cut here, ask for less)"


@server.tool()
def sql(query: str) -> str:
    """Run a read-only SQLite query on the app's database: folders, items (videos), notes,
    note_replies, lib_folders and tracks (music and audiobooks). The tables' definitions are in
    sqlite_master."""
    conn = sqlite3.connect(f"file:{db.data_dir().resolve()}/sherpa_mix.sqlite3?mode=ro", uri=True, timeout=10)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute(query).fetchmany(500)
    finally:
        conn.close()
    return _short("\n".join(json.dumps(dict(r), ensure_ascii=False) for r in rows) or "no rows")


@server.tool()
def transcript(item_id: int, from_second: int = 0, to_second: int = 1_000_000) -> str:
    """What is said in a video between two seconds, one line per caption, each starting with
    its second. Same clock as the notes' at_seconds."""
    return _short(read_transcript(item_id, from_second, to_second) or "no transcript here")


def read_transcript(item_id: int, start: int, end: int) -> str:
    with db.session() as conn:
        row = conn.execute("select file_name from items where id = ?", (item_id,)).fetchone()
    path = row and row["file_name"] and db.captions_path(row["file_name"])
    if not path or not path.exists():
        return ""
    lines = json.loads(path.read_text())
    return "\n".join(f"{int(a)} {text}" for a, b, text in lines if b >= start and a <= end)


if __name__ == "__main__":
    server.run()
