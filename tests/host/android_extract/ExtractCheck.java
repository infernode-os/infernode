import io.infernode.ExtractedTree;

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

        System.exit(bad == 0 ? 0 : 1);
    }
}
