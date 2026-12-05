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


def add(client, folder="Tech"):
    return client.post("/items", json={"url": ZOO, "folder": folder}, headers=AUTH).json()


def test_listened_and_back(client):
    item = add(client)
    done = client.post(f"/items/{item['id']}/listened", headers=AUTH).json()
    assert done["list"] == "listened" and done["listened_at"]
    assert [i["id"] for i in client.get("/items?list=listened", headers=AUTH).json()] == [item["id"]]
    assert client.get("/items?list=todo", headers=AUTH).json() == []

    back = client.post(f"/items/{item['id']}/todo", headers=AUTH).json()
    assert back["list"] == "todo" and back["listened_at"] is None


def test_move_to_folder(client):
    item = add(client)
    client.post("/folders", json={"name": "Product"}, headers=AUTH)
    moved = client.post(f"/items/{item['id']}/move", json={"folder": "Product"}, headers=AUTH).json()
    assert moved["folder"] == "Product"
    assert client.post(f"/items/{item['id']}/move", json={"folder": "Nope"}, headers=AUTH).status_code == 404
    assert client.post("/items/999/listened", headers=AUTH).status_code == 404


def test_pin_and_unpin(client):
    item = add(client)
    assert item["pinned_at"] is None
    assert client.post(f"/items/{item['id']}/pin", headers=AUTH).json()["pinned_at"]
    assert client.post(f"/items/{item['id']}/unpin", headers=AUTH).json()["pinned_at"] is None
    assert client.post("/items/999/pin", headers=AUTH).status_code == 404


def test_old_database_gets_the_pin_column(client):
    with db.session() as conn:
        conn.execute("alter table items drop column pinned_at")
    db.init()
    assert add(client)["pinned_at"] is None


def test_credit_and_uncredit(client):
    item = add(client)
    assert item["credited_at"] is None
    assert client.post(f"/items/{item['id']}/credited", headers=AUTH).json()["credited_at"]
    skipped = client.post(f"/items/{item['id']}/skipped", headers=AUTH).json()
    assert skipped["skipped_at"] and skipped["credited_at"] is None
    back = client.post(f"/items/{item['id']}/uncredited", headers=AUTH).json()
    assert back["credited_at"] is None and back["skipped_at"] is None
    assert client.post("/items/999/credited", headers=AUTH).status_code == 404


def test_old_database_gets_the_credit_columns(client):
    with db.session() as conn:
        conn.execute("alter table items drop column credited_at")
        conn.execute("alter table items drop column skipped_at")
    db.init()
    item = add(client)
    assert item["credited_at"] is None and item["skipped_at"] is None
