#!/bin/bash

source "${SETTINGS_SOURCE}/includes/functions.sh"
# shellcheck source=${BASEDIR}/includes/variables.sh
source "${SETTINGS_SOURCE}/includes/variables.sh"

#########################################################################
# Title:         Retrieve Plex Token                                    #
# Author(s):     Werner Beroux (https://github.com/wernight)            #
# URL:           https://github.com/wernight/docker-plex-media-server   #
# Description:   Prompts for Plex login and stores the Plex token.      #
#########################################################################
#                           MIT License                                 #
#########################################################################


[ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || >&2 printf 'SSDV2_PROMPT %s\n' '{"id": "plex.login", "label": "Login Plex", "kind": "text", "secret": false}'
>&2 echo "$(gettext "Votre login Plex (e-mail or username) : ")"
IFS= read -r PLEX_LOGIN


[ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || >&2 printf 'SSDV2_PROMPT %s\n' '{"id": "plex.password", "label": "Mot de passe Plex", "kind": "secret", "secret": true}'
>&2 echo "$(gettext "Votre password Plex : ")"
IFS= read -rs PLEX_PASSWORD
>&2 echo


[ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || >&2 printf 'SSDV2_PROMPT %s\n' '{"id": "plex.verification_code", "label": "Code de double authentification Plex (vide si désactivée)", "kind": "secret", "secret": true}'
>&2 echo "$(gettext "Code de double authentification Plex (Entrée si désactivée) : ")"
read -rs PLEX_CODE
>&2 echo


if [ -z "$PLEX_LOGIN" ] || [ -z "$PLEX_PASSWORD" ]; then
    >&2 echo "$(gettext "Saisie vide : connexion à Plex abandonnée.")"
    exit 3
fi

>&2 echo 'Connexion à plex.tv en cours...'

PLEX_SIGN_IN=$(mktemp "${TMPDIR:-/tmp}/plex_sign_in.XXXXXX")
chmod 600 "$PLEX_SIGN_IN"
trap 'rm -f "$PLEX_SIGN_IN"' EXIT

# Le formulaire passe par l'entrée standard : le mot de passe reste invisible dans `ps`.
PLEX_LOGIN="$PLEX_LOGIN" PLEX_PASSWORD="$PLEX_PASSWORD" PLEX_CODE="$PLEX_CODE" python3 -c '
import os, urllib.parse
data = {"login": os.environ["PLEX_LOGIN"], "password": os.environ["PLEX_PASSWORD"]}
code = os.environ["PLEX_CODE"].strip()
if code:
    data["verificationCode"] = code
print(urllib.parse.urlencode(data), end="")
' | curl -q -sS --max-time 30 -X POST 'https://plex.tv/api/v2/users/signin' \
    -H 'Accept: application/json' \
    -H 'X-Plex-Product: Plex Media Server' \
    -H "X-Plex-Client-Identifier: $(plex_client_id)" \
    --data-binary @- >"$PLEX_SIGN_IN" || {
    >&2 echo "$(gettext "plex.tv est injoignable, réessayez plus tard.")"
    exit 1
}

X_PLEX_TOKEN=$(python3 -c '
import json, sys
try:
    print(json.load(open(sys.argv[1])).get("authToken") or "")
except (ValueError, AttributeError, OSError):
    pass
' "$PLEX_SIGN_IN")

if [ -z "$X_PLEX_TOKEN" ]; then
    # Seuls les messages d'erreur sont affichés, jamais la réponse complète.
    >&2 python3 -c '
import json, sys
try:
    for error in json.load(open(sys.argv[1])).get("errors", []):
        print("plex.tv :", error.get("message", ""))
except (ValueError, AttributeError, OSError):
    pass
' "$PLEX_SIGN_IN"
    >&2 echo "$(gettext "Connexion refusée par plex.tv. Vérifiez vos accès sur https://app.plex.tv et, si elle est activée, le code de double authentification.")"
    exit 1
fi

# Enregistrement seulement après une connexion réussie.
# Le mot de passe n'est pas conservé : seul le jeton est utilisé ensuite.
{ manage_account_yml plex.ident "$PLEX_LOGIN" &&
    manage_account_yml plex.token "$X_PLEX_TOKEN"; } >/dev/null || {
    >&2 echo "Enregistrement du compte Plex impossible."
    exit 1
}
