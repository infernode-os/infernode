# Upgrading InferNode

What you have (keys, settings, prompts, the audit log, snapshots) is in
`~/.infernode` on your computer (on Windows `.infernode` in your user folder), not in the application. Installing a new
version replaces the application and leaves that directory alone.

## From 0.12.1

Install the new version and unlock with the same secret. There is nothing
to migrate:

| What | What happens to it |
|---|---|
| The keys under your login secret (secstore) | Opened as they are: 0.12.1 already keeps them in the form this version uses. You can go back to 0.12.1 with them too. |
| Settings, theme, prompts, saved sessions | Kept. A shipped prompt you have not edited follows the new version's. |
| The audit log | Goes on in place, in SHA-384. The older records still verify. |
| Snapshots | Begun again in a new store. The old one is kept beside it (`data.sha1`, `index.sha1`) and only 0.12.1 or older reads it. |

A copy first costs little. Quit InferNode, then:

```bash
cp -a ~/.infernode ~/.infernode.backup
```

Things some people will meet:

- **You connect InferNode machines to each other** (`listen -k`, `mount -k`,
  `cpu`, a remote LLM, a shared secstore). Upgrade both ends together: an old
  and a new one refuse each other. The certificates made by 0.12.1 are refused
  too: on the signer run `auth/createsignerkey`, then `getauthinfo` for each
  user and machine. This does not touch the keys in secstore. (Certificates
  0.12.1 made with `CNSAMODE=1` set, signer's key and all, are taken as they
  are.)
- **You turned snapshots on.** Look at
  `~/.infernode/usr/inferno/snapshots/log`. In releases to 0.12.1 the first
  snapshot could wait for good and never be recorded; if there is no log, there
  are no snapshots. This version makes them.
- **A key is said not to be taken.** This version refuses a key with a control
  character in it. It is not thrown away: it is kept, encrypted, in the
  account's file `factotum.refused`. Read it with
  `auth/secstore p factotum.refused` and add the key again without the
  character.
- **You edited `~/.infernode/usr/inferno/lib/profile`.** This version runs it at
  login, which 0.12.1 did not. If it still ends by halting InferNode, as the
  file first put there did, it is renamed `profile.old.<date>` and not run, and
  a message says so. Put your additions in the new `profile`.
- **You serve pages with `httpd` and passwords.** Lines of `pbkdf2-sha256` are
  left out: make them again with `svc/httpd/passwd`.

## From 0.11 and 0.12.0

The same. An account of 0.11 is moved to the new form at the first unlock,
with the same secret.

## From 0.10 or older

Go through 0.12.1: install it, unlock once, quit, then install this version.
If you set `CNSAMODE=1`, start 0.12.1 without it that once: with it, 0.12.1
does not move the account either.
This version does not speak the key exchange those accounts use; it says so
and leaves the account as it was. Do not make a new account over the old one:
the keys are in the old one.

## A Raspberry Pi card

Writing a new image replaces the whole card, your `usr` directory with it, and
that is where the keys are. Before writing it, put the card in another computer
and copy `usr` off; afterwards copy it back over the new card's. This has not
been tried by a test: keep the copy (or the old card) until you have unlocked.

## What is tested

`tests/host/upgrade_test.sh` takes the published 0.12.1 Linux or macOS package, makes a
user's home with it at its login screen, starts the new version on that home,
and compares every key and file; then goes back to 0.12.1; then an account of
0.10 by way of 0.12.1. CI runs it on every change, and the release jobs run it
on the Linux packages and on `InferNode.app` themselves, which are not published
if it fails. Windows and the Raspberry Pi keep the same files and are not run
by it, nor is an account with a security key as its second factor.
