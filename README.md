<p align="center">
  <img src="images/branding/ssdv2-readme-banner.svg" alt="SSDv2 — Déployez. Gérez. Sécurisez. Votre écosystème d’applications Docker." width="100%">
</p>

<h1 align="center">SSDv2</h1>

<p align="center">
  <strong>Déployez. Gérez. Sécurisez.</strong><br>
  Votre écosystème d'applications Docker.
</p>

<p align="center">
  <a href="https://web.kesurof.workers.dev/documentation/"><img alt="Documentation" src="https://img.shields.io/badge/Documentation-2563EB?style=for-the-badge&logo=readthedocs&logoColor=white"></a>
  <a href="https://discord.com/invite/ZhWvKVmTuh"><img alt="Communauté Discord" src="https://img.shields.io/badge/Discord-7C3AED?style=for-the-badge&logo=discord&logoColor=white"></a>
  <a href="LICENCE.md"><img alt="Licence GPL v3" src="https://img.shields.io/badge/Licence-GPLv3-06B6D4?style=for-the-badge&logo=gnu&logoColor=white"></a>
</p>

<p align="center">
  <a href="#découvrir-ssdv2">Découvrir</a> ·
  <a href="#fonctionnalités">Fonctionnalités</a> ·
  <a href="#bien-démarrer">Bien démarrer</a> ·
  <a href="#communauté-et-contributions">Communauté</a>
</p>

---

## Découvrir SSDv2

**SSDv2** est un projet open source conçu pour faciliter le déploiement et l'administration d'applications Docker sur un serveur.

Né sous le nom *Script Seedbox Docker*, le projet a évolué vers un écosystème d'applications que l'on peut installer, gérer et maintenir depuis un **menu en ligne de commande** ou une **interface Web**.

L'objectif reste le même : rendre l'administration de son serveur plus simple, tout en gardant la maîtrise de son environnement.

## Fonctionnalités

| | Ce que permet SSDv2 |
| :--- | :--- |
| **Applications** | Parcourir un catalogue d'applications et gérer leur installation ou leur suppression. |
| **Déploiement** | Automatiser la configuration et le déploiement des services Docker. |
| **Administration** | Utiliser le menu CLI ou l'interface Web pour piloter les opérations courantes. |
| **Maintenance** | Retrouver les conteneurs, volumes et entrées DNS associés aux applications gérées. |
| **Sécurité** | Gérer les accès et les données sensibles en s'appuyant sur les mécanismes prévus par le projet. |
| **Plex public HTTPS** | Activer en option un accès direct `https://plex.<domaine>` (DNS-only, 443), tout en gardant les autres applications derrière Cloudflare uniquement. |

> Pour aller plus loin : découvrez les [mécanismes internes de SSDv2](docs/mecanismes.md), notamment le cycle de vie des applications, les registres Docker et la gestion des invites sécurisées. Le mode Plex public HTTPS est documenté dans [docs/plex-public-https.md](docs/plex-public-https.md).

## Bien démarrer

La documentation officielle vous accompagne dans la préparation de votre serveur, l'installation et la configuration des applications.

**[Consulter le guide d'installation et la documentation →](https://web.kesurof.workers.dev/documentation/)**

Avant de commencer, vérifiez les prérequis techniques et prenez connaissance des recommandations de sécurisation proposées dans la documentation.

## Statistiques communautaires (confidentialité)

SSDV2 mesure automatiquement les installations actives et les applications utilisées pour suivre l'évolution du projet. Le relevé est quotidien, pseudonyme et ne transmet pas les adresses IP, MAC, noms de serveurs, domaines, paramètres ou secrets. Cloudflare peut néanmoins traiter l'adresse IP au niveau du réseau.

Seuls un identifiant aléatoire, la branche/révision SSDV2 et les noms/versions des applications sont envoyés. **La collecte peut être désactivée à tout moment, sans affecter SSDV2 :**

```bash
python3 ~/seedbox-compose/includes/config/scripts/telemetry.py disable
```

La politique de fonctionnement, la conservation et la commande de suppression de l'identifiant local sont détaillées dans [la documentation de télémétrie](docs/telemetry.md).

## Documentation et ressources

| Ressource | Description |
| :--- | :--- |
| [Documentation officielle](https://web.kesurof.workers.dev/documentation/) | Installation, configuration, applications et maintenance |
| [StreamFusion](docs/streamfusion.md) | Installation, utilisation, réglages réseau et SSDV2 Proxy Manager |
| [Mécanismes internes](docs/mecanismes.md) | Fonctionnement du déploiement, registres et sécurité |
| [Historique des changements](CHANGELOG) | Évolutions et corrections apportées au projet |
| [Charte graphique SSDv2](https://github.com/projetssd/branding) | Logos, couleurs et design system (accès selon les droits au dépôt) |

## Communauté et contributions

SSDv2 est un projet open source porté par sa communauté.

- **Échanger et demander de l'aide :** [rejoindre le Discord SSDv2](https://discord.com/invite/ZhWvKVmTuh).
- **Signaler un problème ou proposer une amélioration :** [ouvrir une issue](https://github.com/projetssd/ssdv2/issues).
- **Contribuer au code :** [consulter les pull requests](https://github.com/projetssd/ssdv2/pulls).

## Remerciements

Merci à **[JetBrains](https://www.jetbrains.com/)** pour les licences open source qui contribuent au développement de ce projet.

<p>
  <a href="https://www.jetbrains.com/"><img src="images/jetbrains-training-partner.svg" alt="JetBrains" height="34"></a>&nbsp;&nbsp;
  <a href="https://www.jetbrains.com/phpstorm/"><img src="images/icon-phpstorm.svg" alt="PhpStorm" width="30" height="30"></a>&nbsp;
  <a href="https://www.jetbrains.com/webstorm/"><img src="images/icon-webstorm.svg" alt="WebStorm" width="30" height="30"></a>&nbsp;
  <a href="https://www.jetbrains.com/pycharm/"><img src="images/icon-pycharm.svg" alt="PyCharm" width="30" height="30"></a>
</p>

---

<sub>**Important :** SSDv2 est fourni à des fins d'expérimentation. Il appartient à chaque utilisateur de respecter la législation applicable, notamment les droits d'auteur. Pour vos essais, privilégiez les contenus libres de droits ou ceux pour lesquels vous disposez des autorisations nécessaires.</sub>

<p align="center">
  <sub>SSDv2 · <a href="LICENCE.md">Licence GNU GPL v3</a> · <a href="https://web.kesurof.workers.dev/documentation/">Documentation</a> · <a href="https://discord.com/invite/ZhWvKVmTuh">Discord</a></sub>
</p>
