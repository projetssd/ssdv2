#!/usr/bin/env bats

@test "baserow : la version de PostgreSQL suit les données existantes" {
  local task="$BATS_TEST_DIRNAME/../../includes/dockerapps/pretasks/baserow.yml"
  grep -q 'postgresql_layout.yml' "$task"
  grep -q 'postgres_mount' "$task"
  ! grep -qE "image: ['\"](postgres|pgvector[^{]*):[0-9]" "$task"
}
