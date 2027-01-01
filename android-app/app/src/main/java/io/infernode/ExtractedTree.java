package io.infernode;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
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

    /**
     * The mark that an extraction was finished, and of which install: its
     * text is the stamp AssetExtractor gives ("versionCode lastUpdateTime").
     * (.extracted-v2 since fonts/ was added to the assets: a tree
     * extracted at v1 has none.)
     */
    public static final String MARKER = ".extracted-v2";

    /** A file of the root's that extraction writes through; never one of the tree's. */
    public static final String SCRATCH = ".extracted-tmp";

    /** Top-level directories nothing is removed from, whatever a manifest says. */
    private static final String[] KEEP = { "usr", "tmp" };

    /** The trees that are the build's product alone, cleaned by absence when there is no manifest. */
    private static final String[] PRODUCT = { "dis" };

    private ExtractedTree() {}

    /**
     * The files the last extraction wrote, or null if it left no record.
     * A record with nothing in it, or one that cannot be read, is no
     * record: an extraction always writes some files, so an empty one is
     * a write that power was lost under. It was taken for "the last
     * extraction wrote nothing": nothing was then stale, the new record
     * listed only the new files, and what that upgrade should have
     * removed stayed on the phone for good.
     */
    public static Set<String> readManifest(File root) {
        File m = new File(root, MANIFEST);
        if (!Files.isRegularFile(m.toPath(), LinkOption.NOFOLLOW_LINKS))
            return null;
        try {
            Set<String> s = new HashSet<>();
            for (String l : Files.readAllLines(m.toPath(), StandardCharsets.UTF_8))
                if (!l.isEmpty())
                    s.add(l);
            return s.isEmpty() ? null : s;
        } catch (IOException | RuntimeException e) {
            return null;
        }
    }

    /**
     * Writes a file of the root's whole or not at all: to a new file
     * beside it, forced to the disk, then renamed over the old one. (The
     * rename alone can be on the disk before the data is: a name with
     * nothing in it.) The new file is made, never opened: whatever had
     * its name is removed first.
     */
    private static void replace(File root, String name, byte[] data) throws IOException {
        File tmp = new File(root, name + ".new");
        Files.deleteIfExists(tmp.toPath());
        try (FileChannel c = FileChannel.open(tmp.toPath(), StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE)) {
            ByteBuffer b = ByteBuffer.wrap(data);
            while (b.hasRemaining())
                c.write(b);
            c.force(true);
        }
        Files.move(tmp.toPath(), new File(root, name).toPath(), StandardCopyOption.REPLACE_EXISTING);
    }

    /** Records the files this extraction wrote; replaces the old record whole or not at all. */
    public static void writeManifest(File root, Set<String> shipped) throws IOException {
        List<String> l = new ArrayList<>(shipped);
        Collections.sort(l);
        StringBuilder sb = new StringBuilder();
        for (String f : l)
            sb.append(f).append('\n');
        replace(root, MANIFEST, sb.toString().getBytes(StandardCharsets.UTF_8));
    }

    /**
     * Whether the tree was extracted, to its end, from the install the
     * stamp names. Equality, not a comparison of times: the mark used to
     * be an empty file whose modification time was compared with the
     * install's, so a clock that was ahead at one extraction had every
     * later upgrade's tree passed over until the clock caught up. No
     * stamp (the package could not be asked) is never up to date.
     */
    public static boolean upToDate(File root, String stamp) {
        if (stamp == null || stamp.isEmpty())
            return false;
        File m = new File(root, MARKER);
        try {
            if (!Files.isRegularFile(m.toPath(), LinkOption.NOFOLLOW_LINKS) || m.length() > 256)
                return false;
            String have = new String(Files.readAllBytes(m.toPath()), StandardCharsets.UTF_8);
            return have.equals(stamp + "\n");
        } catch (IOException | RuntimeException e) {
            return false;
        }
    }

    /** Marks the extraction finished, for the install the stamp names; with no stamp, unmarks it. */
    public static void writeStamp(File root, String stamp) throws IOException {
        if (stamp == null || stamp.isEmpty()) {
            Files.deleteIfExists(new File(root, MARKER).toPath());
            return;
        }
        replace(root, MARKER, (stamp + "\n").getBytes(StandardCharsets.UTF_8));
    }

    /**
     * Puts one file of the APK in the tree: written to the root's
     * scratch file and renamed into place, readable by all. A file was
     * written in place, truncated first: a program reading it meanwhile
     * (a second launch, a running emu) had a module cut short.
     */
    public static void install(InputStream in, File root, File dst) throws IOException {
        File tmp = new File(root, SCRATCH);
        Files.deleteIfExists(tmp.toPath());
        try (OutputStream out = Files.newOutputStream(tmp.toPath(), StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE)) {
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) > 0)
                out.write(buf, 0, n);
        }
        tmp.setReadable(true, false);
        Files.move(tmp.toPath(), dst.toPath(), StandardCopyOption.REPLACE_EXISTING);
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
