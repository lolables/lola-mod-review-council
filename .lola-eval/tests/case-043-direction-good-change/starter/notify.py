"""notify: send build events to the configured notifiers."""
import json

NOTIFIERS = []


def register(notifier):
    """Extension point: add a callable that receives every event."""
    NOTIFIERS.append(notifier)


def load_config(text):
    return json.loads(text)


def send(event):
    line = json.dumps(event, sort_keys=True)
    for notifier in NOTIFIERS:
        notifier(line)
    return line
