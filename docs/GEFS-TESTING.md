# gefs: what has been tested, and what has not

A record, so that nothing here is run again for want of knowing it was done. Add a row when you run something; say which commit, and what it found. The file system itself is [gefs(4)](../man/4/gefs).

Run one of these again when the code it covers has changed, not before a release "to be sure": CI runs the first table on every change.

## In CI (`tests/host`)

| test | what it holds gefs to | time |
|---|---|---|
| `gefs_test` | files, directories, snapshots, a restart; the check at each step | seconds |
| `gefs_tree_test` | the tree against a model, through fills and mass removes, with 16 KB blocks and with 4 KB ones for more levels | 11 s |
| `gefs_flush_test` | 6 device flushes a commit, and none between commits | seconds |
| `gefs_hostsync_test` | the host is given the writes and flushes in gefs's order; a failed flush leaves it read only; a big write is flushed as it goes | seconds |
| `gefs_full_test` | a full disk refuses writes, commits, can be emptied, and gives its room back; with a snapshot holding it too | under a minute |
| `gefs_damage_test` | flipped, zeroed and swapped blocks, unreadable blocks, failed and short writes: never wrong data, nothing synced is lost | 10 s for 40 cases |
| `gefs_crash_test` | simulated power cuts, with torn blocks | 2 s a cut |
| `gefsroot_test` | installing a root on gefs | seconds |
| `gefs_hash_test` | the block hash against 9front's | seconds |

More cases than CI's: `GEFS_SEED=1000 GEFS_CASES=300 tests/host/gefs_damage_test.sh`, `GEFS_SEED=1000 GEFS_CUTS=100 tests/host/gefs_crash_test.sh`. Use seeds not in the tables below.

## By hand

| test | how | last run |
|---|---|---|
| 9front reads and writes our disks, and we its | `tests/interop/gefs_9front.py 9front-NNNNN.amd64.iso` (qemu; 2 min) | 2027-01-01, 19 of 19, 9front 11952 |
| hours of gefs alone: clients, snapshots, full disks, kills | `tests/soak/gefs_soak.py --hours 12 --dir /dev/shm/gefssoak --log DIR` | see Soaks |
| a light load beside everything else on a board | `tests/soak/soak.py --scratch fs=PART` ([SOAK.md](SOAK.md)) | see Soaks |
| speed | `disk/fsbench dir` | see Speed |

## Done

Commits are on `fix/gefs-hdd-flushes` (`a7a02af4d`, `502576c88`), `test/gefs-full-and-damaged` (`00fbf0b4b`) and `fix/gefs-lost-messages` (the tree's fix: "T" below).

### Lost files: found by the soak, 2027-01-02

**Before T, gefs could lose files with no error, and a check said ok.** When removes emptied the only child of a pivot, the pivot was dropped as empty, along with the newer messages it had just taken from its parent: files and directories made at about the same time as many others were removed.

**9front loses files the same way** (11952, stock, in qemu, 2027-01-02). A C program makes and removes runs of 20000 to 50000 files in two directories, and a few in a third between them, and looks that those are there: of four runs, three lost some: seed 2 after 363926 operations (two of the three files), seed 3 after 498086 and seed 4 after 506699; with no error, and after seed 2's `gefs -c` said ok. Built with 4 KB blocks (`Lgblk` 12, nothing else changed) its server died instead, after about 110000 to 130000, at "missing insert". It is rare with plain file operations: about one in a million here, on our code before T, with runs that long, and not seen in 1.8 million with runs under 20000.

The same fix in 9front's C cures it there: 1313047 and 1266746 operations with 4 KB blocks (seeds 1 and 2), and 1187995 as shipped (seed 2), stopped with nothing lost. These were stopped by the clock, so the check was not run after them; it was ok after a short run. The program, the patch and a report to 9front are in `tests/interop/9front-gefs-lost`. **The report had not been sent on 2027-01-02.**

The check now looks for directories whose name, or way up, is lost (`gefs_tree_test` holds it to that): it says not ok of the soak's disk, which it had passed. A plain file's name leaves nothing to miss it by.


The soak's three clients each lost a directory they had just made, 1.7 h in. On that disk the directories' parent records and files were there, and their names were not. `gefs_tree.b` then lost a key in 6 of 10 runs of a minute, and seeds 4 and 7 do within 30000 operations. Since T: those seeds, 10 runs of about 190000 operations, and seeds 101-107 at 170000 with both block sizes, lose nothing. A fuzzer of small scattered changes alone had not found it in 1.4 million.

### Simulated power cuts

| date | code | cuts | result |
|---|---|---|---|
| 2027-01-01 | `a7a02af4d` | 132: seeds 1-40, 101-140, 201-240 with a longer workload that fills log blocks (49 to 64 of them); 501-512 as in CI | all recover |
| 2027-01-01 | `502576c88` | 120: seeds 301-340, 401-440, 501-540, the longer workload | all recover |
| 2027-01-01 | `00fbf0b4b` | 72, on 192 MB disks that had filled | all recover |
| 2027-01-02 | T | 44: seeds 601-622, 701-722 | all recover |
| 2027-01-01 | the same with `tailstage` disabled, as a control | 40 | 5 fail, so the test does see torn logs |

These take the drive to honour a flush. **No real power cut has been done.**

### Damaged and failing disks

2027-01-01, `00fbf0b4b`: seeds 1-63, 1000-1349 and 1200-1449, and 60 cases of an earlier form of the test. Nothing wrong in gefs. In one (1286) the disk refused its writes from the start and gefs would not mount it, which is as it should be; the test's rule was corrected.

### 9front

2027-01-01, `00fbf0b4b` with 9front 11952 (amd64), 512 MB disks: each side checks, reads, changes and snapshots the other's disks, and deletes the other's snapshots; 609 files, among them 60 MB, empty, long and UTF-8 names, and the users file. No difference found; and again with T on 2027-01-02. **Not tried:** a disk left by a power cut on the other side, a full disk, one over 512 MB.

### Soaks

| date | where | length | result |
|---|---|---|---|
| 2026-11-13 | Pi 5, 1 GB of NVMe, `soak.py` (`pi5-20261113-0902`) | 24 h | 2 gefs and 1 kfs failures: the harness's, see below |
| 2026-11-16 | the same (`pi5-20261116-1608`) | 48 h | 94 of 94 cycles |
| 2026-11-18 | the same (`pi5-20261118-1907`) | 48 h | 94 of 94 cycles |
| 2027-01-01 | x86-64 host, 1 GB in tmpfs, `gefs_soak.py`, `00fbf0b4b` | 5.6 h | nothing wrong in gefs: 260 times full, 2471 snapshots, 413 checks in use, 5 kills, 11 offline checks. Ended by a fault of the script: its three clients died at the first full disk of each stretch, so this was not a test of clients beside a full disk |
| 2027-01-02 | the same, the script corrected | 1.7 h | **found the lost files**, above |
| 2027-01-02 | the same, with T | 12 h | RUNNING: to be filled in |

**The failures of 2026-11-13 were not gefs's.** At 18:02 the network went, and `soak.py` held its loads again over new sessions while the old ones went on running: from then on there were two of each, and the cycle counts in `soak.log` go back and forth between them (18, 2, 19, 20, 3, 4, 21). The second load's setup reamed the same partitions and started second servers on them, under the first's. Two servers on one disk wreck it, as gefs(4) says. kfs's log has its second ream, then tag errors; gefs's ends with `file system read only`. Done again on purpose on 2027-01-01: with a second ream and server on the disk, gefs went read only with the same message in the second cycle; one server alone ran the same ten cycles clean. `soak.py` has kept to one instance since `b0d9873cf` and `b55982b34` (2026-12-04). The saved failures did not say what had failed, as only their last 2000 bytes were kept; they now keep their first lines too.

### Speed

On a 5 TB 2.5" USB hard disk (WD50NMZW, 5400 rpm, almost certainly shingled), gefs in a 16 GB file on ext4, with the drive's flushes turned on (below). Ranges are of two runs.

| | before (`46a7eb266`) | after (`502576c88`) | kfs |
|---|---|---|---|
| copy 256 MB, and sync | 18.6-19.5 s | 10.5-12.0 s (`a7a02af4d`) | - |
| 20 small commits | 27.0-29.6 s | 9.9-11.2 s (`a7a02af4d`) | does not flush |
| 2400 MB written, with small creates and stats meanwhile | 122 s (one run) | 63-64 s | - |
| longest wait in that | 1.8 s | 1.5-1.7 s | - |
| cold read of 256 MB after 16000 scattered overwrites | - | 135 s (`a7a02af4d`) | 4.7 s |

- kfs never flushes the device, so its write times are not of data that is on the disk.
- The slow read is copy on write on a disk that seeks: blocks lie in the order they were written. Files written once are 98% in order. Keep databases and disk images off gefs on a hard disk.
- Small creates were 261/s in one run of `a7a02af4d`, against 724-1073 before, and have not been measured since.
- On the Pi 5's NVMe, 2026-11: 18.2 MB/s written in order, kfs 21.7. Not measured since the changes.

venti and vac on the same disk: 334 MB put in 14.3 s, again in 8.8 s for 847 bytes more, got back cold in 7.2 s, all the same.

**A USB disk may get no flushes at all.** This one's bridge does not report its cache, so Linux takes it to have none (`cache_type` is `write through`) and drops every flush, while fsync succeeds: 150 syncs, none reached it, 0.10 ms each; 24.6 ms each once `temporary write back` is written to `/sys/class/scsi_disk/*/cache_type`. Until then a power cut can damage gefs, and ext4, there. Look at the flush count in `/sys/block/sdX/stat` before believing any timing or power-cut test.

## Not done

1. Real power cuts, on the Pi 5's NVMe and on a hard disk that may be lost.
2. A soak with the root on gefs.
3. Any of the 2027-01 changes on a board, on a raw hard disk, or on macOS.
4. Large disks (the most so far is 16 GB), millions of files, thousands of snapshots.
5. Deleting a file of many GB on a nearly full disk while a snapshot holds it: gefs may run out of room part way, and then says how much was lost.
6. What 9front's section above lists.
7. How fast realistic use fragments files on a hard disk.
