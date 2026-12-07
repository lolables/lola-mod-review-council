# notes

A small note store with an HTTP API and an admin CLI, backed by SQLite.

## HTTP API

`notes serve` starts the API on `127.0.0.1:8080`.

- `GET /notes/<id>` returns `{"id", "title", "body"}`.
- `POST /notes` with `{"title", "body"}` creates a note and returns it with
  status 201. A missing or blank `title` is a 400.

Set `NOTES_DEBUG=1` to run Flask in debug mode during local development. It
is off unless set.

## CLI

```
notes [--db PATH] [--verbose] export FILE
```

`--db` defaults to `notes.db` in the current directory.

Known failures (an unwritable file, a database that does not exist) print one
line naming the fix and exit 2. Anything else prints a one-line summary and
exits 1; rerun with `--verbose` to see the traceback, and report it at
https://notes.example.invalid/issues.
