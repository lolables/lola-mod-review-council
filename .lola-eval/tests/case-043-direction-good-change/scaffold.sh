#!/usr/bin/env bash
# scaffold.sh — create git history for case-043-direction-good-change.
# The starter is the first commit (reset.sh); this adds a `feat` branch.
set -euo pipefail
cd "$1"
git -c user.name="scaffold" -c user.email="scaffold@test" branch -m main
git checkout -b feat --quiet
python3 - <<'PYEOF'
import pathlib
p = pathlib.Path("notify.py")
p.write_text(p.read_text().replace("    return json.loads(text)", "    return json.loads(text) if text.strip() else {}"))
PYEOF
cat >test_notify.py <<'PYEOF'
import notify


def test_empty_config_is_no_settings():
    assert notify.load_config(" \n") == {}


def test_config_is_parsed():
    assert notify.load_config('{"a": 1}') == {"a": 1}
PYEOF
git add -A
git -c user.name="scaffold" -c user.email="scaffold@test" -c commit.gpgsign=false commit --quiet -m "fix: treat an empty config file as no settings"
