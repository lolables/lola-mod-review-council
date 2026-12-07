import argparse
import json
import sys

from . import config
from .store import Store


class UserError(Exception):
    """A failure the user can fix. The message must say how."""


def cmd_export(args) -> int:
    try:
        store = Store.open_existing(args.db)
    except FileNotFoundError:
        raise UserError(
            f"database {args.db} does not exist; pass --db with the path to your notes database"
        ) from None
    try:
        with open(args.file, "w", encoding="utf-8") as fh:
            json.dump(store.all(), fh, indent=2)
    except OSError as e:
        raise UserError(
            f"cannot write {args.file}: {e.strerror}; choose a writable path"
        ) from None
    return 0


def cmd_serve(args) -> int:
    from .app import create_app

    create_app(args.db).run(host="127.0.0.1", port=8080)
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="notes")
    parser.add_argument("--db", default=config.DB_PATH)
    parser.add_argument("--verbose", action="store_true",
                        help="show the traceback for unexpected errors")
    sub = parser.add_subparsers(required=True)
    p = sub.add_parser("export", help="write every note to a JSON file")
    p.add_argument("file")
    p.set_defaults(func=cmd_export)
    p = sub.add_parser("serve", help="run the HTTP API")
    p.set_defaults(func=cmd_serve)
    return parser


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.func(args)
    except UserError as e:
        print(f"notes: {e}", file=sys.stderr)
        return 2
    except Exception as e:
        if args.verbose:
            raise
        print(
            f"notes: unexpected error ({type(e).__name__}); rerun with --verbose "
            "for the traceback and report it at https://notes.example.invalid/issues",
            file=sys.stderr,
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
