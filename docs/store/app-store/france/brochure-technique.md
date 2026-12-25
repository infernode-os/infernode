---
title: "InferNode pour iOS et iPadOS — brochure technique (fonctions cryptographiques)"
---

Version 0.12.1. Référence App Store : identifiant Apple 6836710611, paquet os.infernode.ios.

## B.2.2 Description générale

InferNode est une version 64 bits du système d'exploitation distribué
Inferno (issu des Bell Labs), fournie sous forme d'application pour iPhone
et iPad. Le système complet s'exécute sur l'appareil : interface graphique
(Lucia), machine virtuelle Dis, compilateur Limbo, outils Inferno standard
et modèle d'espace de noms dans lequel chaque ressource (périphériques,
services, autres machines) est un fichier que l'on peut monter (protocole
9P). Un agent d'intelligence artificielle (Veltro) travaille au travers de
cette interface de fichiers ; l'utilisateur choisit lui-même le service de
modèle de langage auquel il se connecte.

L'application est gratuite, sans compte, sans publicité ni serveur de
l'éditeur. Son code source complet est publié sous licence libre (MIT) à
l'adresse https://github.com/infernode-os/infernode.

Public visé : développeurs et opérateurs de systèmes.

## B.2.3 Catégorie de fonction principale

Informatique (système d'exploitation et environnement de développement).

## B.3.1 Description des fonctionnalités cryptographiques

InferNode contient sa propre bibliothèque cryptographique (libsec, et le
module Keyring de la machine virtuelle), en plus des services
cryptographiques d'iOS. Elle sert à :

1. **Connexions TLS** (TLS 1.2 et TLS 1.3, y compris TLS-PSK) vers les
   services que l'utilisateur configure, notamment les fournisseurs de
   modèles de langage (HTTPS). Échange de clés hybride post-quantique
   (X25519 + ML-KEM-768, P-384 + ML-KEM-1024) proposé par défaut.
2. **Authentification et chiffrement 9P** entre machines InferNode et
   Plan 9 : protocole d'authentification par mot de passe dp9ik (échange
   SPAKE2-EE sur la courbe Ed448), protocole d'authentification Inferno
   (certificats et échange Diffie-Hellman signés), puis canal protégé
   (périphérique ssl : AES-256-GCM, ou HMAC-SHA-384 seul).
3. **Trousseau (keyring)** : conservation chiffrée, sur l'appareil, des
   clés et secrets de l'utilisateur (clés d'API notamment), qui peut être
   verrouillée par Face ID ou Touch ID.
4. **Signatures** : création et vérification de signatures (certificats
   Inferno, certificats X.509 en TLS, signatures post-quantiques ML-DSA et
   SLH-DSA), et signature de transactions sur la courbe secp256k1 par la
   bibliothèque ethcrypto.
5. **Intégrité** : fonctions de hachage et codes d'authentification de
   message.

Tous les algorithmes sont des algorithmes publiés et normalisés (NIST,
IETF, ISO) ; aucun algorithme propriétaire. L'utilisateur ne peut pas
modifier les fonctions cryptographiques de l'application distribuée par
l'App Store (binaire signé par Apple), même si le code source est public.

## B.3.2 Fonctions cryptographiques

- [x] Authentification
- [x] Intégrité
- [x] Confidentialité
- [x] Signature

## B.3.3 Protocoles sécurisés utilisés

- [ ] IPsec
- [ ] SSH
- [x] SSL/TLS (TLS 1.2, TLS 1.3, TLS-PSK)
- [ ] Protocoles liés à la VoIP (SIP/RTP)
- [x] Autre : authentification 9P (p9any, dp9ik) ; protocole
  d'authentification d'Inferno (keyring) ; canal ssl d'Inferno
  (AES-256-GCM / HMAC-SHA-384)

## B.3.4 Algorithmes et longueurs de clé maximales

| Algorithme | Mode | Taille de clé associée (maximale) | Fonction |
|---|---|---|---|
| AES | GCM, CBC | 256 bits | Confidentialité, intégrité (GCM) : TLS, canal ssl, trousseau |
| ChaCha20-Poly1305 | AEAD | 256 bits | Confidentialité, intégrité : TLS 1.3, TLS-PSK |
| RC4 | Flot | 2048 bits | Confidentialité : interface Keyring héritée d'Inferno (pas employée par TLS) |
| RSA | Chiffrement PKCS#1 ; signature PKCS#1 v1.5 et PSS | Génération limitée à 65 536 bits (clés usuelles de 2048 à 8192 bits) | Échange de clés (TLS 1.2), signature, authentification |
| Diffie-Hellman (corps fini) | — | Génération limitée à 65 536 bits | Échange de clés : authentification Inferno |
| ElGamal | Signature | Génération limitée à 65 536 bits | Signature, authentification Inferno |
| DSA | Signature | Génération limitée à 65 536 bits | Signature |
| ECDH / ECDSA, P-256 et P-384 | — | 384 bits | Échange de clés, signature : TLS |
| X25519 | ECDH | 255 bits | Échange de clés : TLS |
| Ed25519 | EdDSA | 255 bits | Signature : trousseau |
| SPAKE2-EE sur Ed448 (dp9ik) | Échange de clé authentifié par mot de passe | 448 bits | Authentification, échange de clés : 9P |
| secp256k1 | ECDSA | 256 bits | Signature de transactions (ethcrypto) |
| ML-KEM-768, ML-KEM-1024 (FIPS 203) | KEM, hybride avec X25519 / P-384 | Niveaux NIST 3 et 5 | Échange de clés : TLS 1.3 |
| ML-DSA-65, ML-DSA-87 (FIPS 204) | Signature | Niveaux NIST 3 et 5 | Signature |
| SLH-DSA-SHAKE-192s, -256s (FIPS 205) | Signature | Niveaux NIST 3 et 5 | Signature |
| SHA-1, SHA-2 (256, 384, 512), SHA-3 / SHAKE, MD5 | Hachage | — | Intégrité |
| HMAC (SHA-256, SHA-384), Poly1305, GHASH | MAC | 256 bits | Intégrité |
| HKDF, HMAC-DRBG | Dérivation de clés, aléa | — | Gestion de clés |


---

