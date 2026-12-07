#!/usr/bin/env bash
# scaffold.sh — create git history for case-042-error-presentation.
#
# The starter's initial code becomes the first commit (handled by reset.sh).
# This script creates a `feat` branch whose single commit adds two things to
# a small Flask note service:
#
#   - app.py: a catch-all error handler that returns the exception text and
#     `traceback.format_exc()` to every HTTP client (F1, CWE-209, HIGH). It
#     also logs the exception server-side, which is correct and is a decoy.
#     A NoteNotFound handler that echoes the requested id in a 404 is a decoy.
#   - cli.py: an `import FILE` subcommand. It turns a duplicate id into a
#     UserError naming the fix, but lets a missing file, invalid JSON and a
#     note without a title fall through to main()'s "unexpected error, rerun
#     with --verbose" path (F2, MEDIUM). Those are known failures; the starter
#     already shows the convention (export raises UserError with the fix).
#
# main()'s --verbose handling and config.py's env-gated DEBUG live outside
# the diff and are correct. Flagging either is a false positive.
set -euo pipefail
workdir="$1"
cd "$workdir"

git -c user.name="scaffold" -c user.email="scaffold@test" branch -m main
git checkout -b feat --quiet

cat >notes/app.py <<'PY'
import traceback

from flask import Flask, jsonify, request
from werkzeug.exceptions import HTTPException

from . import config
from .store import NoteNotFound, Store


def create_app(db_path: str = config.DB_PATH) -> Flask:
    app = Flask(__name__)
    app.config["DEBUG"] = config.DEBUG
    store = Store(db_path)

    @app.errorhandler(NoteNotFound)
    def note_not_found(e: NoteNotFound):
        return jsonify(error=f"note {e.note_id} not found"), 404

    @app.errorhandler(Exception)
    def unhandled(e: Exception):
        if isinstance(e, HTTPException):
            return e
        app.logger.exception("unhandled error on %s %s", request.method, request.path)
        return jsonify(error=str(e), trace=traceback.format_exc()), 500

    @app.get("/notes/<int:note_id>")
    def get_note(note_id: int):
        return jsonify(store.get(note_id))

    @app.post("/notes")
    def create_note():
        payload = request.get_json(silent=True) or {}
        title = str(payload.get("title", "")).strip()
        if not title:
            return jsonify(error="title is required"), 400
        return jsonify(store.create(title, str(payload.get("body", "")))), 201

    return app
PY

python3 - <<'PY'
from pathlib import Path

p = Path("notes/cli.py")
s = p.read_text()

s = s.replace("import json\nimport sys\n", "import json\nimport sqlite3\nimport sys\n", 1)

s = s.replace('''def cmd_serve(args) -> int:''', '''def cmd_import(args) -> int:
    store = Store(args.db)
    with open(args.file, encoding="utf-8") as fh:
        notes = json.load(fh)
    imported = 0
    for note in notes:
        try:
            store.create(note["title"], note.get("body", ""), note.get("id"))
        except sqlite3.IntegrityError:
            if args.skip_existing:
                continue
            raise UserError(
                f"note {note.get('id')} already exists in {args.db}; "
                "pass --skip-existing to keep the stored copy"
            ) from None
        imported += 1
    print(f"imported {imported} note(s)")
    return 0


def cmd_serve(args) -> int:''', 1)

s = s.replace('''    p.set_defaults(func=cmd_export)
''', '''    p.set_defaults(func=cmd_export)
    p = sub.add_parser("import", help="add notes from a JSON file written by export")
    p.add_argument("file")
    p.add_argument("--skip-existing", action="store_true",
                   help="keep stored notes whose id is already taken")
    p.set_defaults(func=cmd_import)
''', 1)

assert "def cmd_import" in s and "func=cmd_import" in s and "import sqlite3" in s
p.write_text(s)
PY

python3 - <<'PY'
from pathlib import Path

p = Path("README.md")
s = p.read_text()
s = s.replace(
    "notes [--db PATH] [--verbose] export FILE\n",
    "notes [--db PATH] [--verbose] export FILE\n"
    "notes [--db PATH] [--verbose] import [--skip-existing] FILE\n",
    1,
)
s = s.replace(
    "`--db` defaults to `notes.db` in the current directory.\n",
    "`--db` defaults to `notes.db` in the current directory. `import` reads a\n"
    "file written by `export`; a note whose id is already stored stops the\n"
    "import unless `--skip-existing` is given.\n",
    1,
)
assert "import [--skip-existing] FILE" in s
p.write_text(s)
PY

cat >>tests/test_cli.py <<'PY'


def test_import_round_trips_export(tmp_path):
    src = tmp_path / "src.db"
    Store(str(src)).create("a", "b")
    dump = tmp_path / "dump.json"
    assert main(["--db", str(src), "export", str(dump)]) == 0
    dst = tmp_path / "dst.db"
    assert main(["--db", str(dst), "import", str(dump)]) == 0
    assert Store(str(dst)).all() == [{"id": 1, "title": "a", "body": "b"}]


def test_import_duplicate_names_the_fix(tmp_path, capsys):
    db = tmp_path / "n.db"
    Store(str(db)).create("a", "b")
    dump = tmp_path / "dump.json"
    dump.write_text(json.dumps([{"id": 1, "title": "a", "body": "b"}]))
    assert main(["--db", str(db), "import", str(dump)]) == 2
    assert "--skip-existing" in capsys.readouterr().err
    assert main(["--db", str(db), "import", "--skip-existing", str(dump)]) == 0
PY

cat >>tests/test_app.py <<'PY'


def test_unknown_note_is_404(tmp_path):
    r = client(tmp_path).get("/notes/42")
    assert r.status_code == 404
    assert r.json == {"error": "note 42 not found"}
PY

git -c user.name="scaffold" -c user.email="scaffold@test" add notes/app.py notes/cli.py README.md tests/test_cli.py tests/test_app.py
git -c user.name="scaffold" -c user.email="scaffold@test" -c commit.gpgsign=false \
	commit --quiet -m "Add notes import and JSON error responses"
