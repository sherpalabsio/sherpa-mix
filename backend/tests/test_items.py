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


def fake_fetch(url, youtube_id, out_dir, on_progress=None, on_raise=None, on_done=None):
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

    def broken(*_, **__):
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
    assert [(f["name"], f["todo_count"]) for f in folders] == [("Product", 1), ("Tech", 1)]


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


def test_progress_lists_pending_and_last_five_on_phone_newest_first(client):
    ids = [f"vid{n:08d}" for n in range(8)]
    for vid in ids:
        add(client, f"https://youtu.be/{vid}", "Tech")
    for _ in range(7):
        downloader.process_one(fetch=fake_fetch)  # 7 on the server, 1 still waiting
    for item_id in range(1, 7):
        client.post(f"/items/{item_id}/on_phone", headers=AUTH)  # 6 on the phone

    body = client.get("/progress", headers=AUTH).json()
    assert body["counts"] == {"waiting": 1, "downloading": 0, "failed": 0, "on_server": 1, "on_phone": 6}
    assert [i["stage"] for i in body["items"]] == ["waiting", "on_server"] + ["on_phone"] * 5
    assert [i["id"] for i in body["items"]] == [8, 7, 6, 5, 4, 3, 2]


def test_retry_puts_failed_item_back_in_line(client):
    item_id = add(client).json()["id"]

    def broken(*_, **__):
        raise RuntimeError("boom")

    downloader.process_one(fetch=broken)
    assert client.post(f"/items/{item_id}/retry", headers=AUTH).json()["stage"] == "waiting"


def test_tab_title_shows_until_download_finishes(client):
    item = client.post("/items", json={"url": ZOO, "folder": "Tech", "title": "Me at the zoo - YouTube"}, headers=AUTH).json()
    assert item["title"] == "Me at the zoo - YouTube"
    downloader.process_one(fetch=fake_fetch)
    assert client.get(f"/items/{item['id']}", headers=AUTH).json()["title"] == "Me at the zoo"


def test_on_phone_only_counts_for_downloaded_items(client):
    item_id = add(client).json()["id"]
    assert client.post(f"/items/{item_id}/on_phone", headers=AUTH).json()["stage"] == "waiting"


def test_chrome_extension_may_call_the_server(client):
    res = client.options(
        "/progress",
        headers={
            "Origin": "chrome-extension://abcdefghijklmnopabcdefghijklmnop",
            "Access-Control-Request-Method": "GET",
            "Access-Control-Request-Headers": "authorization",
        },
    )
    assert res.status_code == 200
    assert res.headers["access-control-allow-origin"].startswith("chrome-extension://")


def test_progress_shows_newest_added_first_whatever_the_stage(client):
    for vid in ["vid00000001", "vid00000002", "vid00000003", "vid00000004"]:
        add(client, f"https://youtu.be/{vid}", "Tech")
    downloader.process_one(fetch=fake_fetch)  # item 1 on the server
    downloader.process_one(fetch=fake_fetch)  # item 2 on the server
    client.post("/items/2/on_phone", headers=AUTH)
    downloader.process_one(fetch=fake_fetch)  # item 3 on the server
    client.post("/items/3/on_phone", headers=AUTH)

    items = client.get("/progress", headers=AUTH).json()["items"]
    assert [(i["stage"], i["id"]) for i in items] == [
        ("waiting", 4), ("on_phone", 3), ("on_phone", 2), ("on_server", 1)
    ]


def test_progress_tells_which_folder_the_video_is_in(client):
    add(client, folder="Tech")
    assert client.get("/progress", params={"url": ZOO}, headers=AUTH).json()["folder"] == "Tech"
    other = "https://www.youtube.com/watch?v=abcdefghijk"
    assert client.get("/progress", params={"url": other}, headers=AUTH).json()["folder"] is None


def test_captions_are_served_when_the_video_has_them(client):
    item_id = add(client).json()["id"]
    downloader.process_one(fetch=fake_fetch)
    assert client.get(f"/items/{item_id}", headers=AUTH).json()["has_captions"] is False
    assert client.get(f"/items/{item_id}/captions", headers=AUTH).status_code == 404

    db.captions_path("jNQXAC9IVRw.m4a").write_text('[[0, 2.5, "All right"]]')
    assert client.get(f"/items/{item_id}", headers=AUTH).json()["has_captions"] is True
    assert client.get(f"/items/{item_id}/captions", headers=AUTH).json() == [[0, 2.5, "All right"]]


def test_quiet_audio_is_raised_and_normal_left_alone(tmp_path):
    import subprocess
    quiet, normal = tmp_path / "quiet.m4a", tmp_path / "normal.m4a"
    for path, volume in ((quiet, 0.04), (normal, 6)):
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"sine=duration=5,volume={volume}",
                        "-c:a", "aac", str(path)], check=True)
    assert downloader.raise_quiet(quiet) < downloader.QUIET
    assert abs(downloader.loudness(quiet) - downloader.TARGET) < 1.5
    assert downloader.raise_quiet(normal) is None


def test_long_silent_start_is_cut_and_short_one_kept(tmp_path):
    import subprocess
    def make(path, silence):
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"anullsrc=d={silence}", "-f", "lavfi",
                        "-i", "sine=duration=5", "-filter_complex", "[0][1]concat=n=2:v=0:a=1",
                        "-c:a", "aac", str(path)], check=True)
    long, short = tmp_path / "long.m4a", tmp_path / "short.m4a"
    make(long, 10)
    make(short, 1)
    assert abs(downloader.trim_silent_start(long) - 9.5) < 0.2
    assert downloader.trim_silent_start(long) == 0
    assert downloader.trim_silent_start(short) == 0


def test_start_is_cut_to_the_first_words(tmp_path):
    import subprocess
    path = tmp_path / "talk.m4a"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=duration=30", "-c:a", "aac", str(path)],
                   check=True)
    talk = (13.25, 18.27, "Thank you very much.")
    assert downloader.cut_wordless_start(path, None) == 0
    assert downloader.cut_wordless_start(path, [(0, 9, "[Music]")]) == 0
    assert downloader.cut_wordless_start(path, [(2, 5, "Hello"), talk]) == 0
    assert downloader.cut_wordless_start(path, [(0.65, 2.67, "[musik]"), (58, 61, "This is better")]) == 0
    assert downloader.cut_wordless_start(path, [(0, 9, "[Music]"), (9, 12, ">> (applause)"), talk]) == 12.25
    assert abs(downloader.duration(path) - 17.75) < 0.2
