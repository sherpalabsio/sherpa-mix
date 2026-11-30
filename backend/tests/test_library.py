import pytest
from fastapi.testclient import TestClient

from app import db
from app.main import app

AUTH = {"Authorization": "Bearer secret"}


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("SHERPA_MIX_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("SHERPA_MIX_TOKEN", "secret")
    db.init()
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
    assert len(list(db.library_dir().iterdir())) == 1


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


def test_usage(client):
    upload(client, folder(client), "a.mp3", b"12345")
    usage = client.get("/usage", headers=AUTH).json()
    assert (usage["books"], usage["music"], usage["total"]) == (5, 0, 5)
    assert usage["free"] > 0
