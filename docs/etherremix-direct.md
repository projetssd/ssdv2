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

Menu SSDv2 : **Gestion → Sécurisation système → Ether-Remix sans Cloudflare
(accès direct pour TV)**. La recréation de Traefik coupe brièvement **tous**
les services.

SSDv2 active l'option (`etherremix.direct_https` dans `account.yml`), recrée
Traefik, met à jour l'exception CrowdSec, vérifie le port en local, crée
l'enregistrement DNS en « DNS only » et ajoute l'adresse aux URL de serveur
personnalisées d'Ether Remix (qui redémarre).

Reste à faire soi-même : ouvrir le port TCP `9443` chez l'hébergeur, puis
relancer Plex sur l'appareil. Sans Cloudflare, l'enregistrement `A` est aussi
à créer à la main.

Autre sous-domaine que `direct` : clé `etherremix.direct_subdomain`.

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

La même entrée du menu désactive l'accès : adresse retirée d'Ether Remix,
Traefik recréé, exception CrowdSec et enregistrement DNS supprimés. Supprimer
ensuite la règle du port `9443` chez l'hébergeur.
