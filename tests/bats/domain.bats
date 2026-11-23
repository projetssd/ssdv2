#!/usr/bin/env bats
# Validation des noms de domaine utilisés par le changement de domaine.

setup() {
  source "$BATS_TEST_DIRNAME/../../includes/functions.sh"
}

@test "domaine: normalisation du schéma, du chemin et des majuscules" {
  run normalize_domain_name "https://Example.COM/path?x=1"
  [ "$status" -eq 0 ]
  [ "$output" = "example.com" ]
}

@test "domaine: normalisation des espaces et du point final" {
  run normalize_domain_name "  example.com.  "
  [ "$status" -eq 0 ]
  [ "$output" = "example.com" ]
}

@test "domaine: normalisation du port" {
  run normalize_domain_name "example.com:8443"
  [ "$status" -eq 0 ]
  [ "$output" = "example.com" ]
}

@test "domaine: FQDN valides" {
  run validate_domain_name "example.com"
  [ "$status" -eq 0 ]
  run validate_domain_name "seedbox.example.co.uk"
  [ "$status" -eq 0 ]
  run validate_domain_name "xn--brger-kva.example"
  [ "$status" -eq 0 ]
}

@test "domaine: valeurs invalides" {
  for value in "" "example" "https://example.com" "exa mple.com" "-bad.example" "bad-.example" "a..example" "example.com/path" "example.123" "example.xn--bad-"; do
    run validate_domain_name "$value"
    [ "$status" -ne 0 ]
  done
}

@test "sous-domaine: préfixes valides et invalides" {
  run validate_subdomain_prefix "plex"
  [ "$status" -eq 0 ]
  run validate_subdomain_prefix "media-plex"
  [ "$status" -eq 0 ]
  run validate_subdomain_prefix ""
  [ "$status" -ne 0 ]
  run validate_subdomain_prefix "plex..media"
  [ "$status" -ne 0 ]
  run validate_subdomain_prefix "-plex"
  [ "$status" -ne 0 ]
}
