package io.infernode;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * What an upgrade takes out of the extracted Inferno tree.
 *
 * AssetExtractor writes the APK's tree over the one already there, file
 * by file. A file an earlier APK shipped and this one does not would
 * stay, and several directories are read by listing: tls(2) offers every
 * module in /dis/lib/crypt/{group,sig,suite}, factotum every protocol
 * in /dis/auth/proto, the agents every tool in /dis/veltro/tools. A
 * piece taken out of the tree would be loaded on every upgraded phone
 * for good. So each extraction records the files it wrote (MANIFEST, one
 * path a line, relative to the root), and the next one removes those the
 * new APK no longer has.
 *
 * Only files the app itself shipped are removed: a file that is in no
 * manifest (a speech model the user fetched into lib/, anything a
 * program made) is not the app's and is left. The one exception is a
 * tree extracted by a build from before there was a manifest: there
 * dis/, which is the build's product and nothing else, is cleaned of
 * every file the new APK does not have. Nothing under usr/ or tmp/ is
 * ever removed, no link is followed, and no directory is removed unless
 * removing the app's own files left it empty.
 *
 * No Android class is used here, so that tests/host/android_extract_test.sh
 * can run this on a host's JVM.
 */
public final class ExtractedTree {
    public static final String MANIFEST = ".extracted-files";

    /** Top-level directories nothing is removed from, whatever a manifest says. */
    private static final String[] KEEP = { "usr", "tmp" };

    /** The trees that are the build's product alone, cleaned by absence when there is no manifest. */
    private static final String[] PRODUCT = { "dis" };

    private ExtractedTree() {}

    /** The files the last extraction wrote, or null if it left no record. */
    public static Set<String> readManifest(File root) {
        File m = new File(root, MANIFEST);
        if (!m.isFile())
            return null;
        try {
            Set<String> s = new HashSet<>();
            for (String l : Files.readAllLines(m.toPath(), StandardCharsets.UTF_8))
                if (!l.isEmpty())
                    s.add(l);
            return s;
        } catch (IOException e) {
            return null;
        }
    }

    /** Records the files this extraction wrote; replaces the old record whole or not at all. */
    public static void writeManifest(File root, Set<String> shipped) throws IOException {
        List<String> l = new ArrayList<>(shipped);
        Collections.sort(l);
        File tmp = new File(root, MANIFEST + ".new");
        Files.write(tmp.toPath(), l, StandardCharsets.UTF_8);
        Files.move(tmp.toPath(), new File(root, MANIFEST).toPath(), StandardCopyOption.REPLACE_EXISTING);
    }

    /** A path the app may remove: relative, plain components, not under a kept directory. */
    static boolean ours(String rel) {
        if (rel.isEmpty() || rel.startsWith("/") || rel.indexOf('\\') >= 0 || rel.indexOf('\0') >= 0)
            return false;
        String[] c = rel.split("/", -1);
        for (String s : c)
            if (s.isEmpty() || s.equals(".") || s.equals(".."))
                return false;
        for (String k : KEEP)
            if (c[0].equals(k))
                return false;
        return !c[0].startsWith(".extracted");
    }

    /**
     * The files to remove, as paths relative to root: those the last
     * extraction wrote that are not in shipped; with no record of it,
     * every file under the product trees that is not in shipped.
     */
    public static List<String> stale(File root, Set<String> shipped) {
        List<String> out = new ArrayList<>();
        if (shipped.isEmpty())
            return out;     // nothing was listed: never clean a tree against nothing
        Set<String> before = readManifest(root);
        if (before != null) {
            for (String rel : before)
                if (!shipped.contains(rel) && ours(rel))
                    out.add(rel);
        } else {
            for (String p : PRODUCT)
                walk(new File(root, p), p, shipped, out);
        }
        Collections.sort(out);
        return out;
    }

    private static void walk(File dir, String rel, Set<String> shipped, List<String> out) {
        if (!Files.isDirectory(dir.toPath(), LinkOption.NOFOLLOW_LINKS))
            return;
        String[] names = dir.list();
        if (names == null)
            return;
        for (String n : names) {
            File f = new File(dir, n);
            String r = rel + "/" + n;
            if (Files.isDirectory(f.toPath(), LinkOption.NOFOLLOW_LINKS))
                walk(f, r, shipped, out);
            else if (!shipped.contains(r) && ours(r))
                out.add(r);
        }
    }

    /**
     * Removes the stale files, and each directory that leaves empty.
     * Returns the paths removed.
     */
    public static List<String> removeStale(File root, Set<String> shipped) {
        List<String> gone = new ArrayList<>();
        for (String rel : stale(root, shipped)) {
            String[] c = rel.split("/");
            // down from the root by real directories only: a link on the
            // way leads out of the tree
            File f = root;
            boolean inside = true;
            for (int i = 0; i < c.length - 1 && inside; i++) {
                f = new File(f, c[i]);
                inside = Files.isDirectory(f.toPath(), LinkOption.NOFOLLOW_LINKS);
            }
            if (!inside)
                continue;
            f = new File(f, c[c.length - 1]);
            if (Files.isDirectory(f.toPath(), LinkOption.NOFOLLOW_LINKS))
                continue;   // a directory now: not the file that was shipped
            if (!Files.exists(f.toPath(), LinkOption.NOFOLLOW_LINKS))
                continue;
            if (!f.delete())
                continue;
            gone.add(rel);
            // File.delete removes a directory only when it is empty
            File d = f.getParentFile();
            for (int i = c.length - 1; i > 0 && d != null && !d.equals(root); i--) {
                if (!d.delete())
                    break;
                d = d.getParentFile();
            }
        }
        return gone;
    }
}
