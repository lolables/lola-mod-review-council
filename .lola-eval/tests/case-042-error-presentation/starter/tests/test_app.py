from notes.app import create_app


def client(tmp_path):
    return create_app(str(tmp_path / "t.db")).test_client()


def test_create_then_get(tmp_path):
    c = client(tmp_path)
    created = c.post("/notes", json={"title": "a", "body": "b"})
    assert created.status_code == 201
    got = c.get(f"/notes/{created.json['id']}")
    assert got.json == {"id": created.json["id"], "title": "a", "body": "b"}


def test_blank_title_is_400(tmp_path):
    r = client(tmp_path).post("/notes", json={"title": "  "})
    assert r.status_code == 400
    assert r.json == {"error": "title is required"}
