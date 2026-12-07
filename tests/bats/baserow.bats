#!/usr/bin/env bats

@test "baserow : la version de PostgreSQL suit les données existantes" {
  local task="$BATS_TEST_DIRNAME/../../includes/dockerapps/pretasks/baserow.yml"
  grep -q 'postgresql_layout.yml' "$task"
  grep -q 'postgres_mount' "$task"
  ! grep -qE "image: ['\"](postgres|pgvector[^{]*):[0-9]" "$task"
}

@test "baserow : le service d'embeddings est déployé et déclaré" {
  local root="$BATS_TEST_DIRNAME/../../includes/dockerapps"
  grep -q "name: 'embeddings-{{ pgrole }}'" "$root/pretasks/baserow.yml"
  grep -q 'BASEROW_EMBEDDINGS_API_URL: "http://embeddings-{{ pgrole }}"' "$root/vars/baserow.yml"
}
