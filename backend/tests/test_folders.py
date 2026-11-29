import sqlite3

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


def add(client, video, folder):
    return client.post("/items", json={"url": f"https://youtu.be/{video}", "folder": folder}, headers=AUTH)


def folders(client):
    return client.get("/folders", headers=AUTH).json()


def names(client):
    return [f["name"] for f in folders(client)]


def make_empty_folder(client, name):
    """Folders are made by adding a video; to get an empty one, move the video away (via SQL)."""
    add(client, f"{name:_<11}"[:11], name)
    with db.session() as conn:
        conn.execute("delete from items where folder_id = (select id from folders where name = ?)", (name,))


def test_new_folders_go_last(client):
    for name in ["Tech", "Product", "Trading"]:
        add(client, f"{name:_<11}"[:11], name)
    assert names(client) == ["Tech", "Product", "Trading"]


def test_reorder(client):
    for name in ["Tech", "Product", "Trading"]:
        add(client, f"{name:_<11}"[:11], name)
    ids = {f["name"]: f["id"] for f in folders(client)}
    res = client.put("/folders/order", json={"ids": [ids["Trading"], ids["Tech"], ids["Product"]]}, headers=AUTH)
    assert [f["name"] for f in res.json()] == ["Trading", "Tech", "Product"]


def test_rename_keeps_items(client):
    add(client, "jNQXAC9IVRw", "Tech")
    folder_id = folders(client)[0]["id"]
    res = client.post(f"/folders/{folder_id}/rename", json={"name": " Engineering "}, headers=AUTH)
    assert res.json()[0]["name"] == "Engineering"
    assert client.get("/items", headers=AUTH).json()[0]["folder"] == "Engineering"


def test_rename_refuses_duplicates_and_blanks(client):
    add(client, "jNQXAC9IVRw", "Tech")
    add(client, "dQw4w9WgXcQ", "Product")
    tech = folders(client)[0]["id"]
    assert client.post(f"/folders/{tech}/rename", json={"name": "Product"}, headers=AUTH).status_code == 409
    assert client.post(f"/folders/{tech}/rename", json={"name": "  "}, headers=AUTH).status_code == 422
    assert client.post("/folders/999/rename", json={"name": "X"}, headers=AUTH).status_code == 404


def test_delete_only_when_empty(client):
    add(client, "jNQXAC9IVRw", "Tech")
    make_empty_folder(client, "Old")
    ids = {f["name"]: f["id"] for f in folders(client)}
    assert client.delete(f"/folders/{ids['Tech']}", headers=AUTH).status_code == 409
    assert client.delete(f"/folders/{ids['Old']}", headers=AUTH).status_code == 200
    assert names(client) == ["Tech"]


def test_old_database_gets_folder_order(tmp_path, monkeypatch):
    monkeypatch.setenv("SHERPA_MIX_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("SHERPA_MIX_TOKEN", "secret")
    conn = sqlite3.connect(tmp_path / "sherpa_mix.sqlite3")
    conn.executescript("create table folders (id integer primary key, name text not null unique);"
                       "insert into folders (name) values ('Tech'), ('Product');")
    conn.commit()
    conn.close()
    db.init()
    assert names(TestClient(app)) == ["Tech", "Product"]


def test_create_empty_folder_at_the_end(client):
    add(client, "jNQXAC9IVRw", "Tech")
    res = client.post("/folders", json={"name": " Trading "}, headers=AUTH)
    assert res.status_code == 201
    assert [(f["name"], f["item_count"]) for f in res.json()] == [("Tech", 1), ("Trading", 0)]
    assert client.post("/folders", json={"name": "Tech"}, headers=AUTH).status_code == 409
    assert client.post("/folders", json={"name": " "}, headers=AUTH).status_code == 422
