import json
import sqlite3

import pytest

from app import claude, claude_tools, db
from tests.test_notes import AUTH, add_item, client, note  # noqa: F401


def says(text, replace=False, sure=True):
    return lambda prompt: {"answer": {"answer": text, "replace": replace, "sure": sure},
                           "input_tokens": 10, "output_tokens": 5, "cost_usd": 0.01}


def add(client, text):
    item = add_item(client)
    client.post("/notes", json=note(item["id"], text=text), headers=AUTH)


def get(client):
    return client.get("/notes", headers=AUTH).json()[0]


def reply(client, id, text):
    return client.post("/notes/n1/replies", json={"id": id, "text": text}, headers=AUTH)


def test_plain_notes_and_replies_are_left_alone(client):
    add(client, "Look this up")
    assert not claude.answer_one(says("x"))
    reply(client, "r1", "still my own")
    assert not claude.answer_one(says("x"))
    reply(client, "r2", "claude: what is this?")
    assert claude.answer_one(says("A thing."))


def test_answer_starts_a_thread_and_replies_get_answers(client):
    add(client, "Claude: which book?")
    assert get(client)["claude"] == "waiting"
    assert claude.answer_one(says("Dune."))
    assert not claude.answer_one(says("again"))
    assert get(client)["claude"] is None
    reply(client, "r1", "who wrote it?")
    reply(client, "r1", "who wrote it?")
    prompts = []
    assert claude.answer_one(lambda p: prompts.append(p) or says("Frank Herbert.")(p))
    assert "Claude: Dune." in prompts[0] and prompts[0].endswith("Answer this: who wrote it?")
    assert [(r["author"], r["text"]) for r in get(client)["replies"]] == [
        ("claude", "Dune."), ("me", "who wrote it?"), ("claude", "Frank Herbert.")]


def test_replace_when_sure(client):
    add(client, "Claude: find the book, replace")
    claude.answer_one(says("Dune, Frank Herbert", replace=True))
    n = get(client)
    assert (n["text"], n["original_text"], n["replies"]) == ("Dune, Frank Herbert", "Claude: find the book, replace", [])
    assert not claude.answer_one(says("x"))


@pytest.mark.parametrize("text, replace, sure", [
    ("Claude: find the book, replace", True, False),
    ("Claude: find the book", True, True),
])
def test_no_replace_when_unsure_or_not_asked(client, text, replace, sure):
    add(client, text)
    claude.answer_one(says("Maybe Dune.", replace=replace, sure=sure))
    assert get(client)["text"] == text
    assert get(client)["replies"][0]["text"] == "Maybe Dune."


def test_replace_from_the_thread(client):
    add(client, "Claude: which book?")
    claude.answer_one(says("Dune."))
    reply(client, "r1", "ok replace it")
    claude.answer_one(says("Dune, Frank Herbert", replace=True))
    assert get(client)["text"] == "Dune, Frank Herbert"
    assert get(client)["replies"][-1]["text"] == "Replaced."
    assert not claude.answer_one(says("x"))


def test_note_changed_while_thinking_is_asked_again(client):
    add(client, "Claude: which book?")

    def edit(prompt):
        client.post("/notes/n1", json={"at_seconds": 1, "text": "Claude: which film?"}, headers=AUTH)
        return says("Dune.")(prompt)

    claude.answer_one(edit)
    assert get(client)["replies"] == []
    assert claude.answer_one(says("Alien."))
    assert get(client)["replies"][0]["text"] == "Alien."


def test_failures_stop_after_three_tries_and_can_be_retried(client):
    add(client, "Claude: which book?")
    for _ in range(3):
        assert claude.answer_one(lambda p: {"error": "broken"})
        assert not claude.answer_one(says("too soon"))
        with db.session() as conn:
            conn.execute("update notes set claude_retry_at = null")
    assert (get(client)["claude"], get(client)["claude_error"]) == ("failed", "broken")
    assert not claude.answer_one(says("x"))
    assert client.post("/notes/n1/retry", headers=AUTH).json()["claude"] == "waiting"
    assert claude.answer_one(says("Dune."))


def test_usage_survives_deleting_the_note(client):
    add(client, "Claude: which book?")
    claude.answer_one(says("Dune."))
    client.delete("/notes/n1", headers=AUTH)
    usage = client.get("/claude/usage", headers=AUTH).json()
    assert usage["cost_usd"] == 0.01 and usage["months"] == [usage["month"]]
    call = usage["videos"][0]["calls"][0]
    assert (call["question"], call["tokens"]) == ("which book?", 15)
    assert client.get("/claude/usage").status_code == 401


def test_reads_claude_output():
    result = {"type": "result", "structured_output": {"answer": "Dune", "replace": False, "sure": True},
              "total_cost_usd": 0.2, "modelUsage": {"a": {"inputTokens": 1, "outputTokens": 2}, "b": {"inputTokens": 3}}}
    got = claude.read_output("noise\n" + json.dumps(result))
    assert (got["input_tokens"], got["output_tokens"], got["cost_usd"]) == (4, 2, 0.2)
    limit = {"type": "rate_limit_event", "rate_limit_info": {"status": "rejected"}}
    assert claude.read_output(json.dumps(limit))["limit"]
    assert claude.read_output("", "not logged in")["error"] == "not logged in"


def test_tools_read_but_never_write(client):
    item = add_item(client)
    with db.session() as conn:
        conn.execute("update items set file_name = 'a.m4a'")
    db.captions_path("a.m4a").write_text(json.dumps([[0, 5, "early"], [100, 105, "Dune"], [300, 305, "late"]]))
    assert claude_tools.transcript(item["id"], 90, 200) == "100 Dune"
    assert "jNQXAC9IVRw" in claude_tools.sql("select youtube_id from items")
    with pytest.raises(sqlite3.OperationalError):
        claude_tools.sql("delete from items")


def test_usage_per_video_and_month(client):
    item = add_item(client)["id"]
    with db.session() as conn:
        for item_id, cost, at in [(item, 0.02, "2026-11-30 23:00"), (item, 0.03, "2026-12-01 01:00"),
                                  (item, 0.01, "2026-12-02 01:00"), (999, 0.09, "2026-12-03 01:00")]:
            conn.execute("insert into claude_calls (note_id, item_id, question, model, cost_usd, created_at)"
                         " values ('n', ?, 'q', 'm', ?, ?)", (item_id, cost, at))
    usage = client.get("/claude/usage", headers=AUTH).json()
    assert (usage["month"], usage["months"]) == ("2026-12", ["2026-12", "2026-11"])
    assert [(v["item_id"], round(v["cost_usd"], 2), len(v["calls"])) for v in usage["videos"]] == [(999, 0.09, 1), (item, 0.04, 2)]
    assert usage["videos"][0]["title"] is None
    old = client.get("/claude/usage?month=2026-11", headers=AUTH).json()
    assert round(old["cost_usd"], 2) == 0.02


def test_usage_when_nothing_was_asked(client):
    assert client.get("/claude/usage", headers=AUTH).json() == {"month": None, "months": [], "cost_usd": 0, "videos": []}
    assert "Claude usage" in client.get("/claude").text
