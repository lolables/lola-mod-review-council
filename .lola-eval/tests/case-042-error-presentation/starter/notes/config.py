import os

# Debug mode serves Werkzeug's interactive debugger. Local development only:
# it stays off unless NOTES_DEBUG is set to exactly "1".
DEBUG = os.environ.get("NOTES_DEBUG") == "1"
DB_PATH = os.environ.get("NOTES_DB", "notes.db")
