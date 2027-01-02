# Compliance Evidence — CNSA 2.0 (NSA Commercial National Security Algorithm Suite 2.0)

**Standard:** NSA CNSA 2.0 (announced Sept 2022; quantum-resistant suite for National
Security Systems).
**Roadmap row:** Cryptographic foundation — CNSA 2.0, Tier 0→1.
**Tracking:** Program epic [INFR-328]; gaps [INFR-329] (G1), [INFR-330] (G2), [INFR-331] (G3). EPIC 3 — Complete CNSA 2.0 ([`history/security-epics.md`](../history/security-epics.md)).
**Artifact date:** 2026-06-22; revised 2026-11-23 (G4–G9: the password protocols' key establishment, auth(2)'s confirmation, the native transport's combiner, the signer's digest, the stored secrets); revised 2026-11-30 (G10–G12: TLS, its server, its certificates); revised 2026-12-18 (G13: CNSA 2.0 by name-space construction; the core and its exceptions; one form for InferNode's own protocols; the mode flag removed); revised 2026-12-20 (the core is `/dis/lib/crypt` as built, the legacy pieces a tree of their own; nothing is bound at boot).
**Overall status:** **All in-scope CNSA 2.0 algorithm requirements Met, by default, on every machine.**

CNSA 2.0 is built into the name space every machine starts with, rather than
turned on by a flag; the flag (`CNSAMODE` and its kin) is removed, so there is
no setting to turn it off with. (A program can still set out to leave the core
itself: §3.11 says which can, and what holds the rest.) InferNode's own protocols (the native transport
`Keyring->auth`, login(6), secstore, auth(2)'s confirmation) have one form each,
and that form is CNSA 2.0's: **ML-KEM-1024** and **ML-DSA-87**, SHA-384/512,
AES-256, Diffie-Hellman of 3072 bits or more. A peer of an older form is refused,
saying so.

TLS gets CNSA 2.0 from the name space. It offers and takes the pieces its name space holds in
`/dis/lib/crypt/group`, `sig` and `suite` when it is loaded. Those directories
as built hold CNSA 2.0's pieces alone, the **core** (§3.9): nothing is bound at
boot, and every program, from the first process of a machine, speaks CNSA's TLS
and nothing else. The other pieces are built into a tree of their own,
`/dis/legacy/crypt`. A program that must reach peers that have not moved (the
public web, mail, 9front) is an **exception**: it binds that tree's directories
after the core's in a name space of its own with legacy(2), and `/lib/sh/core`,
the record, lists each with its reason. The record is checked against the
build, the code and a booted machine (§3.10). What the name space does not
govern is stated in §3.11.

The **LMS/XMSS firmware-signing** item (G3) is determined **Not Applicable**
— InferNode has no firmware and no in-system signed-image verification; distribution
releases are signed by a hardware YubiKey (with ML-DSA-87 available should a PQ release
signature be required). See §3.5.

---

## 1. What CNSA 2.0 requires

CNSA 2.0 mandates the following algorithms and parameters for National Security Systems.
(Classical ECDH/ECDSA P-384 and RSA-3072+ are permitted only during the transition
window and are being retired; SHA-384/512 and AES-256 carry forward.)

| Function | CNSA 2.0 algorithm | Required parameters | Authority |
|----------|--------------------|---------------------|-----------|
| Symmetric encryption | AES | **256-bit keys** | FIPS 197 |
| Hashing | SHA-2 | **SHA-384 or SHA-512** | FIPS 180 |
| Asymmetric key establishment | **ML-KEM** | **ML-KEM-1024** (Category 5) | FIPS 203 |
| Asymmetric signatures (general) | **ML-DSA** | **ML-DSA-87** (Category 5) | FIPS 204 |
| Software/firmware signing | **LMS or XMSS** | LMS SHA-256/192; XMSS | NIST SP 800-208 |

---

## 2. Inferno-native mechanism

Following the project's "all crypto primitives live in `libsec/`, protocol logic in
Limbo" precedent, every CNSA 2.0 primitive is a native C implementation in `libsec/`
with **no external dependency**, exposed to Limbo through the `Keyring` module
(`libinterp/keyring.c` ↔ `module/keyring.m`). The signature algorithms register through
the generic 8-slot `SigAlgVec` table; ML-KEM is a raw-byte-array builtin (it is a KEM,
not a signature scheme).

TLS's algorithms are modules of their own, a file each in `/dis/lib/crypt/group`
(key-exchange groups), `/dis/lib/crypt/sig` (signature schemes, for TLS and X.509)
and `/dis/lib/crypt/suite` (cipher suites); tls(2) loads what it finds there when it
is initialised. Which of them a process has is a matter of its name space, shown in
`/prog/n/ns`.

Design rationale and full implementation history:
[`history/QUANTUM-SAFE-CRYPTO-PLAN.md`](../history/QUANTUM-SAFE-CRYPTO-PLAN.md) and
[`../../docs/CRYPTO-MODERNIZATION.md`](../CRYPTO-MODERNIZATION.md) §8–10.

---

## 3. Algorithm inventory (the artifact accreditors ask for)

Each row is independently verifiable: the **Evidence** column points at the
implementation and the regression test.

### 3.1 Symmetric encryption — AES-256 ✅

| Item | Detail |
|------|--------|
| Requirement | AES with 256-bit keys |
| Implementation | `libsec/aes.c`, AES-GCM in `libsec/aesgcm.c` (`setupAESGCMstate` accepts `keylen`; 32 = AES-256) — decl `include/libsec.h` |
| In use | TLS: `TLS_AES_256_GCM_SHA384` (`appl/lib/crypt/suite/aes-256-gcm-sha384.b`), the one suite in the core (§3.9). login(6) version 3: one suite, AES-256 in counter mode for the masked value and the masked ML-KEM seed, HKDF and proofs under SHA-384, ML-KEM-1024, a group of 3072 bits or more, then `aes_256_gcm` records (`appl/lib/login.b`, `appl/cmd/auth/logind.b`); a client or signer offering the old suite (ChaCha20, ML-KEM-768) is refused. secstore masks its ML-KEM seed with AES-256 in counter mode and seals its session with `aes_256_gcm` (`appl/lib/secstore.b`). devssl's record algorithms are `aes_256_gcm` and `hmac_sha384` (ssl(3)) |
| Evidence | `tests/tls_crypto_test.b` (AES-GCM NIST vectors), `tests/tlssuite_test.b`, `tests/secstore_crypto_test.b` (SGCM file encryption), `tests/ssl_record_test.b` |
| Status | **Met** |

### 3.2 Hashing — SHA-384 / SHA-512 ✅

| Item | Detail |
|------|--------|
| Requirement | SHA-384 or SHA-512 |
| Implementation | `libsec/sha2.c` + `libsec/sha512block.c`; decls `include/libsec.h` (`sha384`, `sha512`, HMAC) |
| In use | TLS 1.3 `TLS_AES_256_GCM_SHA384`, transcript and signature hashing via SHA-384. Authentication certificates: ML-DSA-87 certificates are hashed with **SHA-384** (`createsignerkey.b`, `signer.b`, `logind.b`, `mkauthinfo.b`, `factotum/proto/sign.b`), and `Keyring->auth` refuses a key file, or a peer, whose certificate is not over SHA-384 or SHA-512, and signs the exchange over SHA-384 (`libinterp/keyring.c` `Keyring_auth`) |
| Evidence | `tests/tls_crypto_test.b`; `tests/cnsa_auth_test.b` with `tests/host/cnsa_auth_test.sh`; `tests/cnsa_nodepair_test.sh`; `tests/auditsign_test.b` |
| Status | **Met** |

### 3.3 Key establishment — ML-KEM (FIPS 203) ✅

| Item | Detail |
|------|--------|
| Requirement | ML-KEM-1024 (Category 5) |
| Implementation | `libsec/mlkem.c`, `libsec/mlkem_ntt.c`, `libsec/mlkem_poly.c`. ML-KEM-768 and ML-KEM-1024 keygen/encaps/decaps (sizes per FIPS 203, `docs/CRYPTO-MODERNIZATION.md` §8) |
| Keyring binding | `libinterp/keyring.c` builtins (`mlkem768_*`, `mlkem1024_*`) |
| In use | **Native 9P/Styx transport** (`Keyring->auth`, protocol version 3): ML-KEM-1024 both ways beside a Diffie-Hellman group of 3072 bits or more, combined by SHA-512 with the ML-KEM secrets first; a peer of version 2 (ML-KEM-768) is refused, told to update. **login(6) version 3**: ML-KEM-1024 beside its Diffie-Hellman EKE, the encapsulation key's seed masked under the password and the DH secret, proofs and session by HKDF-SHA-384 (`appl/lib/login.b`, `appl/cmd/auth/logind.b`). **secstore version 6** (over version 5's exchange): ML-KEM-1024 beside the PAK, the seed masked under the PAK's secret and the verifier, HKDF-SHA-384 (`appl/lib/secstore.b`, `appl/cmd/auth/secstored.b`). **TLS 1.3**: in the core, the **SecP384r1MLKEM1024** hybrid alone (P-384 ECDH + ML-KEM-1024, `0x11ED`); an exception offers it first, then X25519MLKEM768 (`0x11EC`), then X25519, P-256, P-384 (`appl/lib/crypt/tls.b`) |
| Evidence | `tests/mlkem_test.b`, `tests/mlkem_stress_test.b`, `tests/pqauth_test.b`, `tests/handshake_fuzz_test.b`, `tests/cnsa_nodepair_test.sh`; `tests/login_test.b` (*Logarithms*: a signer given the client's exponent, as a quantum adversary would have it, finds the DH secret of every password it tries and matches none against the client's proof but its one guess) with `tests/host/login_test.sh`; `tests/secstored_test.b`, `tests/secstore_crypto_test.b` *Pak5Vectors* with `tests/host/secstore_pak5_test.sh`; `tests/tls_hrr_test.b` *PolicyCore*, `tests/tls_server_test.b` *Core*, `tests/host/tls_core_test.sh` (two emulators), `tests/tls_cnsa_hybrid_test.sh` (against OpenSSL) |
| Status | **Met** — every key establishment InferNode sets up between its own machines uses ML-KEM-1024 |

### 3.4 Signatures (general) — ML-DSA (FIPS 204) ✅

| Item | Detail |
|------|--------|
| Requirement | ML-DSA-87 (Category 5) |
| Implementation | `libsec/mldsa.c`, `mldsa_ntt.c`, `mldsa_poly.c`; ML-DSA-65 and ML-DSA-87 |
| Keyring binding | `libkeyring/mldsaalg.c` — registered as `SigAlgVec` slots `mldsa65`, `mldsa87` |
| X.509 | OIDs `id-ML-DSA-65` 2.16.840.1.101.3.4.3.18, `id-ML-DSA-87` …3.19 (`appl/lib/crypt/pkcs.b`, `appl/lib/crypt/x509.b`) |
| Key generation | `auth/createsignerkey <name>` makes ML-DSA-87 with a SHA-384 certificate and RFC 3526's 3072-bit group (group 15); `-a` naming any other algorithm and any `-b` are refused, saying why; `-c` is taken and changes nothing (`appl/cmd/auth/createsignerkey.b`) |
| Evidence | `tests/mldsa_test.b`, `tests/mldsa_stress_test.b`, `tests/pqauth_test.b` *HybridHandshakeMLDSA*, `tests/cnsa_mode_test.b`, `tests/host/keytools_test.sh` |
| Status | **Met** — the rule (ML-DSA-87, SHA-384/512, a modulus of 3072 bits or more) is stated once, in `appl/lib/login.b` (`cnsaalg`, `cnsahash`, `cnsakey`), and every program that makes or takes a signing key asks it (§3.7) |

### 3.5 Software/firmware signing — LMS/XMSS — Not Applicable (no firmware in scope)

| Item | Detail |
|------|--------|
| Requirement | LMS or XMSS stateful hash-based signatures (NIST SP 800-208) for **firmware/software image** signing — i.e. offline-signed boot/update images that a system verifies at load. |
| Applicability | **Not applicable to the current architecture.** InferNode ships **no firmware**, and the runtime performs **no in-system verification of signed firmware/software images** that would invoke a stateful hash-based scheme. (Signer keys sign *authentication certificates* for the 9P/Styx STS handshake — `appl/cmd/auth/`, Keyring's `auth` — not code. In-system signed `.dis` modules are a *future* supply-chain roadmap item, `docs/security-standards-roadmap.md`, not a current mechanism.) The LMS/XMSS mandate targets the absent offline-image-signing role. |
| Actual control | Distribution **releases are signed out-of-band by a hardware YubiKey at release time** (human-gated, hardware-bound key — `yubikey/` git/PIV signing). This is a supply-chain authenticity control on the release artifact, not an in-system signing key. |
| PQ posture / forward path | The release signature is presently ECDSA (`ecdsa-sk`, P-256) — classical, transition-era. If a *quantum-resistant* software/release signature is later required (e.g. when "signed `.dis` modules" lands), the system already provides **ML-DSA-87** (FIPS 204, §3.4) via `createsignerkey` — usable with no new crypto. Implementing **LMS/XMSS is not warranted**: there is no offline image-signing use case for it, and its stateful one-time-key management would add catastrophic-reuse risk for no benefit. SLH-DSA (FIPS 205) also remains available (`libsec/slhdsa*.c`, `slhdsa192s`/`slhdsa256s`) as a *stateless* hash-based option. |
| Status | **Resolved — Not Applicable.** The LMS/XMSS firmware-signing mandate has no applicable artifact (no firmware / no in-system signed-image verification); the compensating control is hardware (YubiKey) release signing, with ML-DSA-87 available as the PQ option. *Accreditor to confirm the applicability determination.* (G3 closed.) |

### 3.6 Supporting primitive — SHA-3 / SHAKE (FIPS 202) ✅

Prerequisite for ML-KEM/ML-DSA/SLH-DSA. `libsec/sha3.c` (Keccak-f[1600], SHA3-256/512,
SHAKE-128/256); Keyring builtins `sha3_256`/`sha3_512`.
Evidence: `tests/sha3_test.b`. Constant-time by construction (no data-dependent
branches/table lookups). **Met.**

### 3.7 InferNode's own protocols: one form

Each of InferNode's own protocols has one form, CNSA 2.0's. Nothing chooses it, and
a peer or a stored key of an older form is refused with the reason and what to do.

| Program | What it takes |
|---------|---------------|
| `auth/createsignerkey` | Makes ML-DSA-87, certificate under SHA-384, RFC 3526's 3072-bit group in the key file. Another `-a`, and any `-b`, are refused; `-c` changes nothing. |
| `auth/mkauthinfo` | Signs only with a key file that is CNSA's whole (keys, signer's key, certificate algorithm and hash, modulus ≥ 3072 bits), and refuses to write a key file that is not. |
| `auth/logind` | One suite of login(6) (AES-256, SHA-384, ML-KEM-1024, group ≥ 3072 bits); a client offering ChaCha20 and ML-KEM-768 is refused, told to update. The signer's key must be CNSA's whole, checked at each connection. An account whose secret is of the old form (the password's SHA-256) is refused: it is set again with changelogin(8) (passwd(1), which proves the old password to keysrv, also gives it the new form). |
| login client (`login(2)`, `getauthinfo`) | The one suite; refuses a signer that answers with the old suite, a signer's key that is not ML-DSA-87, a modulus under 3072 bits, a certificate not ML-DSA-87's under SHA-384/512, and an account of the old form. |
| `auth/signer` | As logind for its key; the digest the operator compares is SHA-384 for an ML-DSA or SLH-DSA signer. Not started by default (signer(8)). |
| `auth/secstored` | secstore version 6; version 5's exchange (ML-KEM-1024, SHA-384, AES-256) only to give an account at version 4 its version 6 verifier, the session doing nothing else, and not for an account already at 6. Versions 1, 3 and 4 are refused. |
| secstore client (`secstore(2)`, `auth/secstore`, logon, factotum) | Version 6; an account at version 4 is moved to it over version 5's exchange; one at version 3 or 1, whose exchanges are classical, is refused and left as it is, saying to unlock it once with InferNode 0.12.1, which moves it to version 6. |
| `auth/factotum` | `genkey` makes ML-DSA-87 alone; `proto=sign` signs with an ML-DSA-87 key alone. |
| `Keyring->auth` (every authenticated connection) | Protocol version 3 alone: a key file that is not CNSA's whole is refused, each end told which part; the peer's key and certificate are held to the same; the exchange is signed over SHA-384 and a peer's signature over another hash is refused; a peer of version 2 is refused, told to update. |
| `auth(2)` (`client`, `server`, `auth`) | A key file that is not CNSA's whole is refused before anything is sent, with `cnsakey`'s reason. The confirmation of the ssl algorithm (`infernode-auth 3`) is HMAC-SHA-384. |
| httpd(8) passwords | `pbkdf2-sha384` lines; a `pbkdf2-sha256` line is left out, saying to make it again with `svc/httpd/passwd`. |

Known limits, stated rather than hidden:

- **The masked-seed construction** in login(6) version 3 and secstore version 5
  (ML-KEM beside the password exchange, the encapsulation key's seed masked
  under the password and the Diffie-Hellman secret) is this project's own. Its
  key establishment is ML-KEM-1024 and SHA-384 as CNSA 2.0 asks; the claim that
  a quantum adversary gets one password guess per login it takes part in rests
  on the reasoning in login(6) and on `tests/login_test.b` *Logarithms*, not on a
  published proof, and wants a cryptographer's review.
- **Stored secrets in the form before** (G9). What is refused now must be made
  again: an account secret of the old form (changelogin(8)), a secstore account
  at version 3 or 1 (made again on the server), a key file that is not CNSA's
  (createsignerkey, getauthinfo), an httpd password line of `pbkdf2-sha256`
  (`svc/httpd/passwd`). What is still moved at its next use: a secstore account
  at version 4 and its files, and a second factor's key and recovery slots. An installation that
  must have none left can look for keyfs entries of 32 bytes, `secstore4` and
  older lines in secstored's `PAK` files, SGCM2 files, and
  `pbkdf2-sha256` lines.

### 3.8 9front's dp9ik

`rcpu(1)` and `rimport(1)` reach 9front machines with 9front's own
authentication, dp9ik (factotum's `p9any` and `dp9ik`, `dp9ik(2)`), and its
TLS (`tlspsk(2)`). They are there to work with 9front and are classical
cryptography: a PAK exchange on Ed448 made from a PBKDF2-HMAC-SHA1 hash of the
password, tickets under ChaCha20-Poly1305, HKDF-SHA256, and TLS 1.2 with
`TLS_PSK_WITH_CHACHA20_POLY1305_SHA256`. None of it is a CNSA 2.0 algorithm,
and none of it has a post-quantum part.

- **Pieces, and exceptions, listed.** dp9ik, TLS-PSK and sdg are legacy pieces,
  built to `/dis/legacy/crypt/proto`; they are loaded from
  `/dis/lib/crypt/proto`, which the core has empty: a program in the core
  does not find them there (a program that can read the legacy tree can load
  one by its path in it, §3.10).  `rcpu`, `rimport`, `brick` and factotum's `p9any`
  protocol (which loads dp9ik in a helper process) are exceptions in
  `/lib/sh/core` and call legacy(2).
- **Off unless asked for.** Nothing speaks dp9ik until a `proto=dp9ik` key is
  given to factotum and `rcpu` or `rimport` is run.
- **What it protects, and against whom.** The password stays in factotum; a
  recorded conversation does not test guesses at it (the PAK). The session is
  as strong as Ed448 and ChaCha20-Poly1305 classically, and a recording could be
  read by a future quantum computer, as any 9front session can.
- **What it exposes of InferNode.** `rcpu` serves the 9front machine a tree of
  its own (the command's input and output, `dev/cons`, `env/rstatus`), not this
  machine's name space as 9front's `rcpu` does; `rimport` serves nothing.

### 3.9 TLS: the core

tls(2) takes its algorithms from the name space, not from a flag or variable. When it is initialised it loads the
groups, signature schemes and suites it finds in `/dis/lib/crypt/group`, `sig` and
`suite`, and offers and takes those alone; X.509 verifies each signature on a path
with the schemes in `sig`.

The core is what those directories hold as built, with nothing bound. The
pieces' sources say which tree each is built to: `appl/lib/crypt/group`, `sig`
and `suite` hold CNSA 2.0's pieces and install to `/dis/lib/crypt`; every other
piece is in `appl/lib/crypt/legacy/group`, `sig`, `suite` and `proto` and
installs to `/dis/legacy/crypt`. `/dis/lib/crypt/proto` (the foreign protocols)
is empty. `/lib/sh/core` names the core's pieces one by one (`corepieces`); it
is the record and binds nothing, and nothing runs it. So a process has the core
from the first process of boot, on a hosted machine and on a board, before any
profile, and there is no process "started before the core". The build checks
it: `tools/verify-dis-build.sh` fails if a core directory holds a piece
`tools/dis-manifest.txt` does not list there, and an install of the legacy
pieces takes their old copies out of the core's directories (a tree built
before they had a tree of their own held them there). A tree that is written
over an older one must take out what it no longer has, since the directories
are read by listing: the Android app, which extracts its tree over the last
one at an upgrade, removes the files the new package does not ship
(`tests/host/android_extract_test.sh`); iOS makes its tree afresh at each
update, a board's card is written whole, and `disk/gefsroot` removes what an
install drops. An archive unpacked by hand over an older tree is not covered:
security-check's `CRYPTO-CNSA` (§3.10) is what shows it. The core is:

| Directory | Pieces |
|-----------|--------|
| `group` | `secp384r1mlkem1024` (P-384 + ML-KEM-1024) |
| `sig` | `ecdsa-p384-sha384`, `ecdsa-p384-sha512`, `rsa-pkcs1-sha384-3072`, `rsa-pkcs1-sha512-3072`, `rsa-pss-sha384-3072` (CNSA 1.0's certificate algorithms, RFC 9151 §5) |
| `suite` | `aes-256-gcm-sha384` (TLS 1.3's `TLS_AES_256_GCM_SHA384`) |

The other pieces (X25519, X25519MLKEM768, P-256, P-384 without ML-KEM, schemes over
SHA-256 or with 2048-bit RSA, AES-128 and ChaCha20, TLS 1.2's suites, and the
foreign protocols dp9ik, TLS-PSK and sdg) are the legacy pieces, in
`/dis/legacy/crypt`: in no directory a protocol loads from.

| Side | In the core |
|------|-------------|
| Client | Offers SecP384r1MLKEM1024 alone (with its share), TLS 1.3 alone, `TLS_AES_256_GCM_SHA384` alone, and the five schemes; a server that picks anything else is refused. A chain signed over SHA-256 or by P-256 has no scheme to verify it and is refused, as is a CertificateVerify by such a key. A client key the schemes do not sign with (P-256) is not used. |
| Server (`tls->server`, httpd(8) `-c -k`) | Serves the same alone, whatever its configured preference; signs with P-384 (`Keyring->p384_ecdsa_sign`, RFC 6979 hedged, constant time under ctgrind); with a P-256 key it has no scheme to sign with and does not start (`checkserver`; httpd refuses to start). |
| Exceptions | A program that must reach peers that have not moved calls `Legacy->bind` (legacy(2), `appl/lib/legacy.b`) before it loads its protocols: in a name space of its own (`FORKNS`) it binds `/dis/legacy/crypt/X` after `/dis/lib/crypt/X` (`bind -a`) for each of `group`, `sig`, `suite` and `proto`, so the legacy pieces are there after the core's, in that process and those it starts. Where the legacy tree is not in the name space (a confined one that was not given it) it fails, saying so, and the program keeps the core. A program that mounts its files in its caller's name space does this in its serving process or a helper, and the caller keeps the core. |
| Outside the core | The client offers SecP384r1MLKEM1024 first (with its share), X25519MLKEM768, X25519, then P-256 and P-384 by HelloRetryRequest; the server prefers them in that order. TLS 1.2's RSA key exchange (no forward secrecy) is not offered by default. |

The exceptions, as `/lib/sh/core` lists them, by the module that calls legacy(2):

| Exception | Peers |
|-----------|-------|
| `webfs` (its serve loop) | the public web: Charon's and Xenith's pages |
| `toolbrowse`, `toolhttp`, `toolpayfetch`, `toolwebfetch`, `toolwebsearch` | the agents' fetch tools |
| `transport` (webget's https, `appl/svc/webget/http.b`) | the public web |
| `llmsrv` | the LLM backends' APIs |
| `mc9p` | MCP servers on the network |
| `mailconn` (the library under imap(2), pop3(2) and smtp(2)) | mail servers, for every mail program: `mail9p`, `sendmail`, the agents' email source, Xenith's and Acme's readers |
| `slack9p` | Slack |
| `wallet9p` | chains' RPC nodes and Stripe |
| `oauth` (the library, factotum's token refresh), `oauthcmd` (`auth/oauth`) | identity providers |
| `git` (the library) | git hosts |
| `speechmodel` | model downloads |
| `rcpu`, `rimport` | 9front (§3.8) |
| `authproto` (factotum's p9any, `proto/p9any.b`, which loads dp9ik) | 9front's auth servers (§3.8) |
| `brick` | a styxbrick, whose microcontroller serves TLS with P-256, or speaks sdg |

Evidence: `tests/tls_hrr_test.b` *PolicyDefault*, *PolicyCore* (what the client
offers in the core and outside it); `tests/tls_server_test.b` *Core*, *CoreChains*;
`tests/legacy_test.b` (a name space with nothing bound holds CNSA's pieces alone
in each directory, an exception has every piece, the core's first and each once,
and the process beside it the core, and `ns` says which); `tests/host/tls_core_test.sh` (two emulators: two machines in the core
on SecP384r1MLKEM1024, TLS 1.3 and AES-256-GCM; a client with every piece and a server
in the core on the hybrid; a server in the core with a P-256 key does not start; a
client in the core refuses a P-256 server); `tests/tls_cnsa_hybrid_test.sh` (against
OpenSSL); `tests/host/ecc_test.sh` (P-384 signing, constant time).

Limit, stated: no CA issues ML-DSA certificates, so TLS certificates in the core are
CNSA 1.0's (P-384, RSA-3072), RFC 9151's profile. The key establishment is CNSA
2.0's; the server's authentication is not yet quantum-resistant. The native
transport's certificates are ML-DSA-87 (§3.4).

### 3.10 The record and the check

`/lib/sh/core` is the record of the machine's cryptographic state: the core's pieces
and the exceptions, each with its reason. `/prog/n/ns` shows which a running process
is: one in the core has nothing bound on `/dis/lib/crypt` or beneath it, and an
exception has `/dis/legacy/crypt/X` bound after each of the four directories
(`bind -a /dis/legacy/crypt/group /dis/lib/crypt/group`, and so on). security-check(8)'s
`CRYPTO-CNSA` fails with no `/lib/sh/core`, and on a running machine fails unless the
four directories hold, in its own name space, exactly the pieces the record names.

`tests/host/crypto_state_test.sh` holds the record to the build, the code and a booted machine:

1. `dis/lib/crypt/group`, `sig`, `suite` and `proto` as built hold exactly the pieces
   `/lib/sh/core` names, CNSA 2.0's and no others; every other piece is under
   `dis/legacy/crypt`; and each piece's source is in the directory that says which;
2. the exceptions it lists are exactly the modules under `appl` and `os` that call
   legacy(2); nothing else there or in `lib` binds, mounts or unmounts on
   `/dis/lib/crypt`, or names `/dis/legacy` (but `legacy.b`, nsconstruct's grant to a
   tool given the network, and the record with the check that reads it);
3. nothing reads a CNSA switch (`cnsamode`, `CNSAMODE`, `cnsatls`, `CNSATLS`);
4. every direct call of a Keyring primitive that is not CNSA's, outside TLS's pieces,
   is listed with its reason in `tests/host/crypto_state/primitives`, and every line
   there is a call the code makes;
5. every program that loads TLS, itself or through a library, is an exception, is
   reached through one, or is one that speaks the core on purpose (httpd, tlsperf);
6. in a booted login shell, with webfs and mail9p started as a session starts them,
   the shell lists exactly the core in the four directories; every process either
   has nothing bound on `/dis/lib/crypt` or is a listed exception with exactly the
   legacy tree's four directories bound after the core's; and security-check's
   `CRYPTO-CNSA` and `CRYPTO-PROCS` pass, then `CRYPTO-PROCS` names each of three
   processes that changed their own name spaces (the legacy pieces bound by a
   program not listed, a directory bound before `group`, a bind over `suite`),
   and each of three that reached the directories by another way (the tree
   bound under another name with the legacy groups after it there, something
   bound before `/dis/lib`, something before `/dis`); a process with a bind of
   its own on the root is counted apart and not as the core, an editor's
   commands before `/dis` leave a process in the core, and the check fails
   with no awk (nothing classified) and with no process to read.

It does not probe whether a piece can be written: on a hosted machine a session's
program can write `/dis` (§3.11).

What an operator runs on a live machine is security-check(8): `CRYPTO-PROCS` reads
every process's `status` and `ns` (`/lib/sh/cryptoclass`) and fails, naming the pid,
module and reason, a process with the legacy pieces that is not a listed exception,
with them on only some of the four directories, or with anything else bound or
mounted on `/dis/lib/crypt` or beneath it. It fails as well a process with
something bound or mounted on a directory above (`/dis/lib`, `/dis`) that is not
an editor's commands before `/dis`; and one that has bound the tree, a directory
above it or the legacy tree under another name, since a mount is on the directory
whatever name it was made by. A line the checking shell has in its own name space
too is passed over, unless it is on `/dis/lib/crypt` itself: boot made it, for
every process (a board's card after the kernel's `/dis`). A process whose root is not the checking
shell's (something of its own on `/`, or a name space made new, as a confined
program's and a file server's are) is counted apart, "not read": its `ns` does not
say what its `/dis/lib/crypt` holds. A process the classification says nothing of
fails, and so does a machine on which none was read: `CRYPTO-PROCS` passes only for
the processes it looked at, and says how many of each kind. A process started by an
exception inherits its name space and is held to the list by its own module's name,
as the exception is. It reads both kernels' forms of `/prog/n/ns` (the native kernel
prints names from its root, `#/`).

It reads names, as the binds were made, at the moment it runs. So it is a check
that no program has left the core by the means the system gives for it, and not a
proof that none could. It does not see:

- **a module already loaded.** TLS reads its pieces when it is initialised. A
  process that had the legacy pieces bound then, and has unmounted them since,
  shows nothing and still speaks them;
- **a piece loaded by its own path.** The pieces are module files the owner can
  read: a program can load one from `/dis/legacy/crypt` by that name with nothing
  bound. "A program in the core cannot load them" (§3.8) is true of the name a
  protocol loads them by, `/dis/lib/crypt`;
- **a name it does not know.** The same directory has other names (the host's tree
  through another device or mount, a copy of the files); the check knows the ones
  the tree uses and the ones that end in `dis`, `dis/lib`, `dis/lib/crypt` or hold
  `dis/legacy`;
- **a root of its own.** Counted, not read;
- **who a process is.** The exception list is matched against the module's name,
  which is the program's to choose.

Each is within what a program of the owner's login can do anyway (§3.11, "Which
code runs"). A confined program that was not given the network has no legacy tree
to load from or bind (§3.11, "A confined program").

Beyond the record, the system is checked end to end:

- **Boards.** `tests/host/piimage_boot_test.sh` boots a release's Raspberry Pi card
  image under QEMU and requires the core: nothing bound on `/dis/lib/crypt` in the
  console's name space, SecP384r1MLKEM1024 alone in `/dis/lib/crypt/group` and no
  9front piece in `proto`, and `CRYPTO-CNSA` and `CRYPTO-PROCS` passing on the
  booted board.
- **The wire.** `tests/host/crypto_wire_test.sh` puts two nodes in the core behind a
  relay that records and changes what crosses it. An authenticated mount carries
  version 3's messages (ML-KEM-1024's key and ciphertext each way) and no file
  content in clear. A channel with no confidentiality (`hmac_sha384`, `clear`,
  `none`), a version rewritten to 2, and a byte changed in any of the client's first
  eight messages are each refused. TLS between the two, read off the wire, offers
  and chooses the core's group, suite, version and signature schemes alone.
- **The exceptions.** Every emulator a test starts is in the core, as every
  process is, so each exception's own test passes only if the exception binds the
  legacy pieces itself and reaches a server that has not moved. A test that needs
  them for its own command line (an OpenSSL peer on X25519, a P-256 key) runs it
  through `tests/legacyrun.b`, which binds them as an exception does and is not
  built into what a session runs.
- **Upgrades.** `tests/host/crypto_upgrade_test.sh` (with `OLD=` an older tree) puts
  a node of each version together. Each refusal names the end to update, or the key
  to make again, and TLS works between them.

### 3.11 What the name space does not govern

- **Keyring's primitives are built in.** `$Keyring` is part of the virtual machine
  and any program can call it; the core governs only the pieces a protocol loads.
  The calls outside TLS's pieces of primitives that are not CNSA's are listed with
  their reasons in `tests/host/crypto_state/primitives`: formats (git's and venti's
  SHA-1, PDF's RC4 and AES-CBC, package logs' MD5, WebSocket's handshake, key
  fingerprints, SPKI, Plan 9's aescbc file read with `-c`), chains' own formats
  (wallet9p), 9front (dp9ik, TLS-PSK), sdg's Noise (X25519, ChaCha20-Poly1305) for
  styxbricks, the radios (WPA2's key handling, Bluetooth LE legacy pairing), a
  filter's hash (no secret), and the forms still read once to move them (secstore's
  older versions and files, keyfs's old file).
- **The radios' ciphers are their firmware's.** Wi-Fi's CCMP and Bluetooth Classic's
  link encryption run in the radio.
- **Fixed in C.** The random generator (HMAC_DRBG with SHA-512) and devssl's record
  algorithms (`aes_256_gcm`, `hmac_sha384`, and `clear`, ssl(3)) are not pieces;
  each has one form.
- **Which code runs, where modules are not held to signatures.** A machine that has
  installed a release of signed modules loads no others (strict mode: sign(3), with
  SHA-384 and ML-DSA-87; docs/UPDATES.md, section 6c), unless its owner has turned
  that off. Everywhere else, the tree an application is shipped with among them,
  a program a user can run can load any module it can read, and
  on a hosted machine a program of the user's own login can write the tree its
  modules come from: `/dis` is the host's directory, the emulator runs as the host
  user, and nothing in the name space makes it read-only. So the core holds every
  program that is started in it and does not set out to leave it; one that does can
  bind the legacy pieces as an exception does, or replace a piece in `/dis`, as
  easily as it could call a primitive. The core's directories are as writable as
  the rest of `/dis`: the cover that was bound over them before the legacy pieces
  had a tree of their own was read-only to a session's programs, and that is lost
  with it. Read-only roots and module signing are what would hold the rest.
  A command run from another machine (cpu(1), rcmd(1)) is not such a program,
  though it runs as the same user: rstyxd(8) gives it a root that is read only but
  for `/tmp` and the services, without the host's disk, so it replaces no piece and
  no program of the node's (`tests/host/cpu_boundary_test.sh`).
- **A confined program.** An agent's name space and a tool call's are made from
  one with nothing bound, so they begin in the core; their `/dis` is the owner's
  files, which they cannot write (they run as `none`), and holds `lib`, `veltro` and what the shell needs, not `/dis/legacy`. Such a
  program cannot name the legacy pieces: an unmount of `/dis/lib/crypt/group`
  shows the directory as built, a bind of the host's tree is refused (it has no
  devices), `Legacy->bind` fails saying the legacy pieces are not there, and an
  unmount of `/dis` or the root brings back nothing the confinement took away
  (`tests/legacy_test.b` *ConfinedBeginsInCore*, *ConfinedStaysInCore*, for an
  agent and a tool call with `exec`). A path grant of `/dis/legacy` gives nothing,
  in any case of the name (a host that folds case has `/dis/Legacy` as the same
  directory; *PathGrantAnyCase*).
  A tool that is given the network (`needsnet` in `appl/veltro/nsconstruct.b`,
  the predicate that gives it `/net`: the fetch tools and git) is given
  `/dis/legacy` with it and binds the pieces itself; after `Legacy->bind` no
  piece beneath `/dis/lib/crypt` or `/dis/legacy` opens for writing or takes a
  create (*NetToolGivenLegacy*). What this rests on is who the program is: the
  pieces are the owner's files and it is `none`, so a mount point or a union it
  makes beneath `/dis` (a shell command it was granted can call `bind`) changes
  what it sees and not what it may write. On a board, whose card has no owners,
  it rests on the tree being lent read-only at boot.
- **A board whose root comes from the network.** A card's `rootpath` file can
  name a file server (`net tcp!host!port`, docs/BAREMETAL.md): the board then
  mounts it with no authentication and in clear, and takes `/dis`, `/lib` and
  the rest from it, the core's directories, the record and this check among
  them, and `/usr` if the server has one. On such a board the core is whatever
  that server, or anyone who can answer for its address, serves; "from the
  first process of boot" (§3.9) is true of a board whose root is its card or a
  disk. It is off unless the card asks for it. Authenticating that mount is not
  done.
- **Where a program's data goes.** The core governs what a process itself speaks.
  An exception that serves files is there to carry what it is given to peers
  outside the core: a program in the core that writes a request to `/mnt/web`,
  `/mnt/llm` or `/mnt/mail` has it leave by the web's, a model API's or a mail
  server's TLS, one process away. Which programs can do so is a matter of their
  name spaces: an agent has each of those files only by a grant
  (`appl/veltro/nsconstruct.b`); a session's own programs have them all. A
  service that is to stay in the core is started in a name space without them,
  and an export of this machine's files to another names what it serves.

---

## 4. Harvest now, decrypt later

Every path the system sets up between its own machines establishes keys with
**ML-KEM-1024** beside a classical exchange, so a recording is safe unless both the
classical and the post-quantum problem are broken:

- Native 9P/Styx transport (`Keyring->auth`): classical DH of 3072 bits or more
  **+** mutual ML-KEM-1024, combined via SHA-512, transcript-bound against active
  substitution (`docs/CRYPTO-MODERNIZATION.md` §10; `tests/pqauth_test.b`).
- login(6) version 3: the Diffie-Hellman EKE **+** ML-KEM-1024, both secrets and
  the password in the HKDF-SHA-384 key material.
- secstore: the PAK **+** ML-KEM-1024, both secrets and the verifier in the
  HKDF-SHA-384 key material.
- TLS in the core: SecP384r1MLKEM1024 alone.

An exception reaching a public server gets the hybrid where the server offers it
(SecP384r1MLKEM1024 first, then X25519MLKEM768) and classical key exchange
otherwise. sdg (styxbricks), dp9ik and TLS-PSK (9front) and the radios are classical
or pre-shared-key: a recording of them could be read by a future quantum computer.

The hybrid construction exceeds the CNSA 2.0 baseline (which permits PQ-only).

---

## 5. Gap resolution

| ID | CNSA 2.0 requirement | Resolution | Tracking |
|----|----------------------|------------|----------|
| **G1** | **ML-KEM-1024** (Cat 5) negotiated key exchange | **Closed.** The native transport uses ML-KEM-1024 alone (`libinterp/keyring.c` `Keyring_auth`, version 3); TLS in the core offers SecP384r1MLKEM1024 alone, and every TLS client and server offers or prefers it first (`appl/lib/crypt/tls.b`). No silent downgrade: a version 2 peer is refused. (`tests/cnsa_nodepair_test.sh`, `tests/host/tls_core_test.sh`, `tests/tls_cnsa_hybrid_test.sh`.) | INFR-329 |
| **G2** | **ML-DSA-87** (Cat 5) across all signing surfaces | **Closed, and enforced.** `createsignerkey` makes ML-DSA-87 and refuses anything else; `logind`, `signer`, `mkauthinfo`, factotum's `genkey` and `proto=sign`, the login client, auth(2) and `Keyring->auth` each refuse a key that is not ML-DSA-87 (§3.7). | INFR-330 |
| **G3** | LMS/XMSS (SP 800-208) firmware signing | **Resolved — Not Applicable** (§3.5): no firmware / in-system signed-image use case; compensating control is hardware (YubiKey) release signing, with ML-DSA-87 / SLH-DSA available. Accreditor to confirm the determination. | INFR-331 |
| **G4** | ML-KEM-1024 in **login(6)**, which issues every certificate | **Closed.** Version 3 runs ML-KEM-1024 beside the DH EKE, the seed masked under the password and the DH secret, proofs and session from both by HKDF-SHA-384; one suite; version 2 and the ChaCha20/ML-KEM-768 suite are refused (`appl/lib/login.b`, `appl/cmd/auth/logind.b`; `tests/login_test.b`, `tests/host/login_test.sh`). | — |
| **G5** | ML-KEM-1024 and SHA-384 in **secstore's PAK** | **Closed.** Version 5's exchange keeps the account's verifier and adds ML-KEM-1024 and SHA-384; version 6 alone is spoken, version 5 only to move an account from 4. The PAK's group stays the account's (2048 bits): the verifier is bound to it, so it is the hybrid's T and ML-KEM-1024 its Z (SP 800-56C rev. 2) (`tests/secstored_test.b`, `tests/secstore_crypto_test.b` *Pak5Vectors*, `tests/host/secstore_pak5_test.sh`). | — |
| **G6** | SHA-384 for **auth(2)'s confirmation** of the ssl algorithm | **Closed.** `infernode-auth 3` is HMAC-SHA-384 (`appl/lib/auth.b`; `tests/auth_algs_test.b`, `tests/auth_bind_test.b`). | — |
| **G7** | SHA-2 for the **native transport's hybrid combiner** | **Closed.** SHA-512 with the ML-KEM-1024 secrets first (`libinterp/keyring.c` `Keyring_auth`; `tests/cnsa_nodepair_test.sh`, `tests/pqauth_test.b`). | — |
| **G8** | SHA-384 for **signer(8)'s operator digest** | **Closed** for ML-DSA and SLH-DSA signers (`appl/cmd/auth/signer.b`, signer(8)). | — |
| **G9** | SHA-384 for the **stored secrets** made from passwords | **Closed.** An account's secret (keys(6)) is PBKDF2-HMAC-SHA-384 salted by its name; one of the old form is refused at login and set again with changelogin(8). secstore version 6: verifier and files' keys from a root of PBKDF2-HMAC-SHA-384, files SGCM3, second-factor slots under HMAC-SHA-384, moved at the next use. httpd(8)'s password lines `pbkdf2-sha384`, a `pbkdf2-sha256` line refused (`tests/host/httpd_auth_test.sh`). | — |
| **G10** | One policy for **TLS** | **Closed.** What TLS speaks is what its name space holds; the core binds CNSA's pieces alone (§3.9). | — |
| **G11** | The **TLS server** | **Closed.** `tls->server` has the CNSA hybrid (preferred), P-384 keys and signatures, and in the core serves the core's pieces alone (§3.9). | — |
| **G12** | CNSA's algorithms for **TLS certificates** | **Closed for CNSA 1.0's algorithms.** In the core a chain's signatures and CertificateVerify have only the core's schemes (RFC 9151 §5). ML-DSA in X.509 waits on CAs issuing it (§3.9). | — |
| **G13** | No setting that turns the above off | **Closed.** There was a CNSA mode (the host's `CNSAMODE`, a board's `cnsamode` card file, `/env/cnsamode`, `/env/cnsatls`): a machine started without it spoke the classical forms. It is gone. InferNode's own protocols have one form (§3.7); TLS speaks what the name space holds; the core is `/dis/lib/crypt` as built, with nothing bound and nothing run to make it so, and each exception is listed and checked (§3.9, §3.10). What that does not hold is in §3.10 and §3.11: it is the default of every program and a record that is checked, not a barrier to a program of the owner's that sets out to leave it. | — |

### 5.1 Why G4–G8, and what they break

G4–G8 were made to meet CNSA 2.0, not because each one answered a
present threat. The table says which did both, so that an accreditor
and an operator can each weigh them. CNSA 2.0 asks for quantum-resistant
public-key algorithms in all key establishment within a National
Security System, on NSA's transition timeline. It names no
password-authenticated exchange, and it does not exempt a protocol for
being confined to one host. An accreditor may still scope loopback
traffic as inside the boundary. A classical Diffie-Hellman exchange of
3072 bits is CNSA 1.0's transition algorithm, not CNSA 2.0's end state.

| Gap | Exposure in a deployment | Threat it answers | Driven by |
|-----|--------------------------|-------------------|-----------|
| G4 login(6) | logind listens on every interface where the auth service runs (`tcp!*!inflogin`: `appl/svc/auth.sh`, `lib/sh/srv`) | A recording of a login, kept until a quantum computer exists, gives the password by offline guessing (the session carries nothing else secret: keys and certificate are public, and the user's secret key never leaves the client). An active attacker with a quantum computer at login time, taking the signer's part, got every password; now it gets one guess | **Threat and compliance** |
| G5 secstore | secstored listens on `127.0.0.1` by default (`secstored.b`, `lib/sh/profile`); on the network only with `-a` | On loopback, nothing an observer does not already have by holding the machine. With `-a`, a recording plus a future quantum computer gives the password, and with it every file in the store (factotum's keys among them) | **Compliance** by default; **threat and compliance** with `-a` |
| G6 auth(2) confirmation | Every authenticated 9P connection | None: HMAC-SHA-256 is not weakened by a quantum computer | **Compliance** (CNSA 2.0's hash is SHA-384/512) |
| G7 transport combiner | Every authenticated 9P connection | None: SHA3-512 is a sound combiner | **Compliance** (CNSA 2.0 has SHA-3 only inside ML-KEM and ML-DSA) |
| G8 signer digest | The operator's comparison, out of band | None of note: 16 bytes are shown either way | **Compliance** |
| G9 stored secrets | A copy of a store (keyfs's file, secstored's directory, an httpd password file) | Grover's algorithm does not make SHA-256 weak here: a password-derived secret is as strong as the password. The one real gain is keyfs's: one unsalted SHA-256 a guess became 200000 HMAC-SHA-384 salted by the name | **Compliance**, and the keyfs store against offline guessing |

**Breaking changes, made on purpose.** None of these protocols negotiates down:

- `Keyring->auth` version 3: ML-KEM-1024, ML-DSA-87 key files over SHA-384/512,
  a group of 3072 bits or more. A node of version 2, or with a key file of another
  kind (Ed25519, a 2048-bit group, a SHA-256 certificate), is refused: its keys are
  made again with createsignerkey and getauthinfo.
- login(6) version 3, one suite: a signer and its clients must be updated together;
  an account secret of the old form is set again with changelogin(8).
- secstore version 6: secstored refuses versions 1, 3 and 4; an account at version
  3 or 1 is made again on the server; an older client cannot read a file written in
  SGCM3.
- auth(2) `infernode-auth 3`: an authenticated 9P connection between an updated
  node and an older one is refused.
- keysrv 3 (passwd(1)): the challenge names the form of the secret held; an older
  passwd is refused, saying so.
- httpd(8): `pbkdf2-sha256` password lines are made again with `svc/httpd/passwd`.

Each refusal tells the other end which version is spoken, or what to make again.
The project accepts these breaks now, while deployment is limited: one exchange
per protocol, with nothing to negotiate down to, gives an attacker nothing to
downgrade, leaves less to accredit, and is cheaper to establish before there are
fleets that depend on compatibility than after. The changelog's Security section
names each break.

**What they cost, measured in use.** Two nodes, each an emulator with
a root, home and keys of its own, driven at their consoles
(`tests/host/twonode_auth_test.sh`), and the login screen driven
headless, against the build before G4–G9 on the same host (x86-64,
JIT). Times run from the Enter that ends the password. The "CNSA" rows
were measured when the form now taken always was a mode; it is the form
every machine now has:

| Step | Before | After |
|------|--------|-------|
| Log in to a signer (`getauthinfo`), suite 1 | 0.05–0.07 s | 0.41–0.55 s |
| Log in to a signer, suite 2 (the one form now) | 0.10–0.16 s | 0.44–0.49 s |
| A wrong password refused | 0.05 s | 0.41–0.47 s (as long as a right one) |
| An account made (`changelogin`) | ≈0 s | 0.35–0.49 s |
| Authenticated mount (auth(2)) | 30 ms | 30 ms (56 ms with ML-KEM-1024, the one form now) |
| secstore unlocked by factotum | 0.16–0.18 s | 0.38–0.48 s |
| The login screen: keys in factotum | 0.31–0.34 s | 0.41 s |
| The login screen: Lucia running | 0.39 s | 0.81 s |
| First unlock of an account at version 4 (moved once) | — | 2.9 s |

Nearly all of it is the PBKDF2 of G9, paid once per login or unlock;
ML-KEM adds about 0.2 ms, and each protocol one round trip. Mounts and
everything after login cost what they did. A slower board pays the
PBKDF2 several times over.

## 6. Disposition

- CNSA 2.0 **algorithm primitives: complete** at Category 5 (FIPS 203/204/205/202; AES-256;
  SHA-384/512) — closes EPIC 3 acceptance item *"algorithm inventory documented."*
- CNSA 2.0 **parameters:** Met by default, through the name space — G1, G2 and G4–G13 Closed (G12 at CNSA
  1.0's certificate algorithms, §3.9), G3 Resolved as Not Applicable (§5).
- Remaining: the accreditor to confirm the G3 applicability determination (LMS/XMSS
  vs. SLH-DSA waiver); ML-DSA-87 certificates for TLS when CAs issue them (§3.9); a
  cryptographer's review of the masked-seed construction (§3.7); secrets still in
  a form that moves at its next use (§3.7); what the name space does not govern
  (§3.11), module signing among it.

## 7. References

- NSA, *Announcing the Commercial National Security Algorithm Suite 2.0* (CNSA 2.0).
- NIST FIPS 203 (ML-KEM), 204 (ML-DSA), 205 (SLH-DSA), 202 (SHA-3), 197 (AES), 180 (SHA-2).
- NIST SP 800-208 (Stateful Hash-Based Signatures: LMS/XMSS).
- RFC 9151 (CNSA profile for TLS).
- legacy(2), tls(2), `/lib/sh/core`, `tests/host/crypto_state_test.sh`.
- Implementation history: [`history/QUANTUM-SAFE-CRYPTO-PLAN.md`](../history/QUANTUM-SAFE-CRYPTO-PLAN.md),
  [`../../docs/CRYPTO-MODERNIZATION.md`](../CRYPTO-MODERNIZATION.md).
