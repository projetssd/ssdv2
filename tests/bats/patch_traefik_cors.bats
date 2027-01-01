#!/usr/bin/env bats

# Prévols CORS : Traefik les transmet aux applications au lieu d'y répondre.

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export SETTINGS_STORAGE="$HOME/seedbox"
  REPO="$BATS_TEST_DIRNAME/../.."
  PATCH="$REPO/patches/20270101_traefik_cors_prevols"
  TEMPLATE="$REPO/includes/dockerapps/templates/traefik/middlewares.toml.j2"
  RULES="$SETTINGS_STORAGE/docker/traefik/rules/middlewares.toml"
  NEUF="$BATS_TEST_TMPDIR/neuf"
  mkdir -p "$(dirname "$RULES")"
  # Commentaires retirés : le patch ne les ajoute pas aux fichiers existants.
  grep -v '^ *#' "$TEMPLATE" >"$NEUF"
}

# Fichier d'un serveur existant : modèle actuel, avec les lignes CORS d'origine.
ancien() {
  sed '/^  \[http\.middlewares\.middlewares-secure-headers\.headers\]$/a\    accessControlAllowMethods = ["GET", "OPTIONS", "PUT"]\n    accessControlMaxAge = 100' "$NEUF" >"$RULES"
  [ "$(grep -c accessControl "$RULES")" -eq 2 ]
}

@test "installation neuve : le modèle ne contient aucune option CORS" {
  run grep -E '^ *accessControl' "$TEMPLATE"
  [ "$status" -eq 1 ]
}

@test "serveur existant : même résultat que le modèle, droits conservés, idempotent" {
  ancien
  chmod 640 "$RULES"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  cmp "$RULES" "$NEUF"
  [ "$(stat -c %a "$RULES")" = 640 ]
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  cmp "$RULES" "$NEUF"
}

@test "lien symbolique conservé" {
  ancien
  mv "$RULES" "$HOME/reel.toml"
  ln -s "$HOME/reel.toml" "$RULES"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ -L "$RULES" ]
  cmp "$HOME/reel.toml" "$NEUF"
}

@test "réglages CORS personnalisés : fichier inchangé" {
  ancien
  sed -i 's/^    accessControlMaxAge = 100$/&\n    accessControlAllowOriginList = ["https:\/\/exemple.fr"]/' "$RULES"
  cp "$RULES" "$BATS_TEST_TMPDIR/ref"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [[ "$output" == *"personnalisés conservés"* ]]
  cmp "$RULES" "$BATS_TEST_TMPDIR/ref"
}

@test "les options CORS d'un autre middleware ne sont pas touchées" {
  ancien
  autre='[http.middlewares.perso.headers]
    accessControlAllowMethods = ["GET", "OPTIONS", "PUT"]
    accessControlMaxAge = 100'
  printf '%s\n' "$autre" >>"$RULES"
  printf '%s\n' "$autre" >>"$NEUF"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  cmp "$RULES" "$NEUF"
}

@test "Traefik non installé : rien à faire" {
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ ! -e "$RULES" ]
}
