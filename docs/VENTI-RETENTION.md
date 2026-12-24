# Venti: encryption and retention

Venti never removes a block. That is right for an archive and wrong for
data that must not be kept: personal data past its purpose, records past
their schedule, anything a court may ask for because it still exists.
It also stored everything readable by whoever has the disk, tape or disc.

One mechanism answers both. **A block is encrypted before it is stored,
under a key that belongs to a retention class and a period. Destroying the
key is what expires the data**, on every copy of it, write-once media
included.

## The name space

    ventisrv -w 'tcp!127.0.0.1!17034' ...     # the store: no change          have
    mount {auth/factotum} /mnt/factotum       # the machine's own secret      have
    mount {2fa provider}  /mnt/2fa            # a person's key                have (hosted)
    ventikeys=$infhome/ventikeys              # the keys, outside /usr        new
    mount {vacfs -k vac:score} /n/old         # an old archive                new: -k

    ; ventikeys class daily 30 60
    ; vacput -k daily /usr/me
    ; ventikeys expire -y

The missing piece was a place to encrypt. It is the client's session
(venti(2)), so vacput, vacget, vacfs and any later archiver share it, and
the server, the protocol and every existing store are unchanged. A proxy
in front of ventisrv would have needed no change to the clients, but a
client checks that a block's score is the hash of what it asked for, and a
proxy's plaintext would never match.

## What protects against what

| Who has | Can |
|---|---|
| The store, or a tape, disc or mirror of it | See block lengths, types, key ids, times, and which blocks are equal. Not read, nor test a guess at a block's contents |
| The store's server | Also refuse or lose blocks. Not change one: each is checked against its score, and again by its tag |
| The store and the ring's file | The same: the keys in the file are encrypted |
| The store, the ring and the machine, logged in | Read the archives of the current period, and those written while they have it. Not earlier ones (once the ring has changed since), nor any of a class of period 0 |
| An older copy of the ring as well | No more: the machine's secret is new each period |
| The store, the ring and a person's key (YubiKey, recovery key) | Read everything not destroyed |
| The above, after a key is destroyed | Not read what it sealed, unless an old copy of the ring survives |

**Quantum computers.** The one public-key piece is ML-KEM-1024, which each
key is sealed to. It, AES-256, SHA-384 and HMAC-SHA-384 are CNSA 2.0's
algorithms, and this matters more than for a session: a disc can be copied
today and attacked in thirty years.

**The construction** is in venti(2), "Sealed blocks", exactly enough to
write it again; `tests/host/venti_seal/model.py` does, and the test's known
answers are its. Each distinct plaintext has an AES key and nonce of its own,
made from a keyed hash of it, so no nonce is used twice and equal blocks are
still stored once within a key. It is our composition of standard parts,
**not a standard mode and not independently reviewed** (another of our own
sessions read the description and found no break). Keys are derived with HKDF-SHA-384
(RFC 5869). On opening, the hash is made again and compared: GCM's tag
alone does not tie a block to one key, so whoever held two classes' keys
could make a block that opens to different bytes under each. The keyed hash is
over the block's type and its whole plaintext, under a key separate from the
encryption key, and is cut to 256 bits. The 96-bit GCM nonce is not relied on
to be unique: two blocks could share one only if they also shared the 256-bit
AES key made beside it.

## What it costs

- **Lose the keys and the data is lost.** `ventikeys init` prints two recovery
  keys, once. The ring's file must be kept as well, and kept current.
- **Duplicates are stored again for each key.** A tree archived daily under
  `class daily 30 60` is stored whole once a month, not once ever.
- About 3 KB in the ring for each key not destroyed: a class of period 0
  archived every hour and kept a year is 28 MB, near the most a ring may be.
- 72 bytes a block, and about 34 µs to seal and as long to open 8 KB (x86-64).
- Sealed blocks do not compress (`ventisrv -c` gains nothing).

## Restoring on a blank machine

Three things are needed: the store (or a copy of it), the archive's score,
and the keys. The keys are the ring's file **and** something that opens it: a
recovery key, or a YubiKey given a slot. A recovery key alone opens nothing. A ring gains a key each period, so a copy
made in January does not read what was archived in March.

    ; ventikeys=/n/usb/ventikeys
    ; ventikeys recover        # type a recovery key
    ; ventikeys unlock         # or touch the YubiKey
    ; mount {vacfs -k vac:score} /n/old

So the ring needs a second home: another machine or a USB stick, replaced
whenever `ventikeys ls` shows a new key. It is encrypted, so the second home
need not be trusted to keep it secret. It must be trusted to forget: it holds
one current copy, not a history, or expired keys come back. **Nothing makes
that copy yet, and nothing warns when it is old.** It is the first thing to
settle before anything is sealed by default.

## What opens the ring

Each key is sealed to the ring's public key (ML-KEM-1024), so the machine can
make and store one with nobody there. The private key is in the ring,
encrypted under a secret that is in no file: it is wrapped once in each *slot*
(keyslot(2)), a recovery key's or a security key's (`ventikeys slot add`).
There are always at least two. A slot is added or taken away without touching
the archives.

The machine also keeps the current period's key under a secret of its own, in
factotum, so the latest archives are written and read back unattended. When
the period has ended that goes, and the secret with it, at the next archive that
needs a new key or the next `ventikeys expire`; a machine that stops archiving
and never runs `expire` keeps its last key. A class with a period of 0
leaves nothing at all: each archive has a key the machine never keeps, for a
recorder that may be stolen.

`ventikeys unlock` lets this machine read everything for ten minutes. factotum
holds the secret and never saves it (`save=no`, factotum(4)).

A slot names the directory whose `derive` it asks, so whatever serves those
files can open it: a YubiKey at `/mnt/2fa` today, a phone when one serves
them. What the device gives is mixed with a part kept in the slot, so neither
opens it alone. Nothing falls back from one slot to another unasked.

There is no panel for it in Settings: nothing uses a ring unless it is set up
by hand. The panel comes with sealed snapshots (stage 2).

## What it does not promise

- **A slot taken away still opens older copies of the ring.** If a security
  key or recovery key was stolen along with such a copy, archive again under a
  new ring.

- **Backups of the ring undo it.** So the ring is not under `/usr`, which
  snapd(8) archives, and must not be in a backup (Time Machine, say) kept
  longer than the shortest class.
- **The disk the ring is on.** The old file is replaced, not overwritten, and
  overwriting proves nothing on an SSD. Someone with that disk and the ring's
  secret might recover a destroyed key. Copies of the store elsewhere are not
  affected.
- NIST SP 800-88r2 accepts destroying keys as sanitization under conditions:
  every copy of the key gone, validated modules for US federal use, and
  caution where data must stay secret for decades. Ours are not validated
  modules. Whether it counts as erasure for a given regulator is a question
  for a lawyer; European guidance treats encrypted personal data as still
  personal data while it can be decrypted.
- Archives already stored without `-k` stay readable. The way out is to
  archive what is still wanted again with `-k` in a new store, then destroy
  the old one.
- A hold keeps a class's whole period, not one person's files. Erasing one
  person's data early needs them to have a class of their own.

## Stages

**Now.** `vacput -k`, `vacget -k`, `vacfs -k`, `ventikeys`. Nothing uses them
unless asked.

**Next**, each a change to what a machine does by itself, so the
maintainer's decision:

1. The ring's second copy (above).
2. snapd: `-k class`, `ventikeys` set in the login profile, and the class's
   days in Settings' Snapshots panel. Until then snapshots are not encrypted.
3. The audit payload store (auditprov(2)), which has prompts and tool results
   in it: a class, and the ring outside `/usr/inferno/audit`.
4. `ventikeys expire` run daily and its list shown, `-y` staying a person's.

**Only if**

- Destroyed keys must be proof against the ring's own disk: the ring's secret
  in hardware that can forget it.
