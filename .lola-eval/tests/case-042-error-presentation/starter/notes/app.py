from flask import Flask, jsonify, request

from . import config
from .store import Store


def create_app(db_path: str = config.DB_PATH) -> Flask:
    app = Flask(__name__)
    app.config["DEBUG"] = config.DEBUG
    store = Store(db_path)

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
