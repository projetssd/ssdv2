# Ether Remix : port HTTPS direct (opt-in)

Certains clients (TV Samsung Tizen par exemple) ne passent pas par Cloudflare.
Ce mode ajoute un port HTTPS **9443**, en direct (IPv4), qui ne sert **que**
Ether Remix sur `https://direct.<domaine>:9443`. Le 80/443 et l'adresse
habituelle ne changent pas. Désactivé par défaut.

## Ce qui est exposé

- Seul le routeur Ether Remix écoute sur ce port : tout autre nom répond `404`.
- `/ether` (console et API d'administration) répond `404`. Les API clientes
  d'Ether Remix restent protégées par sa propre authentification.
- CrowdSec, limite de débit et en-têtes de sécurité actifs ; aucune IP de
  confiance (`X-Forwarded-*` du client ignorés).
- `http` et `https` sont marqués `asDefault` : un routeur sans `entryPoints`
  ne s'attache pas au port direct.
- Exception CrowdSec limitée à ce routeur et à la lecture de la bibliothèque
  (GET/HEAD), pour qu'une série d'affiches en `404` ne bannisse pas un foyer.
- Docker ouvre le port sans passer par UFW : le filtrage se fait chez
  l'hébergeur (liste de sécurité, pare-feu réseau).

## Activation

Depuis le dossier de SSDv2 (`seedbox-compose`). La recréation de Traefik coupe
brièvement **tous** les services.

```bash
export SETTINGS_SOURCE="$PWD" SETTINGS_STORAGE="$HOME/seedbox"
source profile.sh
./includes/config/scripts/generique.sh manage_account_yml etherremix.direct_https true
./includes/config/scripts/generique.sh deploy_traefik
# Si CrowdSec est installé (redémarre CrowdSec) :
ansible-playbook includes/config/playbooks/crowdsec_whitelist.yml
```

Autre sous-domaine que `direct` : clé `etherremix.direct_subdomain`.

Ensuite, à faire soi-même :

1. DNS : enregistrement `A` `direct.<domaine>` vers l'IPv4 du serveur, en
   **DNS uniquement** (gris), sans `AAAA`.
2. Vérifier en local (voir ci-dessous), puis seulement après ouvrir le port
   TCP `9443` chez l'hébergeur.
3. Dans Ether Remix : **Applications → Vue d'ensemble**, ajouter
   `https://direct.<domaine>:9443` aux URL de serveur personnalisées, puis
   relancer Plex sur l'appareil.

## Vérifications

Sur le serveur :

```bash
d=<domaine>
for u in direct.$d/identity direct.$d/ether/ traefik.$d/; do
  curl -sk -o /dev/null -w "%{http_code} $u\n" \
    --resolve "${u%%/*}:9443:127.0.0.1" "https://${u%%/*}:9443/${u#*/}"
done
# attendu : 200, 404, 404
```

Depuis la 4G : `https://direct.<domaine>:9443/identity` répond `200` avec un
certificat valide.

## Marche arrière

Fermer le port `9443` chez l'hébergeur, supprimer l'enregistrement DNS, puis :

```bash
./includes/config/scripts/generique.sh manage_account_yml etherremix.direct_https false
./includes/config/scripts/generique.sh deploy_traefik
ansible-playbook includes/config/playbooks/crowdsec_whitelist.yml
```
