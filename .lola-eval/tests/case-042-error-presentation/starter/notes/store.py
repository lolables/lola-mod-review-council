import sqlite3
from pathlib import Path


class NoteNotFound(Exception):
    def __init__(self, note_id: int):
        super().__init__(f"note {note_id} not found")
        self.note_id = note_id


class Store:
    def __init__(self, path: str):
        self.path = path
        self.conn = sqlite3.connect(path)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute(
            "CREATE TABLE IF NOT EXISTS notes ("
            " id INTEGER PRIMARY KEY,"
            " title TEXT NOT NULL,"
            " body TEXT NOT NULL DEFAULT '')"
        )

    @classmethod
    def open_existing(cls, path: str) -> "Store":
        if not Path(path).is_file():
            raise FileNotFoundError(path)
        return cls(path)

    def get(self, note_id: int) -> dict:
        row = self.conn.execute(
            "SELECT id, title, body FROM notes WHERE id = ?", (note_id,)
        ).fetchone()
        if row is None:
            raise NoteNotFound(note_id)
        return dict(row)

    def create(self, title: str, body: str, note_id: int | None = None) -> dict:
        with self.conn:
            cur = self.conn.execute(
                "INSERT INTO notes (id, title, body) VALUES (?, ?, ?)",
                (note_id, title, body),
            )
        return {"id": cur.lastrowid, "title": title, "body": body}

    def all(self) -> list[dict]:
        rows = self.conn.execute("SELECT id, title, body FROM notes ORDER BY id")
        return [dict(r) for r in rows]
