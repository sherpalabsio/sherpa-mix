import pytest
from fastapi.testclient import TestClient

from app import db, downloader
from app.main import app, parse_youtube_id

AUTH = {"Authorization": "Bearer secret"}
ZOO = "https://www.youtube.com/watch?v=jNQXAC9IVRw"


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("SHERPA_MIX_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("SHERPA_MIX_TOKEN", "secret")
    db.init()
    return TestClient(app)  # not used as a context manager, so no real downloader thread


def fake_fetch(url, youtube_id, out_dir):
    (out_dir / f"{youtube_id}.m4a").write_bytes(b"audio")
    return {
        "title": "Me at the zoo",
        "channel": "jawed",
        "published_on": "2005-04-24",
        "duration_seconds": 19,
        "file_name": f"{youtube_id}.m4a",
    }


def add(client, url=ZOO, folder="Tech"):
    return client.post("/items", json={"url": url, "folder": folder}, headers=AUTH)


def test_needs_token(client):
    assert client.post("/items", json={"url": ZOO, "folder": "Tech"}).status_code == 401
    assert client.get("/health").status_code == 200


def test_add_puts_item_at_end_of_todo(client):
    first = add(client)
    second = add(client, "https://youtu.be/dQw4w9WgXcQ?t=42", "Product")

    assert first.status_code == 201
    assert first.json()["status"] == "queued"
    assert first.json()["folder"] == "Tech"
    assert [first.json()["position"], second.json()["position"]] == [1, 2]
    assert second.json()["url"] == "https://www.youtube.com/watch?v=dQw4w9WgXcQ"


def test_adding_same_video_twice_returns_existing(client):
    first = add(client)
    again = add(client, ZOO + "&list=PL123", "Trading")
    assert again.status_code == 200
    assert again.json()["id"] == first.json()["id"]
    assert again.json()["folder"] == "Tech"


def test_rejects_non_youtube_links(client):
    assert add(client, "https://vimeo.com/123").status_code == 422
    assert add(client, folder="  ").status_code == 422


def test_download_makes_audio_available(client):
    item_id = add(client).json()["id"]
    assert client.get(f"/items/{item_id}/audio", headers=AUTH).status_code == 409

    assert downloader.process_one(fetch=fake_fetch) is True
    assert downloader.process_one(fetch=fake_fetch) is False

    item = client.get(f"/items/{item_id}", headers=AUTH).json()
    assert item["status"] == "ready"
    assert item["title"] == "Me at the zoo"
    assert item["published_on"] == "2005-04-24"
    audio = client.get(item["audio_url"], headers=AUTH)
    assert audio.status_code == 200
    assert audio.content == b"audio"


def test_failed_download_keeps_the_reason(client):
    item_id = add(client).json()["id"]

    def broken(*_):
        raise RuntimeError("Sign in to confirm you're not a bot")

    downloader.process_one(fetch=broken)
    item = client.get(f"/items/{item_id}", headers=AUTH).json()
    assert item["status"] == "failed"
    assert "not a bot" in item["error"]


def test_lists_and_folders(client):
    add(client)
    add(client, "https://youtu.be/dQw4w9WgXcQ", "Product")

    todo = client.get("/items", params={"folder": "Product"}, headers=AUTH).json()
    assert [i["youtube_id"] for i in todo] == ["dQw4w9WgXcQ"]
    assert client.get("/items", params={"list": "listened"}, headers=AUTH).json() == []

    folders = client.get("/folders", headers=AUTH).json()
    assert folders == [{"name": "Product", "todo_count": 1}, {"name": "Tech", "todo_count": 1}]


@pytest.mark.parametrize(
    "url,expected",
    [
        ("https://www.youtube.com/watch?v=jNQXAC9IVRw", "jNQXAC9IVRw"),
        ("https://m.youtube.com/watch?feature=share&v=jNQXAC9IVRw", "jNQXAC9IVRw"),
        ("https://youtu.be/jNQXAC9IVRw?si=abc", "jNQXAC9IVRw"),
        ("https://www.youtube.com/shorts/jNQXAC9IVRw", "jNQXAC9IVRw"),
        ("https://www.youtube.com/live/jNQXAC9IVRw", "jNQXAC9IVRw"),
        ("https://www.youtube.com/@jawed", None),
        ("https://evil.com/watch?v=jNQXAC9IVRw", None),
    ],
)
def test_parse_youtube_id(url, expected):
    assert parse_youtube_id(url) == expected
