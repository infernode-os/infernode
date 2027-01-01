import io.infernode.ExtractedTree;

import java.io.ByteArrayInputStream;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/*
 * ExtractedTree on a host's JVM, as AssetExtractor uses it: the files
 * of an "APK" are written over a tree (overwrite, as copyAssetTree
 * does), then removeStale and writeManifest.  See ../android_extract_test.sh.
 */
public class ExtractCheck {
    static int bad;
    static File root;

    static void put(String rel) throws Exception {
        File f = new File(root, rel);
        f.getParentFile().mkdirs();
        Files.write(f.toPath(), rel.getBytes(StandardCharsets.UTF_8));
    }
    static boolean has(String rel) { return new File(root, rel).exists(); }
    static void check(boolean ok, String what) {
        System.out.println((ok ? "PASS: " : "FAIL: ") + what);
        if (!ok) bad++;
    }
    /* one launch after an install: what AssetExtractor does */
    static List<String> extract(String... files) throws Exception {
        Set<String> shipped = new HashSet<>(Arrays.asList(files));
        for (String f : files)
            put(f);
        List<String> gone = ExtractedTree.removeStale(root, shipped);
        ExtractedTree.writeManifest(root, shipped);
        return gone;
    }

    public static void main(String[] a) throws Exception {
        root = new File(a[0], "inferno-root");
        File outside = new File(a[0], "outside");
        outside.mkdirs();
        Files.write(new File(outside, "precious").toPath(), new byte[]{1});

        /* a tree an old build extracted: no record of what it wrote */
        String[] old = {
            "dis/sh.dis", "dis/lib/crypt/group/secp384r1mlkem1024.dis", "dis/lib/crypt/group/x25519.dis",
            "dis/lib/crypt/suite/chacha20-poly1305-sha256.dis", "dis/auth/proto/p9sk1.dis",
            "dis/veltro/tools/oldtool.dis", "dis/gone/only.dis", "lib/sh/profile", "lib/sh/retired",
            "usr/inferno/secstore/KEEPDIR", "tmp/KEEPDIR",
        };
        for (String f : old)
            put(f);
        /* and what its user has made since */
        put("lib/speech/models/fetched.bin");
        put("usr/inferno/keyring/default");
        put("usr/inferno/dis/mine.dis");
        put("tmp/scratch");

        /* the upgrade: the legacy pieces, a protocol and a tool are no longer shipped */
        List<String> gone = extract("dis/sh.dis", "dis/lib/crypt/group/secp384r1mlkem1024.dis",
            "dis/lib/crypt/suite/aes-256-gcm-sha384.dis", "dis/veltro/tools/read.dis",
            "lib/sh/profile", "lib/sh/core", "lib/sh/dropped", "mnt/llm/KEEPDIR",
            "usr/inferno/secstore/KEEPDIR", "tmp/KEEPDIR");
        check(!has("dis/lib/crypt/group/x25519.dis") && !has("dis/lib/crypt/suite/chacha20-poly1305-sha256.dis"),
            "no record: a cryptographic piece the new APK does not ship is removed from dis/");
        check(!has("dis/auth/proto/p9sk1.dis") && !has("dis/veltro/tools/oldtool.dis"),
            "no record: a protocol and a tool it does not ship are removed");
        check(!has("dis/auth") && !has("dis/gone"), "a directory that leaves empty is removed");
        check(has("dis/sh.dis") && has("dis/lib/crypt/group/secp384r1mlkem1024.dis") && has("dis/veltro/tools/read.dis") && has("lib/sh/core"),
            "what the new APK ships is there");
        check(has("lib/speech/models/fetched.bin") && has("usr/inferno/keyring/default") && has("usr/inferno/dis/mine.dis") && has("tmp/scratch"),
            "the user's files in lib/, usr/ and tmp/ are left");
        check(has("lib/sh/retired"), "no record: outside dis/ nothing is removed (it cannot be told from the user's)");
        check(gone.size() == 5, "five files removed: " + gone);
        check(ExtractedTree.readManifest(root) != null && ExtractedTree.readManifest(root).contains("lib/sh/dropped"),
            "the extraction is recorded");

        /* the user's since, some of it where the app's files are */
        put("lib/veltro/tools/mine.txt");
        put("dis/mine.dis");
        /* the next upgrade drops a file of lib/ and a mount point, with a record this time */
        gone = extract("dis/sh.dis", "dis/lib/crypt/group/secp384r1mlkem1024.dis",
            "dis/lib/crypt/suite/aes-256-gcm-sha384.dis", "dis/veltro/tools/read.dis",
            "lib/sh/profile", "lib/sh/core", "usr/inferno/tmp/KEEPDIR", "tmp/KEEPDIR");
        check(!has("lib/sh/dropped") && !has("mnt"), "a record: a file of lib/ and a mount point no longer shipped are removed");
        check(has("dis/mine.dis") && has("lib/veltro/tools/mine.txt") && has("lib/speech/models/fetched.bin") && has("lib/sh/retired"),
            "a record: a file the app never shipped is left, in dis/ too");
        check(has("usr/inferno/secstore/KEEPDIR") && has("usr/inferno/keyring/default"),
            "nothing under usr/ is removed, though an APK shipped it and no longer does");
        check(gone.size() == 2, "two files removed: " + gone);

        /* a record that names what is not the app's: nothing outside the tree goes */
        Files.write(new File(root, ExtractedTree.MANIFEST).toPath(), Arrays.asList(
            "../outside/precious", "/etc/passwd", "lib/../../outside/precious", "usr/inferno/keyring/default",
            "tmp/scratch", "lib/sh", "lib/link/precious", ".extracted-v2", "dis/sh.dis"), StandardCharsets.UTF_8);
        boolean linked = true;
        try {
            Files.createSymbolicLink(new File(root, "lib/link").toPath(), outside.toPath());
        } catch (Exception e) {
            linked = false;
        }
        gone = ExtractedTree.removeStale(root, new HashSet<>(Arrays.asList("lib/sh/profile")));
        check(new File(outside, "precious").exists(), "nothing outside the tree is removed" + (linked ? ", through a link either" : " (no link made here)"));
        check(has("usr/inferno/keyring/default") && has("tmp/scratch") && has("lib/sh/profile"), "nor under usr/ or tmp/, nor a directory with files in it");
        check(gone.size() == 1 && gone.get(0).equals("dis/sh.dis"), "the one file that was the app's is: " + gone);

        /* an asset listing that came back empty cleans nothing */
        new File(root, ExtractedTree.MANIFEST).delete();
        gone = ExtractedTree.removeStale(root, new HashSet<String>());
        check(gone.isEmpty() && has("dis/mine.dis"), "an empty list of assets removes nothing");

        /*
         * A record with nothing in it (a rename that reached the disk
         * before its data) is no record: the product trees are cleaned
         * as for a build that kept none.  It was "the last extraction
         * wrote nothing": the retired piece stayed, this time and, the
         * new record listing only the new files, every time after.
         */
        put("dis/lib/crypt/suite/retired.dis");
        Files.write(new File(root, ExtractedTree.MANIFEST).toPath(), new byte[0]);
        check(ExtractedTree.readManifest(root) == null, "an empty record is no record");
        gone = extract("dis/sh.dis", "dis/lib/crypt/suite/aes-256-gcm-sha384.dis", "lib/sh/profile");
        check(!has("dis/lib/crypt/suite/retired.dis"), "an empty record: a piece the APK does not ship is still removed from dis/");
        check(has("lib/speech/models/fetched.bin") && has("usr/inferno/keyring/default"), "an empty record: the user's files are left");
        put("dis/lib/crypt/suite/retired.dis");
        Files.write(new File(root, ExtractedTree.MANIFEST).toPath(), new byte[]{(byte)0xff, (byte)0xfe, '\n', '\n'});
        gone = extract("dis/sh.dis", "dis/lib/crypt/suite/aes-256-gcm-sha384.dis", "lib/sh/profile");
        check(!has("dis/lib/crypt/suite/retired.dis"), "a record that cannot be read: the same");
        Set<String> rec = ExtractedTree.readManifest(root);
        check(rec != null && rec.size() == 3 && !new File(root, ExtractedTree.MANIFEST + ".new").exists(),
            "the record is written whole, through a file that is not left behind");
        /* the record's scratch name as a link to a file of the user's: the file is not written */
        boolean link2 = true;
        try {
            Files.createSymbolicLink(new File(root, ExtractedTree.MANIFEST + ".new").toPath(), new File(root, "usr/inferno/keyring/default").toPath());
        } catch (Exception e) {
            link2 = false;
        }
        ExtractedTree.writeManifest(root, new HashSet<>(Arrays.asList("dis/sh.dis", "lib/sh/profile")));
        check(new String(Files.readAllBytes(new File(root, "usr/inferno/keyring/default").toPath()), StandardCharsets.UTF_8).equals("usr/inferno/keyring/default")
            && !Files.isSymbolicLink(new File(root, ExtractedTree.MANIFEST).toPath()),
            "a link in the record's way is removed, not written through" + (link2 ? "" : " (no link made here)"));

        /* which install the tree is of: the mark's text, compared for equality */
        String stamp = "4336 1767225600000";
        new File(root, ExtractedTree.MARKER).delete();
        check(!ExtractedTree.upToDate(root, stamp), "no mark: the tree is extracted");
        Files.write(new File(root, ExtractedTree.MARKER).toPath(), new byte[0]);
        new File(root, ExtractedTree.MARKER).setLastModified(System.currentTimeMillis() + 10L * 365 * 86400 * 1000);
        check(!ExtractedTree.upToDate(root, stamp), "the old empty mark, dated ten years ahead, is not this install's");
        ExtractedTree.writeStamp(root, stamp);
        check(ExtractedTree.upToDate(root, stamp), "a tree marked for this install is up to date");
        check(!ExtractedTree.upToDate(root, "4337 1767225600000") && !ExtractedTree.upToDate(root, "4336 1767225600001")
            && !ExtractedTree.upToDate(root, "4336 176722560000") && !ExtractedTree.upToDate(root, "4336"),
            "another version, or another update time, is another install, a later or an earlier one alike");
        check(!ExtractedTree.upToDate(root, null) && !ExtractedTree.upToDate(root, ""), "no stamp (the package could not be asked) is never up to date");
        ExtractedTree.writeStamp(root, null);
        check(!new File(root, ExtractedTree.MARKER).exists(), "and an extraction with no stamp leaves no mark");
        Files.write(new File(root, ExtractedTree.MARKER).toPath(), new byte[1024]);
        check(!ExtractedTree.upToDate(root, stamp), "a mark that is not one is not up to date");
        ExtractedTree.writeStamp(root, stamp);
        check(ExtractedTree.readManifest(root) != null && has("dis/sh.dis"), "the mark is not taken for a file of the tree's");

        /* a file of the APK's goes in whole: the old one is there until the new one is */
        put("dis/sh.dis");
        File dst = new File(root, "dis/sh.dis");
        Object before = Files.getAttribute(dst.toPath(), "unix:ino");
        ExtractedTree.install(new ByteArrayInputStream("the new module".getBytes(StandardCharsets.UTF_8)), root, dst);
        check(new String(Files.readAllBytes(dst.toPath()), StandardCharsets.UTF_8).equals("the new module")
            && !Files.getAttribute(dst.toPath(), "unix:ino").equals(before) && !new File(root, ExtractedTree.SCRATCH).exists(),
            "a file is put in place by a rename, not written over where it is");
        check(Files.isReadable(dst.toPath()) && Files.getPosixFilePermissions(dst.toPath()).contains(java.nio.file.attribute.PosixFilePermission.OTHERS_READ),
            "and is readable by all, as the tree is");
        gone = ExtractedTree.removeStale(root, new HashSet<>(Arrays.asList("dis/sh.dis", "lib/sh/profile")));
        check(gone.isEmpty(), "the scratch file and the mark are never stale: " + gone);

        System.exit(bad == 0 ? 0 : 1);
    }
}
