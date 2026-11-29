import pytest
from fastapi.testclient import TestClient

from app import db
from app.main import app

AUTH = {"Authorization": "Bearer secret"}
ZOO = "https://www.youtube.com/watch?v=jNQXAC9IVRw"


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("SHERPA_MIX_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("SHERPA_MIX_TOKEN", "secret")
    db.init()
    return TestClient(app)


def add_item(client):
    return client.post("/items", json={"url": ZOO, "folder": "Tech"}, headers=AUTH).json()


def note(item_id, id="n1", at=41, text="Which book?"):
    return {"id": id, "item_id": item_id, "at_seconds": at, "text": text}


def test_add_twice_saves_once(client):
    item = add_item(client)
    first = client.post("/notes", json=note(item["id"]), headers=AUTH)
    assert first.status_code == 201
    assert first.json()["at_seconds"] == 41
    client.post("/notes", json=note(item["id"]), headers=AUTH)
    assert len(client.get("/notes", headers=AUTH).json()) == 1


def test_bad_notes(client):
    item = add_item(client)
    assert client.post("/notes", json=note(item["id"], text="  "), headers=AUTH).status_code == 422
    assert client.post("/notes", json=note(999), headers=AUTH).status_code == 404


def test_edit_and_delete(client):
    item = add_item(client)
    client.post("/notes", json=note(item["id"]), headers=AUTH)
    edited = client.post("/notes/n1", json={"at_seconds": 38, "text": "Which book? Ask"}, headers=AUTH).json()
    assert (edited["at_seconds"], edited["text"]) == (38, "Which book? Ask")
    assert client.post("/notes/n1", json={"at_seconds": 1, "text": " "}, headers=AUTH).status_code == 422
    assert client.delete("/notes/n1", headers=AUTH).status_code == 204
    assert client.get("/notes", headers=AUTH).json() == []
    assert client.post("/notes/n1", json={"at_seconds": 1, "text": "x"}, headers=AUTH).status_code == 404


def test_notes_go_with_their_folder(client):
    item = add_item(client)
    client.post("/notes", json=note(item["id"]), headers=AUTH)
    folder_id = client.get("/folders", headers=AUTH).json()[0]["id"]
    client.delete(f"/folders/{folder_id}", headers=AUTH)
    assert client.get("/notes", headers=AUTH).json() == []


def test_numbers_sent_as_text(client):
    """The phone sends every value as text."""
    item = add_item(client)
    body = {"id": "n2", "item_id": str(item["id"]), "at_seconds": "41", "text": "x"}
    assert client.post("/notes", json=body, headers=AUTH).json()["at_seconds"] == 41


def test_delete_video_takes_its_notes(client):
    item = add_item(client)
    client.post("/notes", json=note(item["id"]), headers=AUTH)
    assert client.delete(f"/items/{item['id']}", headers=AUTH).status_code == 204
    assert client.get("/items", headers=AUTH).json() == []
    assert client.get("/notes", headers=AUTH).json() == []
    assert client.delete(f"/items/{item['id']}", headers=AUTH).status_code == 204
