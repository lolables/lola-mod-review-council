import json

from notes.cli import main
from notes.store import Store


def test_export_writes_notes(tmp_path):
    db = tmp_path / "n.db"
    Store(str(db)).create("a", "b")
    out = tmp_path / "out.json"
    assert main(["--db", str(db), "export", str(out)]) == 0
    assert json.loads(out.read_text()) == [{"id": 1, "title": "a", "body": "b"}]


def test_export_missing_db_names_the_fix(tmp_path, capsys):
    assert main(["--db", str(tmp_path / "none.db"), "export", str(tmp_path / "o.json")]) == 2
    assert "pass --db" in capsys.readouterr().err


def test_export_unwritable_path_names_the_fix(tmp_path, capsys):
    db = tmp_path / "n.db"
    Store(str(db))
    assert main(["--db", str(db), "export", str(tmp_path / "no" / "such" / "o.json")]) == 2
    assert "choose a writable path" in capsys.readouterr().err
