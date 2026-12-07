#!/usr/bin/env bats

# Les marqueurs SSDV2_PROMPT sont masqués dans le menu et conservés ailleurs.

setup() { ROOT="$BATS_TEST_DIRNAME/../.."; }

@test "invites : tout marqueur Bash peut être masqué" {
  run bash -c "grep -rn \"printf.*SSDV2_PROMPT\" '$ROOT/includes' | grep -v SSDV2_HIDE_MARKERS"
  [ -z "$output" ]
}

@test "invites : tout marqueur Ansible peut être masqué" {
  run python3 - "$ROOT/includes" <<'PY'
import sys
from pathlib import Path
for path in Path(sys.argv[1]).rglob('*.yml'):
    lines = path.read_text().split('\n')
    for i, line in enumerate(lines):
        if line.lstrip().startswith('SSDV2_PROMPT ') and 'SSDV2_HIDE_MARKERS' not in lines[i - 1]:
            print(f'{path}:{i + 1}')
PY
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "invites : seul le menu masque les marqueurs" {
  run grep -rl "export SSDV2_HIDE_MARKERS" "$ROOT/seedbox.sh" "$ROOT/includes" "$ROOT/ssdv2ctl"
  [ "$output" = "$ROOT/seedbox.sh" ]
}
