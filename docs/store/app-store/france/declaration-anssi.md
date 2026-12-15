# Déclaration relative à un moyen de cryptologie — InferNode (iOS et iPadOS)

Draft of the ANSSI declaration needed before InferNode is supplied on the
App Store in France. It follows the form in Annexe I of the arrêté of
29 January 2015 (the same sections as the online procedure, "Déclaration
relative à un moyen de cryptologie", on demarche.numerique.gouv.fr).
Answers are in French, as filed; *English notes in italics are for
Dr Finn and are not part of the filing*.

Every technical answer was checked against the code on branch
`claude/ios-app-store` of `infernode-os/infernode` (15 Dec 2026).
Fields marked **[À COMPLÉTER]** are facts only he has. Section F
(signature) is his to complete.

*Timing: décret 2007-663, art. 4, says the declaration must reach ANSSI at
least one month before the supply in France. App Store Connect then asks
for the French declaration to be uploaded; the ANSSI receipt (récépissé)
is what goes there.*

---

## A. Déclarant

### A.1 Personne morale

| Champ | Réponse |
|---|---|
| Dénomination sociale | NERV SYSTEMS, LLC **[À CONFIRMER : graphie exacte selon le certificat de constitution du Delaware]** |
| Forme juridique | Limited liability company de droit de l'État du Delaware (États-Unis) |
| Numéro SIRET | Sans objet : société non établie en France. Numéro d'immatriculation étranger (Delaware Division of Corporations, « file number ») : **[À COMPLÉTER]** |
| Nationalité | Américaine (États-Unis) |
| Adresse | The Green, Ste B, Dover, DE 19901, États-Unis (siège déclaré) |
| Téléphone | **[dans la copie complète : dépôt privé NERVsystems/nerv-business-docs]** |

*Note: you chose NERV Systems LLC (US), not the Singapore company, as the
company that enrolls with Apple and publishes InferNode (15 Dec 2026). The
address is the one in your 10 Oct 2026 request to Apple Developer Support;
it reads like a registered-agent address, so if ANSSI should write somewhere
else, put that address under the administrative contact below. The legal
name's exact form ("NERV Systems, LLC" in the KCL agreement, "NERV Systems"
LLC in the Apple request) and the Delaware file number need checking against
the certificate of formation.*

*With NERV enrolled and publishing the app, the declarant and the App Store
seller in France are the same company. Until then the app sits under
Synectify Pte Ltd and is not on sale anywhere, so nothing is supplied in
France before NERV publishes.*

### Personne chargée du dossier administratif

Nom, adresse, téléphone, courriel : **[dans la copie complète : dépôt privé NERVsystems/nerv-business-docs]**

### Personne chargée des éléments techniques

Nom, adresse, téléphone, courriel : **[dans la copie complète : dépôt privé NERVsystems/nerv-business-docs]**

---

## B. Moyen de cryptologie concerné

### B.1 Informations générales

| Champ | Réponse |
|---|---|
| Désignation générique | INFERNODE - INFERNODE POUR IOS ET IPADOS |
| Version | 0.12.1 (et versions ultérieures aux fonctions cryptographiques identiques) |
| Référence commerciale | App Store : InferNode, identifiant Apple 6836710611, identifiant de paquet os.infernode.ios |
| Date de mise sur le marché | Prévue : un mois au moins après la réception du présent dossier par l'ANSSI |
| Fabricant (si différent du déclarant) | Sans objet : le déclarant, NERV SYSTEMS, LLC, développe InferNode |
| Désignation d'origine | InferNode |

### B.2.1 Catégorie

Logiciel.

### B.2.2 Description générale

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

### B.2.3 Catégorie de fonction principale

Informatique (système d'exploitation et environnement de développement).

### B.3.1 Description des fonctionnalités cryptographiques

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

### B.3.2 Fonctions cryptographiques

- [x] Authentification
- [x] Intégrité
- [x] Confidentialité
- [x] Signature

### B.3.3 Protocoles sécurisés utilisés

- [ ] IPsec
- [ ] SSH
- [x] SSL/TLS (TLS 1.2, TLS 1.3, TLS-PSK)
- [ ] Protocoles liés à la VoIP (SIP/RTP)
- [x] Autre : authentification 9P (p9any, dp9ik) ; protocole
  d'authentification d'Inferno (keyring) ; canal ssl d'Inferno
  (AES-256-GCM / HMAC-SHA-384)

### B.3.4 Algorithmes et longueurs de clé maximales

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

*Source in the repo: libsec/ (algorithms), libinterp/keyring.c (key
generation limits: Maxgenbits = 65536), appl/lib/crypt/ (TLS suites and
groups), emu/port/devssl.c (ssl channel), appl/lib/dp9ik.b (dp9ik).*

---

## C. Moyens de catégorie 3 (grand public)

Sans objet : la présente déclaration porte sur la fourniture en France.

## D. Renouvellement

Sans objet : première déclaration.

---

## E. Pièces jointes

| Pièce | État |
|---|---|
| Présentation générale de l'entreprise | `presentation-entreprise.pdf` (this folder) |
| Extrait K-bis de moins de trois mois, ou équivalent étranger | **[À FOURNIR]** — *a Delaware Certificate of Good Standing for the LLC, dated within three months of filing, from the Delaware Division of Corporations or your registered agent (it carries a fee). Not checked: whether ANSSI wants a French translation of it* |
| Brochure commerciale | `brochure-commerciale.pdf` (this folder) |
| Brochure technique | `brochure-technique.pdf` (this folder) |
| Manuel utilisateur | https://github.com/infernode-os/infernode (documentation in the repository) |
| Guide administrateur | Sans objet |

---

## F. Certification

Je soussigné(e) Peter FINN, agissant en qualité de dirigeant
(**[À CONFIRMER : managing member / CEO]**) pour le compte de NERV SYSTEMS, LLC, certifie l'exactitude des renseignements
ci-dessus et m'engage à signaler toute modification les concernant.

Date : ______  Signature : ______

*Yours to date and sign. I put your name; your title in the LLC isn't in anything I've read, so it's marked to confirm.*

---

## Filing

1. Online: https://demarche.numerique.gouv.fr/commencer/declaration-relative-a-un-moyen-de-cryptologie
   (a demarche.numerique account; foreign companies are accepted with
   their home register extract).
2. ANSSI questions: controle@ssi.gouv.fr, +33 1 71 75 80 11 (9:00–18:00 Paris).
3. Keep the receipt (récépissé) and upload it in App Store Connect when
   it asks for the French encryption declaration.
