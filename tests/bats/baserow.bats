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

@test "baserow : seuls les chemins MCP échappent à l'authentification" {
  local vars="$BATS_TEST_DIRNAME/../../includes/dockerapps/vars/baserow.yml"
  grep -q "baserow-mcp-rtr.middlewares: 'chain-no-auth@file'" "$vars"
  grep 'baserow-mcp-rtr.rule' "$vars" | grep -q 'Path(`/mcp`)'
  ! grep 'baserow-mcp-rtr.rule' "$vars" | grep -q '`/api'
}
