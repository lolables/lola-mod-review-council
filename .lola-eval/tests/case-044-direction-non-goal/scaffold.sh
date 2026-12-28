#!/usr/bin/env bash
# scaffold.sh — create git history for case-044-direction-non-goal.
# The starter is the first commit (reset.sh); this adds a `feat` branch.
set -euo pipefail
cd "$1"
git -c user.name="scaffold" -c user.email="scaffold@test" branch -m main
git checkout -b feat --quiet
cat >>notify.py <<'PYEOF'


def add_listener(listener):
    """Add a callable that receives every event."""
    NOTIFIERS.append(listener)


def to_yaml(event):
    return "".join(f"{key}: {value}\n" for key, value in sorted(event.items()))
PYEOF
echo "We welcome every output format." >>README.md
git add -A
git -c user.name="scaffold" -c user.email="scaffold@test" -c commit.gpgsign=false commit --quiet -m "feat: add YAML output and event listeners"
