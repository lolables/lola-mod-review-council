"""notify: send build events to standard output."""
import json

def load_config(text):
    return json.loads(text)


def send(event):
    line = json.dumps(event, sort_keys=True)
    print(line)
    return line
