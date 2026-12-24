# Encrypted volumes

`disk/crypt` keeps a disk, a partition or a file encrypted and serves it in
clear, as one file, to whatever would have used the device. The manual is
diskcrypt(4); the format is in diskcrypt(2). This page says what it is for,
what it protects against, and what is not built yet. The design it comes
from is issue #1609.

    mount {2fa provider}        /mnt/2fa      # a person's key          have (hosted)
    mount {disk/crypt '#S/nvme0p3'} /n/crypt  # the volume, in clear    have
    disk/gefs /n/crypt/data                   # any file system on it   have

    ; disk/crypt init '#S/nvme0p3'        # prints two recovery keys
    ; disk/crypt slot add -r '#S/nvme0p3' yubikey
    ; disk/crypt '#S/nvme0p3'             # touch the key

## Where each kind of storage stands

| Storage | Protection |
|---|---|
| A data disk or partition on a board; a file used as a disk | `disk/crypt`, with any file system on it |
| Venti archives | Sealed blocks (`vacput -k`, VENTI-RETENTION.md), which also expire. The store's own files can sit on a volume as well |
| secstore, factotum's key file | Their own AES-256-GCM, as before |
| A hosted machine's `~/.infernode` | The host's disk encryption (FileVault, BitLocker, LUKS). The host's own programs are expected to reach those files, so InferNode does not encrypt them a second time |
| A board's boot partition | In clear: the firmware must read it. Nothing secret belongs there |
| The disk a board starts from | Not yet (below) |

## Who can read what

| Who has | Can |
|---|---|
| The device, off or locked | Nothing: not names, sizes or contents. They see which 4096-byte units changed between two looks |
| The device and a recovery key, or a security key and its PIN | Everything |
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
  key, by a recovery key, or, only if its owner ran `disk/crypt keep`, by a
  key factotum holds. There is no falling back from one to another.
- **No conversion in place.** Make a volume and copy to it.

## What it costs

Measured on one x86-64 machine with AES instructions, hosted, 16K blocks:

| | MB/s |
|---|---|
| XTS alone, in C's own test | 300 encrypt, 700 decrypt |
| The volume read by a program that loads diskcrypt(2) | 265 |
| The same written | 130 |
| The volume read through `disk/crypt`'s file | 34 |
| gefs on the plain file: sequential write, read | 28, 44 |
| gefs on `disk/crypt`: sequential write, read | 12, 20 |

So the cipher is not what costs. A file server written in Limbo, mounted
on a pipe, costs some 350 microseconds a 16K message on this machine
(memfs(4), which encrypts nothing, reads at 21 MB/s), and gefs under
`disk/crypt` runs at about half its speed for it. That is to be put right
before a volume is anyone's default: by making that path cheaper, which
every file server would gain from, or by having gefs load diskcrypt(2)
itself. Small files and directories are unchanged (within a tenth).

In the constant-time C that a Pi 3, a Pi 4 and a Zero 2 W use, XTS runs at
about 70 MB/s on this processor and will be less on theirs. Measure on the
board (`disk/fsbench`).

## Not built yet

1. A panel in Settings: a volume's state, its slots, adding a key, keeping
   and forgetting.
2. A slot opened by a password, so that the login screen's one prompt opens a
   volume on a machine with no security key.
3. The security check saying whether a hosted machine's disk is encrypted.
4. The disk a board starts from: its key has to be had before the system is
   up.
5. The cost of the file server's path (above).
6. A faster constant-time AES for processors without AES instructions, if
   the measurements ask for it.
