import subprocess

import pytest
from fastapi.testclient import TestClient

from app import db, library
from app.main import app

AUTH = {"Authorization": "Bearer secret"}


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("SHERPA_MIX_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("SHERPA_MIX_TOKEN", "secret")
    db.init()
    # Covers: found right away, and never looked up online.
    monkeypatch.setattr(library, "in_background", lambda fn, *args: fn(*args))
    monkeypatch.setattr(library, "web_cover", lambda title: None)
    return TestClient(app)


def folder(client, name="Dune", kind="book"):
    return client.post("/library/folders", json={"kind": kind, "name": name}, headers=AUTH).json()["id"]


def upload(client, folder_id, name, data=b"sound"):
    return client.post(f"/library/folders/{folder_id}/tracks", params={"name": name}, content=data, headers=AUTH)


def test_needs_token(client):
    assert client.get("/library").status_code == 401
    assert client.get("/upload").status_code == 200


def test_folder_is_made_once_per_kind(client):
    a = folder(client)
    assert folder(client) == a
    assert folder(client, kind="music") != a


def test_files_come_back_in_natural_order(client):
    book = folder(client)
    for name in ["Part 10.mp3", "Part 2.mp3", "Part 1.mp3"]:
        assert upload(client, book, name).status_code == 201
    [lib] = client.get("/library", headers=AUTH).json()
    assert [t["name"] for t in lib["tracks"]] == ["Part 1", "Part 2", "Part 10"]
    assert lib["tracks"][0]["ext"] == ".mp3"


def test_download_and_replace(client):
    book = folder(client)
    first = upload(client, book, "a.m4b", b"one").json()
    second = upload(client, book, "a.m4b", b"two").json()
    assert client.get(f"/library/tracks/{first['id']}/audio", headers=AUTH).status_code == 404
    assert client.get(f"/library/tracks/{second['id']}/audio", headers=AUTH).content == b"two"
    assert len([f for f in db.library_dir().iterdir() if not f.name.startswith("cover-")]) == 1


def test_rejects_files_the_phone_cannot_play(client):
    book = folder(client)
    assert upload(client, book, "cover.jpg").status_code == 422
    assert upload(client, book, "a.mp3", b"").status_code == 422
    assert list(db.library_dir().iterdir()) == []


def test_delete_folder_removes_files(client):
    book = folder(client)
    upload(client, book, "a.mp3")
    assert client.delete(f"/library/folders/{book}", headers=AUTH).json() == []
    assert list(db.library_dir().iterdir()) == []


def test_move_to_another_folder(client):
    dune, emma = folder(client), folder(client, "Emma")
    track = upload(client, dune, "a.mp3", b"one").json()["id"]
    moved = client.post(f"/library/tracks/{track}/move", json={"folder_id": emma}, headers=AUTH).json()
    assert {f["name"]: [t["id"] for t in f["tracks"]] for f in moved} == {"Dune": [], "Emma": [track]}
    assert client.get(f"/library/tracks/{track}/audio", headers=AUTH).content == b"one"


def test_move_never_overwrites(client):
    dune, emma = folder(client), folder(client, "Emma")
    track = upload(client, dune, "a.mp3").json()["id"]
    upload(client, emma, "a.mp3")
    assert client.post(f"/library/tracks/{track}/move", json={"folder_id": emma}, headers=AUTH).status_code == 409
    assert client.post(f"/library/tracks/{track}/move", json={"folder_id": 99}, headers=AUTH).status_code == 404
    assert [len(f["tracks"]) for f in client.get("/library", headers=AUTH).json()] == [1, 1]


def test_usage(client):
    upload(client, folder(client), "a.mp3", b"12345")
    usage = client.get("/usage", headers=AUTH).json()
    assert (usage["books"], usage["music"], usage["total"]) == (5, 0, 5)
    assert usage["free"] > 0


def test_book_cover_comes_from_inside_the_file(client, tmp_path):
    song = tmp_path / "with-cover.mp3"
    subprocess.run(
        ["ffmpeg", "-v", "quiet", "-f", "lavfi", "-i", "sine=duration=1", "-f", "lavfi", "-i", "color=red:size=64x64",
         "-map", "0", "-map", "1", "-frames:v", "1", "-c:v", "mjpeg", "-disposition:v", "attached_pic", str(song)],
        check=True,
    )
    book = folder(client)
    upload(client, book, "Part 1.mp3", song.read_bytes())
    listed = client.get("/library", headers=AUTH).json()[0]
    assert listed["cover"]
    cover = client.get(f"/library/folders/{book}/cover", headers=AUTH)
    assert cover.status_code == 200 and cover.headers["content-type"] == "image/jpeg"


def test_book_cover_is_looked_up_once_by_title(client, monkeypatch):
    titles = []
    monkeypatch.setattr(library, "web_cover", lambda title: titles.append(title) or b"jpeg")
    book = folder(client)
    upload(client, book, "Part 1.mp3")
    upload(client, book, "Part 2.mp3")
    assert titles == ["Dune"]
    assert client.get(f"/library/folders/{book}/cover", headers=AUTH).content == b"jpeg"

    client.post(f"/library/folders/{book}/rename", json={"name": "Dune Messiah"}, headers=AUTH)
    assert titles == ["Dune", "Dune Messiah"]

    client.delete(f"/library/folders/{book}", headers=AUTH)
    assert not library.cover_path(book).exists()


def test_music_gets_no_cover(client, monkeypatch):
    titles = []
    monkeypatch.setattr(library, "web_cover", lambda title: titles.append(title))
    album = folder(client, "Blue", kind="music")
    upload(client, album, "One.mp3")
    assert titles == []
    assert client.get("/library", headers=AUTH).json()[0]["cover"] is None
