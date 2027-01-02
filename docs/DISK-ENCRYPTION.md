# Encrypted volumes

`disk/crypt` keeps a disk, a partition or a file encrypted and serves it in
clear, as one file, to whatever would have used the device. The manual is
diskcrypt(4); the format is in diskcrypt(2). This page says what it is for,
what it protects against, and what is not built yet. The design it comes
from is issue #1609.

    mount {2fa provider}        /mnt/2fa      # a person's key          have (hosted)
    disk/gefs -M main:/n/data '#S/nvme0p3'    # gefs on the volume      have
    mount {disk/crypt '#S/sdU0.0/data'} /n/crypt   # or the volume as a file, for anything else   have

    ; sh -n /lib/sh/volumes new '#S/nvme0p3' /n/data   # prints two recovery keys
    ; disk/crypt slot add -r '#S/nvme0p3' yubikey      # a security key opens it
    ; disk/crypt keep -r '#S/nvme0p3'                  # or: it opens at login

volumes(8) keeps the list of a user's volumes; the login opens the ones
whose key factotum keeps and waits, in the background, for a security
key for the others that have a slot for one.

## Where each kind of storage stands

| Storage | Protection |
|---|---|
| A data disk or partition on a board; a file used as a disk | `disk/crypt`, with any file system on it |
| Venti archives | Sealed blocks (`vacput -k`, VENTI-RETENTION.md), which also expire: snapshots once Settings is asked to encrypt them, and copies of the store and its keys elsewhere by offsite(8). The store's own files can sit on a volume as well |
| secstore, factotum's key file | Their own AES-256-GCM, as before |
| A hosted machine's `~/.infernode` | The host's disk encryption (FileVault, BitLocker, LUKS). The host's own programs are expected to reach those files, so InferNode does not encrypt them a second time. `sh /lib/sh/hostcrypt` asks the host whether it is on, and the security check reports it (DISK-HOST) |
| A board's boot partition | In clear: the firmware must read it. Nothing secret belongs there |
| The disk a board keeps its users on | A gefs on a volume, named in `rootpath`, opened by a password at boot (below) |

## Who can read what

| Who has | Can |
|---|---|
| The device, off or locked | Nothing: not names, sizes or contents. They see which 4096-byte units changed between two looks |
| The device and a recovery key, or a security key and its PIN | Everything |
| The device, if a password slot was added | Try passwords against it, about two a second a processor, for as long as they have it: such a volume is as strong as its password |
| The machine, running, volume open | Everything the user can |
| The machine, off, with `disk/crypt keep` used | Whatever factotum's own protection allows: the volume's key is saved with factotum's keys |
| Write access to the device, more than once | Turn blocks into noise, or put old ones back. They cannot read it or choose what it decrypts to |

## Choices made, and why

- **XTS-AES-256** (NIST SP 800-38E). AES-256 is CNSA 2.0's cipher and is
  not weakened below 128 bits by a quantum computer; nothing here is
  public-key. XTS is the mode storage standards name, it keeps a sector its
  size, and a power cut leaves a unit no worse than it would be in clear.
- **A layer under the file system**, not inside gefs: one mechanism for every
  file system, and gefs's disk format stays 9front's.
- **A Limbo module, and a file server over it**, not kernel code: the same
  on a host and a board.
- **At least two slots**, each tried when it is made, so that one lost key
  does not lose the disk.
- **Two copies of the header**, at the start and the end, each checked with
  the key, written one after the other.
- **Nothing is tried that was not asked for.** A volume opens by a security
  key, by a recovery key, by a password if a slot was made for one, or,
  only if its owner ran `disk/crypt keep`, by a key factotum holds. There is no falling back from one to another.
- **A password only if asked for.** No volume has a password slot unless
  its owner adds one: a password can be guessed at by whoever has the
  device, and a recovery or security key cannot. PBKDF2-HMAC-SHA-384
  (SP 800-132), 200000 iterations, at least 8 characters (SP 800-63B).
- **No conversion in place.** Make a volume and copy to it.

## What it costs

Measured on one x86-64 machine with AES instructions, hosted, 16K blocks
(`disk/fsbench`; the machine was busy, so read them against each other):

| | Sequential write | Sequential read |
|---|---|---|
| gefs on a plain file | 28 MB/s | 47 |
| gefs on a volume it opens itself | 24 | 47 |
| gefs on `disk/crypt`'s file | 18 | 30 |

XTS itself runs at 300 MB/s to encrypt and 700 to decrypt there, and a
program that loads diskcrypt(2) reads a volume at 265 MB/s. So gefs
opens a volume itself, in its own process, and loses a seventh of its
write speed and none of its read speed. Anything else uses the file
`disk/crypt` serves, which costs what any file server in Limbo costs: a
request and a reply through a pipe.

That cost was a quarter of a millisecond a request when this was first
measured, whatever its size (memfs(4), which encrypts nothing, read at
21 MB/s), because a Prog back from a system call in the hosted emulator
waited for three changes of host thread to have the VM again. It is now
none where nothing else is ready (`tests/host/vm_handoff_test.sh`), and
the file's path went from 12 and 20 MB/s to the 18 and 30 above.

In the constant-time C that a Pi 3, a Pi 4 and a Zero 2 W use, XTS runs at
about 70 MB/s on this processor and will be less on theirs. Measure on the
board (`disk/fsbench`).

## A board's own disk

A board takes its `/usr`, and with it its keys, from the first source
its card's `rootpath` names that has one. That source can be a gefs on
an encrypted volume:

    ; disk/crypt init '#S/nvme0p3' > /tmp/keys      # two recovery keys: write them down
    ; {sed 1q /tmp/keys; echo 'the password'} | disk/crypt slot password -r '#S/nvme0p3' boot
    ; sed 1q /tmp/keys | disk/gefs -K -r inferno '#S/nvme0p3'
    ; echo 'gefs nvme0p3' > /n/dos/rootpath; echo local >> /n/dos/rootpath

At the next boot the console says the disk is an encrypted volume and
asks for its password, echoing nothing, three times at most. Nothing
that keeps a key is running yet (factotum and its secstore are on the
disk being opened), so it is a password's slot that opens it. With no
password given, or three wrong ones, the disk stays locked and the
machine comes up on its card, where a recovery key can be used by hand.

A machine that must restart with nobody there cannot have its disk
locked by something a person types. Leave its disk in clear and keep
its secrets in a volume that a person opens when they are there, or
accept that it waits for one.

To change the password, add a slot for the new one and take the old
one away (`disk/crypt slot password`, `disk/crypt slot rm`), opening the
volume by a recovery key or the old password. `sh /lib/sh/hostcrypt`
says `on volume <device>` when the machine's files are on such a disk
and `off` when they are in clear; the security check (DISK-HOST) and
Settings' Disks panel report it.

The prompt is at the console: the serial line, or the screen's text
with a keyboard. `tests/host/cryptroot_board.py` boots it under QEMU;
it has not been run on a board.

## Not built yet

1. A board's boot card itself. Its firmware, kernel and the system's
   trees are read by the boot ROM and the kernel before anything can be
   opened, and stay in clear; they are the same for everyone. What is
   a user's is on the encrypted disk (below). A Wi-Fi password in the
   card's `wifi` file is in clear: join with wifi(1), which keeps the
   key in factotum, on the encrypted disk, and remove the file.
2. Opening and locking a volume from Settings while a session runs: a
   mount made there is Settings' own. Settings' Disks panel lists the
   volumes, says whether each opens at login, adds and removes their
   keys (a recovery key, a security key, a password) and makes a new
   one; a volume is opened at login, or in a shell.
3. A faster constant-time AES for processors without AES instructions, if
   the measurements on the boards ask for it.
4. The host's disk encryption is asked about on macOS and Windows by
   commands that have not been run there yet.
