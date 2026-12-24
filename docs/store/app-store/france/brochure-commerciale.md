---
title: "InferNode pour iPhone et iPad — brochure commerciale"
---

**InferNode** est une version 64 bits du système d'exploitation distribué
Inferno®, développé à l'origine aux Bell Labs, fournie sous forme
d'application pour iPhone et iPad (iOS 15 ou ultérieur).

C'est un environnement informatique autonome, et non un client distant. Le
système complet s'exécute sur l'appareil : une interface graphique
(Lucia), la machine virtuelle Dis, et le modèle d'espace de noms dans
lequel tout (périphériques, services, autres machines) est un fichier que
l'on peut monter et combiner.

## Ce que l'on peut faire

- **Travailler dans un vrai système d'exploitation.** Un shell, un éditeur,
  le compilateur Limbo et les outils Inferno standard, avec leur code
  source sur l'appareil pour le lire, le modifier et le recompiler.
- **Utiliser un agent transparent.** L'agent Veltro travaille au travers
  d'une interface de fichiers 9P : chaque outil qu'il peut utiliser est un
  fichier que l'on peut inspecter, restreindre ou retirer.
- **Choisir son modèle.** L'agent se connecte au service de modèle de
  langage choisi par l'utilisateur : un serveur sur son propre réseau, ou
  un fournisseur dont il saisit l'adresse et la clé. Les clés restent dans
  un trousseau chiffré sur l'appareil, verrouillable par Face ID ou
  Touch ID.
- **Monter d'autres machines.** Se connecter aux services InferNode et
  Plan 9 de son réseau ou de son VPN et les utiliser comme des fichiers
  locaux.
- **Fonctions du téléphone, à ses conditions.** Microphone, appels et
  rédaction de messages par les fenêtres du système, chacune derrière sa
  propre autorisation.

## Confidentialité

Pas de publicité, pas de mesure d'audience, pas de compte chez l'éditeur et
pas de serveur de l'éditeur. Rien ne quitte l'appareil, sauf vers les
services que l'utilisateur configure.

## Diffusion

- Distribution : Apple App Store (iPhone et iPad)
- Prix : gratuit
- Code source : https://github.com/infernode-os/infernode (licence MIT)
- Public : développeurs, opérateurs et utilisateurs techniques

*Inferno® est une marque de Vita Nuova®. InferNode est une version
indépendante, sans lien avec le titulaire de la marque.*
