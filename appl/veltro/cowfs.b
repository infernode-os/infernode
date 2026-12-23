implement Cowfs;

#
# cowfs.b - Copy-on-Write Filesystem for Veltro Agent Safety
#
# Styx server providing a transparent overlay over a base directory.
# Reads fall through to the base when overlay has no modification.
# Writes are redirected to the overlay directory.
# Deletes create whiteout entries so base files appear removed.
#
# The overlay directory stores:
#   - Modified/new files at their relative paths
#   - .whiteout file listing deleted paths (one per line)
#   - .cowbase file: what each base file was when first shadowed
#   - .cowmeta file with basepath and metadata
#
# The last three are the overlay's own records.  They are in the directory
# the mount's writes land in, so the server keeps them out of the mount:
# no walk reaches one and nothing is made under one of their names
# (guarded).  They were only left out of listings, so a task with the mount
# read and wrote them by name: it removed .cowbase (no conflict was then
# seen), wrote .whiteout (deletions of its choosing) and gave .cowmeta
# another basepath, which the promoter believed.
#
# Module-level functions (diff, promote, revert) operate directly
# on overlay and base directories without going through Styx.
#

include "sys.m";
	sys: Sys;
	Qid: import Sys;

include "draw.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm, Ebadarg: import styxservers;

include "readdir.m";
	readdir: Readdir;

include "cowfs.m";

# Permissions
DIR_PERM: con 8r755 | Sys->DMDIR;
FILE_PERM: con 8r644;

# QID management: dynamic path → relative path mapping
PathEntry: adt {
	qpath:   big;      # qid path value
	relpath: string;   # relative path from base ("" = root)
	isdir:   int;      # cached directory flag
};

# Per-instance server state (captured in closures via channels)
SrvState: adt {
	basepath:   string;
	overlaydir: string;
	whiteouts:  list of string;   # whiteout relative paths, as of whstamp
	whstamp:    string;           # what .whiteout was when they were read
	entries:    list of ref PathEntry;
	nextqpath:  big;
	vers:       int;
};

# Internal file names to hide from directory listings
WHITEOUT_FILE: con ".whiteout";
BASE_FILE: con ".cowbase";	# relpath<TAB>what the base was when first shadowed
META_FILE: con ".cowmeta";

user: string;

# --- Module interface ---

start(basepath, overlaydir: string): (ref Sys->FD, string)
{
	sys = load Sys Sys->PATH;

	styx = load Styx Styx->PATH;
	if(styx == nil)
		return (nil, sys->sprint("can't load %s: %r", Styx->PATH));
	styx->init();

	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil)
		return (nil, sys->sprint("can't load %s: %r", Styxservers->PATH));
	styxservers->init(styx);

	readdir = load Readdir Readdir->PATH;
	if(readdir == nil)
		return (nil, sys->sprint("can't load %s: %r", Readdir->PATH));

	user = rf("/dev/user");
	if(user == nil)
		user = "inferno";

	# Verify base exists
	(bok, bdir) := sys->stat(basepath);
	if(bok < 0)
		return (nil, sys->sprint("base path %s: %r", basepath));
	if(!(bdir.mode & Sys->DMDIR))
		return (nil, basepath + " is not a directory");

	# Ensure overlay dir exists
	merr := mkdirp(overlaydir);
	if(merr != nil)
		return (nil, merr);

	# Write metadata
	werr := writemeta(overlaydir, basepath);
	if(werr != nil)
		return (nil, werr);

	# Load whiteouts
	wh := loadwhiteouts(overlaydir);

	# Initialize server state
	state := ref SrvState(
		basepath, overlaydir, wh, whstampof(overlaydir),
		nil, big 1, 0    # root = qpath 0 added below
	);

	# Add root entry
	state.entries = ref PathEntry(big 0, "", 1) :: state.entries;

	# Create pipe
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		return (nil, sys->sprint("can't create pipe: %r"));

	navops := chan of ref Navop;
	navready := chan of int;
	spawn navigator(navops, state, navready);
	<-navready;	# wait until navigator has forked its namespace

	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), big 0);
	fds[0] = nil;

	pidc := chan of int;
	spawn serveloop(tchan, srv, pidc, navops, state);
	<-pidc;

	return (fds[1], nil);
}

diff(overlaydir: string): list of string
{
	initsys();

	result: list of string;

	# List whiteout entries as "D relpath"
	wh := loadwhiteouts(overlaydir);
	for(; wh != nil; wh = tl wh)
		result = ("D " + hd wh) :: result;

	# Walk overlay directory for modified/added files
	basepath := readmeta(overlaydir);
	meta := ref MetaInfo(basepath, overlaydir);
	result = diffwalk(overlaydir, "", meta, result);

	# Reverse for stable ordering
	rev: list of string;
	for(; result != nil; result = tl result)
		rev = hd result :: rev;
	return rev;
}

modcount(overlaydir: string): int
{
	initsys();

	n := 0;

	# Count whiteouts
	wh := loadwhiteouts(overlaydir);
	for(; wh != nil; wh = tl wh)
		n++;

	# Count overlay files
	n += countfiles(overlaydir, "");

	return n;
}

promote(basepath, overlaydir: string): (int, string)
{
	initsys();

	count := 0;
	conflicts: list of string;

	# Apply whiteout deletes to base: one name each, a directory after
	# what was in it.  A directory's whiteout used to be applied by
	# removing the tree, whatever the user had put or changed in it since.
	keptwh: list of string;
	for(wh := deepestfirst(loadwhiteouts(overlaydir)); wh != nil; wh = tl wh) {
		relpath := hd wh;	# cleaned by loadwhiteouts
		if(internalrel(relpath))
			continue;
		if(!applywhiteout(basepath, overlaydir, relpath)) {
			conflicts = relpath :: conflicts;
			keptwh = relpath :: keptwh;
			continue;
		}
		count++;
	}

	# Copy overlay files to base
	(n, err, wc) := promotewalk(basepath, overlaydir, "");
	count += n;
	for(; wc != nil; wc = tl wc)
		conflicts = hd wc :: conflicts;

	if(err == nil && conflicts == nil) {
		# Clear overlay
		clearoverlay(overlaydir);
		# Re-write metadata (overlay is now clean)
		writemeta(overlaydir, basepath);
		return (count, nil);
	}
	# What was applied is gone from the overlay; what was not stays staged,
	# with what its base was.  Stopped by an error, the deletions already
	# made stayed listed, and the next promote took each for a conflict:
	# its base had changed, by this one.
	savewhiteouts(overlaydir, keptwh);
	kept: list of (string, string);
	for(l := loadbases(overlaydir); l != nil; l = tl l) {
		(r, nil) := hd l;
		if(inlist(r, keptwh) || exists(overlaydir + "/" + r))
			kept = hd l :: kept;
	}
	savebases(overlaydir, kept);
	if(err != nil)
		return (count, err);
	msg := "";
	for(; conflicts != nil; conflicts = tl conflicts) {
		if(msg != "")
			msg += ", ";
		msg += hd conflicts;
	}
	return (count, "not applied, changed since the task's copy was made (still staged): " + msg);
}

promotefile(basepath, overlaydir, relpath: string): string
{
	initsys();

	# Validate path — reject traversal attempts, and the overlay's records
	pathok: int;
	(relpath, pathok) = cleanrelpath(relpath);
	if(!pathok)
		return "invalid path: contains traversal";
	if(relpath == "" || internalrel(relpath))
		return "invalid path: not a staged file";

	# Check if it's a whiteout (deletion)
	wh := loadwhiteouts(overlaydir);
	if(inlist(relpath, wh)) {
		# Apply delete to base: the one name
		if(!applywhiteout(basepath, overlaydir, relpath))
			return "not applied, changed since the task's copy was made (still staged): " + relpath;
		# Remove from whiteout list
		newwh: list of string;
		for(; wh != nil; wh = tl wh)
			if(hd wh != relpath)
				newwh = hd wh :: newwh;
		savewhiteouts(overlaydir, newwh);
		dropbase(overlaydir, relpath);
		return nil;
	}

	if(basechanged(basepath, overlaydir, relpath))
		return "not applied, changed since the task's copy was made (still staged): " + relpath;

	# Copy overlay file to base
	opath := overlaydir + "/" + relpath;
	bpath := basepath + "/" + relpath;

	(ook, od) := sys->stat(opath);
	if(ook < 0)
		return sys->sprint("overlay file not found: %s", relpath);
	# A directory was copied as a file: an empty file of its name in the
	# base, what is staged under it left behind, and success said.
	if(od.mode & Sys->DMDIR)
		return relpath + " is a directory: name a file in it";

	# Ensure parent in base
	ensureparent(bpath);

	err := copyfile(opath, bpath);
	if(err != nil)
		return err;

	# Remove from overlay
	sys->remove(opath);
	dropbase(overlaydir, relpath);

	return nil;
}

revert(overlaydir: string): string
{
	initsys();
	# The overlay's metadata stays (clearoverlay): cleared with the rest,
	# the overlay lost its base and its mark while its cowfs still served it.
	clearoverlay(overlaydir);
	return nil;
}

revertfile(overlaydir, relpath: string): string
{
	initsys();

	# The path is a name under the overlay and none of its records: given
	# as it came, "../x" removed a file outside the overlay.
	pathok: int;
	(relpath, pathok) = cleanrelpath(relpath);
	if(!pathok)
		return "invalid path: contains traversal";
	if(relpath == "" || internalrel(relpath))
		return "invalid path: not a staged file";

	# Remove from whiteout list if present
	wh := loadwhiteouts(overlaydir);
	if(inlist(relpath, wh)) {
		newwh: list of string;
		for(; wh != nil; wh = tl wh)
			if(hd wh != relpath)
				newwh = hd wh :: newwh;
		err := savewhiteouts(overlaydir, newwh);
		if(err != nil)
			return err;
		dropbase(overlaydir, relpath);
		return nil;
	}

	# Remove overlay file
	opath := overlaydir + "/" + relpath;
	(ook, od) := sys->stat(opath);
	if(ook < 0)
		return "nothing is staged for " + relpath;
	if(od.mode & Sys->DMDIR)
		return relpath + " is a directory: name a file in it";
	if(sys->remove(opath) < 0)
		return sys->sprint("cannot remove the staged %s: %r", relpath);
	dropbase(overlaydir, relpath);
	return nil;
}

# --- Helper: ensure sys is loaded (for module-level functions) ---

initsys()
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if(readdir == nil)
		readdir = load Readdir Readdir->PATH;
}

# --- Metadata tracking ---

MetaInfo: adt {
	basepath:   string;
	overlaydir: string;
};

# The basepath line is cowfs's; any other line (boot=, which nsconstruct
# writes) is kept.  Rewritten without it, an overlay promoted or reverted
# lost its mark, and was taken for one an earlier session left.
writemeta(overlaydir, basepath: string): string
{
	path := overlaydir + "/" + META_FILE;
	keep := "";
	old := rf(path);
	if(old != nil) {
		(nil, lines) := sys->tokenize(old, "\n");
		for(; lines != nil; lines = tl lines)
			if(!(len hd lines >= 9 && (hd lines)[0:9] == "basepath="))
				keep += hd lines + "\n";
	}
	text := sys->sprint("basepath=%s\n%s", basepath, keep);
	# not rewritten unchanged: every call starts a cowfs on the overlay,
	# at once, and a reader between the create and the write found the
	# record empty (nsconstruct's setaside, which then took the overlay
	# for an earlier session's)
	if(old == text)
		return nil;
	return putfile(path, text);
}

# A record written whole, or the reason it was not.  The records' writes
# were not looked at: a remove was answered as done with no whiteout kept,
# a change staged with no note of its base (so never a conflict).
putfile(path, text: string): string
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil)
		return sys->sprint("cannot write %s: %r", basename(path));
	b := array of byte text;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("cannot write %s: %r", basename(path));
	return nil;
}

# --- Whiteout management ---

loadwhiteouts(overlaydir: string): list of string
{
	path := overlaydir + "/" + WHITEOUT_FILE;
	content := rf(path);
	if(content == nil)
		return nil;

	result: list of string;
	line := "";
	for(i := 0; i < len content; i++) {
		if(content[i] == '\n') {
			if(len line > 0) {
				# Validate: reject entries with path traversal
				(clean, ok) := cleanrelpath(line);
				if(ok && clean != "")
					result = clean :: result;
			}
			line = "";
		} else
			line[len line] = content[i];
	}
	if(len line > 0) {
		(clean, ok) := cleanrelpath(line);
		if(ok && clean != "")
			result = clean :: result;
	}

	return result;
}

savewhiteouts(overlaydir: string, wh: list of string): string
{
	path := overlaydir + "/" + WHITEOUT_FILE;
	if(wh == nil) {
		if(exists(path) && sys->remove(path) < 0)
			return sys->sprint("cannot clear %s: %r", WHITEOUT_FILE);
		return nil;
	}
	out := "";
	for(; wh != nil; wh = tl wh)
		out += hd wh + "\n";
	return putfile(path, out);
}

# The whiteouts as the file has them now.  The server read them once, at
# its start, and wrote its own list back at each change: a deletion the
# user had taken back since (revertfile), or applied, was listed again by
# the task's next remove, and applied with it.
whstampof(overlaydir: string): string
{
	(ok, d) := sys->stat(overlaydir + "/" + WHITEOUT_FILE);
	if(ok < 0)
		return "none";
	return sys->sprint("%bud.%ud.%ud.%bd", d.qid.path, d.qid.vers, d.mtime, d.length);
}

curwh(state: ref SrvState): list of string
{
	st := whstampof(state.overlaydir);
	if(st != state.whstamp) {
		state.whiteouts = loadwhiteouts(state.overlaydir);
		state.whstamp = st;
	}
	return state.whiteouts;
}

# A change is made to the list as the file has it, read then.
addwhiteout(state: ref SrvState, relpath: string): string
{
	wh := loadwhiteouts(state.overlaydir);
	if(!inlist(relpath, wh))
		wh = relpath :: wh;
	err := savewhiteouts(state.overlaydir, wh);
	state.whstamp = "";	# read again: what was written, or what is left
	return err;
}

removewhiteout(state: ref SrvState, relpath: string): string
{
	newwh: list of string;
	for(wh := loadwhiteouts(state.overlaydir); wh != nil; wh = tl wh)
		if(hd wh != relpath)
			newwh = hd wh :: newwh;
	err := savewhiteouts(state.overlaydir, newwh);
	state.whstamp = "";
	return err;
}

iswhiteout(state: ref SrvState, relpath: string): int
{
	return inlist(relpath, curwh(state));
}

# Deepest first, so that what was removed from a directory goes before it.
deepestfirst(l: list of string): list of string
{
	a := array[len l] of string;
	for(n := 0; l != nil; l = tl l)
		a[n++] = hd l;
	for(i := 1; i < n; i++) {
		v := a[i];
		for(j := i; j > 0 && depth(a[j-1]) < depth(v); j--)
			a[j] = a[j-1];
		a[j] = v;
	}
	for(i = n - 1; i >= 0; i--)
		l = a[i] :: l;
	return l;
}

depth(relpath: string): int
{
	d := 0;
	for(i := 0; i < len relpath; i++)
		if(relpath[i] == '/')
			d++;
	return d;
}

# --- QID / path management ---

lookuppath(state: ref SrvState, qpath: big): ref PathEntry
{
	for(e := state.entries; e != nil; e = tl e)
		if((hd e).qpath == qpath)
			return hd e;
	return nil;
}

findbyrel(state: ref SrvState, relpath: string): ref PathEntry
{
	for(e := state.entries; e != nil; e = tl e)
		if((hd e).relpath == relpath)
			return hd e;
	return nil;
}

getoralloc(state: ref SrvState, relpath: string, isdir: int): ref PathEntry
{
	pe := findbyrel(state, relpath);
	if(pe != nil) {
		pe.isdir = isdir;
		return pe;
	}

	pe = ref PathEntry(state.nextqpath, relpath, isdir);
	state.nextqpath++;
	state.entries = pe :: state.entries;
	return pe;
}

# Build a relpath from parent + child name
joinrel(parent, name: string): string
{
	if(parent == "")
		return name;
	return parent + "/" + name;
}

# A 9P create name must be a single, non-special path element. Reject
# "", ".", ".." and any name containing '/'. Defence in depth: with
# MCREATE on the mount the create path is reachable, and an unchecked
# name could escape the per-agent overlay (e.g. "..", "a/../../etc").
safename(name: string): int
{
	if(name == "" || name == "." || name == "..")
		return 0;
	# nor a control character: the records are lines, with tabs
	for(i := 0; i < len name; i++)
		if(name[i] == '/' || name[i] < ' ' || name[i] == 16r7f)
			return 0;
	return 1;
}

# A name as a host file system that folds names finds it: letters in one
# case, no dots or blanks at its end, nothing from a colon on.  (On such a
# host ".COWMETA", ".cowmeta." and ".cowmeta::$DATA" all open .cowmeta.)
foldname(name: string): string
{
	for(i := 0; i < len name; i++)
		if(name[i] == ':') {
			name = name[0:i];
			break;
		}
	while(len name > 0 && (name[len name - 1] == '.' || name[len name - 1] == ' '))
		name = name[0:len name - 1];
	out := "";
	for(i = 0; i < len name; i++) {
		c := name[i];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		out[len out] = c;
	}
	return out;
}

# relpath is, by its name, one of the overlay's own records: they are at
# the overlay's root only.
internalrel(relpath: string): int
{
	for(i := 0; i < len relpath; i++)
		if(relpath[i] == '/')
			return 0;
	return isinternal(foldname(relpath));
}

# relpath is one of the overlay's records, by its name or because the host
# finds a record's file under it (a short name, any alias the fold above
# does not know).  Asked of every walk and create: nothing through the
# mount reaches a record or is made where one will be.
guarded(state: ref SrvState, relpath: string): int
{
	if(relpath == "")
		return 0;
	if(internalrel(relpath))
		return 1;
	for(i := 0; i < len relpath; i++)
		if(relpath[i] == '/')
			return 0;
	(ok, d) := sys->stat(state.overlaydir + "/" + relpath);
	if(ok < 0)
		return 0;
	return samefile(d, state.overlaydir + "/" + META_FILE) ||
		samefile(d, state.overlaydir + "/" + BASE_FILE) ||
		samefile(d, state.overlaydir + "/" + WHITEOUT_FILE);
}

samefile(d: Sys->Dir, path: string): int
{
	(ok, o) := sys->stat(path);
	return ok >= 0 && o.qid.path == d.qid.path && o.dtype == d.dtype && o.dev == d.dev;
}

exists(path: string): int
{
	(ok, nil) := sys->stat(path);
	return ok >= 0;
}

# --- Path validation ---

# Canonicalize a relative path and reject traversal attempts.
# Removes "." components, resolves ".." by removing the preceding component,
# and rejects any result that would escape the base (net ".." remaining).
# Returns (cleaned_path, ok) — ok=0 means the path is invalid.
cleanrelpath(relpath: string): (string, int)
{
	if(relpath == "")
		return ("", 1);

	# Split on /
	parts: list of string;
	seg := "";
	for(i := 0; i < len relpath; i++) {
		if(relpath[i] == '/') {
			if(seg != "")
				parts = seg :: parts;
			seg = "";
		} else
			seg += relpath[i:i+1];
	}
	if(seg != "")
		parts = seg :: parts;

	# Reverse to process left-to-right
	rev: list of string;
	for(; parts != nil; parts = tl parts)
		rev = hd parts :: rev;

	# Build canonical path, rejecting ..
	stack: list of string;
	for(; rev != nil; rev = tl rev) {
		component := hd rev;
		if(component == ".")
			continue;
		if(component == "..") {
			if(stack == nil)
				return ("", 0);  # Would escape base
			stack = tl stack;
		} else
			stack = component :: stack;
	}

	# Reverse stack to build result
	result := "";
	revstack: list of string;
	for(; stack != nil; stack = tl stack)
		revstack = hd stack :: revstack;
	for(; revstack != nil; revstack = tl revstack) {
		if(result != "")
			result += "/";
		result += hd revstack;
	}
	return (result, 1);
}

# --- File resolution: overlay-first, then base ---

# Resolve a relative path to the actual filesystem path (overlay or base).
# Returns (actual_path, exists, is_in_overlay).
resolve(state: ref SrvState, relpath: string): (string, int, int)
{
	# Check whiteout first
	if(relpath != "" && iswhiteout(state, relpath))
		return ("", 0, 0);

	# Check overlay
	opath := state.overlaydir + "/" + relpath;
	(ook, nil) := sys->stat(opath);
	if(ook >= 0)
		return (opath, 1, 1);

	# Check base
	bpath := state.basepath + "/" + relpath;
	if(relpath == "")
		bpath = state.basepath;
	(bok, nil) := sys->stat(bpath);
	if(bok >= 0)
		return (bpath, 1, 0);

	return ("", 0, 0);
}

# --- Styx server ---

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver,
	pidc: chan of int, navops: chan of ref Navop, state: ref SrvState)
{
	# The server has descriptors of its own from here.  srv.fd was made
	# by start, in its caller's, and an FD holds the whole group it was
	# made in for as long as it lasts: kept, every file the caller (or a
	# process sharing its descriptors) left open stayed open while this
	# served.  A tool call's scratch serves until the last copy of the
	# call's name space has gone, and the exports made after it hold
	# one each; a subagent's vision session, left open in the call's
	# descriptors under a name that crosses a directory one of those
	# exports serves, then kept that export, and so every one of them
	# and this server, for good.
	pid := sys->pctl(Sys->FORKNS|Sys->NEWFD, 1 :: 2 :: srv.fd.fd :: nil);
	srv.fd = sys->fildes(srv.fd.fd);
	pidc <-= pid;

Serve:
	while((gm := <-tchan) != nil) {
		pick m := gm {
		Readerror =>
			break Serve;

		Open =>
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.open(m);
				break;
			}
			mode := styxservers->openmode(m.mode);
			if(mode < 0) {
				srv.reply(ref Rmsg.Error(m.tag, Ebadarg));
				break;
			}
			# A directory is opened to be read, and nothing else.
			if((c.qtype & Sys->QTDIR) &&
			   (mode != Sys->OREAD || (m.mode & (Sys->OTRUNC|Sys->ORCLOSE)))) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}
			# Honor OTRUNC: materialise an empty overlay file shadowing
			# the base. Otherwise a truncating open (e.g. sys->create over
			# an existing base file) would copy the base up on the first
			# write but never truncate, leaving stale trailing bytes.
			if((m.mode & Sys->OTRUNC) && !(c.qtype & Sys->QTDIR)) {
				tpe := lookuppath(state, c.path);
				if(tpe != nil && tpe.relpath != "") {
					if(internalrel(tpe.relpath)) {
						srv.reply(ref Rmsg.Error(m.tag, Eperm));
						break;
					}
					topath := state.overlaydir + "/" + tpe.relpath;
					terr := notebase(state.basepath, state.overlaydir, tpe.relpath);
					if(terr != nil) {
						srv.reply(ref Rmsg.Error(m.tag, terr));
						break;
					}
					ensureparent(topath);
					tfd := sys->create(topath, Sys->OWRITE, FILE_PERM);
					if(tfd == nil) {
						srv.reply(ref Rmsg.Error(m.tag, sys->sprint("truncate: %r")));
						break;
					}
					tfd = nil;
					if(iswhiteout(state, tpe.relpath) &&
					   (terr = removewhiteout(state, tpe.relpath)) != nil) {
						srv.reply(ref Rmsg.Error(m.tag, terr));
						break;
					}
					state.vers++;
				}
			}
			qid := Qid(c.path, 0, c.qtype);
			c.open(mode, qid);
			srv.reply(ref Rmsg.Open(m.tag, qid, srv.iounit()));

		Create =>
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}
			pe := lookuppath(state, c.path);
			if(pe == nil || !pe.isdir) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}

			# Reject unsafe create names before they reach the host fs.
			if(!safename(m.name)) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}

			relpath := joinrel(pe.relpath, m.name);
			# Nothing is made under the name of one of the overlay's
			# records, or where the host would find one.
			if(guarded(state, relpath)) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}
			cerr: string;
			if(!(m.perm & Sys->DMDIR))
				cerr = notebase(state.basepath, state.overlaydir, relpath);

			# Remove whiteout if creating over a deleted file
			if(cerr == nil && iswhiteout(state, relpath))
				cerr = removewhiteout(state, relpath);
			if(cerr != nil) {
				srv.reply(ref Rmsg.Error(m.tag, cerr));
				break;
			}

			# Create in overlay
			isdir := (m.perm & Sys->DMDIR) != 0;
			opath := state.overlaydir + "/" + relpath;
			ensureparent(opath);

			fd: ref Sys->FD;
			if(isdir) {
				fd = sys->create(opath, Sys->OREAD, DIR_PERM);
			} else {
				fd = sys->create(opath, Sys->OWRITE, FILE_PERM);
			}
			if(fd == nil) {
				srv.reply(ref Rmsg.Error(m.tag, sys->sprint("create: %r")));
				break;
			}
			fd = nil;

			newpe := getoralloc(state, relpath, isdir);
			state.vers++;
			qt := Sys->QTFILE;
			if(isdir)
				qt = Sys->QTDIR;
			qid := Qid(newpe.qpath, state.vers, qt);
			c.open(styxservers->openmode(m.mode), qid);
			c.path = newpe.qpath;
			c.qtype = qt;
			srv.reply(ref Rmsg.Create(m.tag, qid, srv.iounit()));

		Read =>
			(c, rerr) := srv.canread(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, rerr));
				break;
			}
			if(c.qtype & Sys->QTDIR) {
				srv.read(m);
				break;
			}

			pe := lookuppath(state, c.path);
			if(pe == nil) {
				srv.reply(ref Rmsg.Error(m.tag, Enotfound));
				break;
			}

			(rpath, found, nil) := resolve(state, pe.relpath);
			if(!found || internalrel(pe.relpath)) {
				srv.reply(ref Rmsg.Error(m.tag, Enotfound));
				break;
			}

			# Read from resolved path
			(data, derr) := readat(rpath, m.offset, m.count);
			if(derr != nil) {
				srv.reply(ref Rmsg.Error(m.tag, derr));
				break;
			}
			srv.reply(ref Rmsg.Read(m.tag, data));

		Write =>
			(c, werr) := srv.canwrite(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, werr));
				break;
			}

			pe := lookuppath(state, c.path);
			if(pe == nil || internalrel(pe.relpath)) {
				srv.reply(ref Rmsg.Error(m.tag, Enotfound));
				break;
			}

			# Copy-up: if file exists in base but not overlay, copy first
			opath := state.overlaydir + "/" + pe.relpath;
			(ook, nil) := sys->stat(opath);
			if(ook < 0) {
				# Not in overlay yet — check base for copy-up
				nerr := notebase(state.basepath, state.overlaydir, pe.relpath);
				if(nerr != nil) {
					srv.reply(ref Rmsg.Error(m.tag, nerr));
					break;
				}
				bpath := state.basepath + "/" + pe.relpath;
				(bok, nil) := sys->stat(bpath);
				if(bok >= 0) {
					ensureparent(opath);
					cerr := copyfile(bpath, opath);
					if(cerr != nil) {
						srv.reply(ref Rmsg.Error(m.tag, cerr));
						break;
					}
				} else {
					# New file — ensure parent dir
					ensureparent(opath);
				}
			}

			# Write to overlay
			fd := sys->open(opath, Sys->OWRITE);
			if(fd == nil) {
				fd = sys->create(opath, Sys->OWRITE, FILE_PERM);
			}
			if(fd == nil) {
				srv.reply(ref Rmsg.Error(m.tag, sys->sprint("write: %r")));
				break;
			}
			sys->seek(fd, m.offset, Sys->SEEKSTART);
			n := sys->write(fd, m.data, len m.data);
			fd = nil;
			if(n < 0) {
				srv.reply(ref Rmsg.Error(m.tag, sys->sprint("write: %r")));
				break;
			}

			# Remove whiteout if writing over a deleted file
			if(iswhiteout(state, pe.relpath) &&
			   (rwerr := removewhiteout(state, pe.relpath)) != nil) {
				srv.reply(ref Rmsg.Error(m.tag, rwerr));
				break;
			}

			state.vers++;
			srv.reply(ref Rmsg.Write(m.tag, n));

		Remove =>
			# Checked as Create and Write are: the host filesystem under
			# the overlay is the authority.  Styxserver.canremove judged
			# against the owner cowfs started with, which in an agent's
			# namespace (no /dev/user then) is "inferno", not the caller,
			# so every remove in a workspace was refused.
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, "bad fid"));
				break;
			}
			# Tremove always clunks the fid (success or failure). The
			# default Styxserver.remove does this; our custom handler must
			# too, or the leaked fid collides with the kernel's next reuse
			# of that number ("fid already in use") and wedges the mount.
			srv.delfid(c);
			pe := lookuppath(state, c.path);
			if(pe == nil || pe.relpath == "" || internalrel(pe.relpath)) {
				# Can't remove root, nor the overlay's records
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}

			# A directory goes when nothing is in it, as anywhere.  One
			# with files only in the base was given a whiteout at once
			# (the overlay had nothing to refuse the remove): one remove
			# staged the deletion of the tree.
			if(pe.isdir && mergedirents(state, pe.relpath) != nil) {
				srv.reply(ref Rmsg.Error(m.tag, "directory not empty"));
				break;
			}

			# Remove from overlay if present
			opath := state.overlaydir + "/" + pe.relpath;
			(inoverlay, nil) := sys->stat(opath);
			if(inoverlay >= 0 && sys->remove(opath) < 0) {
				srv.reply(ref Rmsg.Error(m.tag, sys->sprint("remove: %r")));
				break;
			}

			# If file exists in base, add whiteout
			bpath := state.basepath + "/" + pe.relpath;
			(bok, nil) := sys->stat(bpath);
			if(bok >= 0) {
				rerr := notebase(state.basepath, state.overlaydir, pe.relpath);
				if(rerr == nil)
					rerr = addwhiteout(state, pe.relpath);
				if(rerr != nil) {
					srv.reply(ref Rmsg.Error(m.tag, rerr));
					break;
				}
			}
			else if(inoverlay < 0) {
				srv.reply(ref Rmsg.Error(m.tag, Enotfound));
				break;
			}

			state.vers++;
			srv.reply(ref Rmsg.Remove(m.tag));

		Clunk =>
			srv.clunk(m);

		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;
}

# --- Navigator ---

navigator(navops: chan of ref Navop, state: ref SrvState, readyc: chan of int)
{
	# Fork the namespace before serving so base reads resolve to the
	# pre-mount base even after the caller mounts cowfs over basepath
	# (mirrors serveloop's FORKNS). Without this the walk/stat path
	# re-enters the cowfs mount and the single-threaded server deadlocks
	# on the first read-through.  With no descriptor of its starter's,
	# for serveloop's reason: it opens what it reads itself.
	readyc <-= sys->pctl(Sys->FORKNS|Sys->NEWFD, nil);
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= cowstat(state, n.path);

		Walk =>
			pe := lookuppath(state, n.path);
			if(pe == nil) {
				n.reply <-= (nil, Enotfound);
				continue;
			}

			if(n.name == "..") {
				# Go up to parent
				parent := parentrel(pe.relpath);
				ppe := findbyrel(state, parent);
				if(ppe == nil)
					ppe = getoralloc(state, parent, 1);
				n.reply <-= cowstat(state, ppe.qpath);
				continue;
			}

			if(!pe.isdir) {
				n.reply <-= (nil, "not a directory");
				continue;
			}

			# Walk into child — validate path stays within base
			(childrel, pathok) := cleanrelpath(joinrel(pe.relpath, n.name));
			if(!pathok) {
				n.reply <-= (nil, Eperm);
				continue;
			}

			# The overlay's own records are not in the tree it serves.
			if(guarded(state, childrel)) {
				n.reply <-= (nil, Enotfound);
				continue;
			}

			# Check whiteout
			if(iswhiteout(state, childrel)) {
				n.reply <-= (nil, Enotfound);
				continue;
			}

			# Resolve child
			(rpath, found, nil) := resolve(state, childrel);
			if(!found) {
				n.reply <-= (nil, Enotfound);
				continue;
			}

			# Stat the resolved path
			(ok, dir) := sys->stat(rpath);
			if(ok < 0) {
				n.reply <-= (nil, Enotfound);
				continue;
			}
			isdir := (dir.mode & Sys->DMDIR) != 0;
			cpe := getoralloc(state, childrel, isdir);
			n.reply <-= cowstat(state, cpe.qpath);

		Readdir =>
			pe := lookuppath(state, m.path);
			if(pe == nil || !pe.isdir) {
				n.reply <-= (nil, "not a directory");
				continue;
			}

			# Merge overlay + base directory entries
			entries := mergedirents(state, pe.relpath);

			# Serve requested range
			i := n.offset;
			for(e := entries; e != nil && i > 0; e = tl e)
				i--;
			count := n.count;
			for(; e != nil && count > 0; e = tl e) {
				child := hd e;
				cpe := getoralloc(state, child.relpath, child.isdir);
				n.reply <-= cowstat(state, cpe.qpath);
				count--;
			}
			n.reply <-= (nil, nil);
		}
	}
}

# Generate a Sys->Dir for a qid path
cowstat(state: ref SrvState, qpath: big): (ref Sys->Dir, string)
{
	pe := lookuppath(state, qpath);
	if(pe == nil)
		return (nil, Enotfound);

	(rpath, found, nil) := resolve(state, pe.relpath);
	if(!found && pe.relpath != "")
		return (nil, Enotfound);

	# For root, use base directory
	if(pe.relpath == "")
		rpath = state.basepath;

	(ok, rdir) := sys->stat(rpath);
	if(ok < 0)
		return (nil, Enotfound);

	d := ref sys->zerodir;
	d.qid.path = qpath;
	d.qid.vers = state.vers;
	if(rdir.mode & Sys->DMDIR) {
		d.qid.qtype = Sys->QTDIR;
		d.mode = DIR_PERM;
	} else {
		d.qid.qtype = Sys->QTFILE;
		d.mode = FILE_PERM;
	}
	d.length = rdir.length;
	d.uid = user;
	d.gid = user;
	d.mtime = rdir.mtime;
	d.atime = rdir.atime;

	# Name is the last component, or "." for root
	if(pe.relpath == "")
		d.name = ".";
	else
		d.name = basename(pe.relpath);

	return (d, nil);
}

# --- Merged directory entries ---

DirEnt: adt {
	relpath: string;
	name:    string;
	isdir:   int;
};

mergedirents(state: ref SrvState, parentrel: string): list of ref DirEnt
{
	seen: list of string;
	result: list of ref DirEnt;
	wh := curwh(state);

	# 1. Read overlay entries (takes priority)
	odir := state.overlaydir;
	if(parentrel != "")
		odir += "/" + parentrel;
	(odirs, on) := readdir->init(odir, Readdir->NAME);
	for(i := 0; i < on; i++) {
		name := odirs[i].name;
		childrel := joinrel(parentrel, name);
		if(internalrel(childrel))
			continue;
		if(inlist(childrel, wh))
			continue;
		isdir := (odirs[i].mode & Sys->DMDIR) != 0;
		result = ref DirEnt(childrel, name, isdir) :: result;
		seen = name :: seen;
	}

	# 2. Read base entries (fill in what overlay doesn't have)
	bdir := state.basepath;
	if(parentrel != "")
		bdir += "/" + parentrel;
	(bdirs, bn) := readdir->init(bdir, Readdir->NAME);
	for(i = 0; i < bn; i++) {
		name := bdirs[i].name;
		childrel := joinrel(parentrel, name);
		if(inlist(name, seen) || internalrel(childrel))
			continue;
		if(inlist(childrel, wh))
			continue;
		isdir := (bdirs[i].mode & Sys->DMDIR) != 0;
		result = ref DirEnt(childrel, name, isdir) :: result;
	}

	# Reverse for stable ordering
	rev: list of ref DirEnt;
	for(; result != nil; result = tl result)
		rev = hd result :: rev;
	return rev;
}

# --- File I/O helpers ---

# A file that could not be opened or read is an error, not an empty file.
readat(path: string, offset: big, count: int): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));

	buf := array[count] of byte;
	n := sys->pread(fd, buf, count, offset);
	if(n < 0)
		return (nil, sys->sprint("read: %r"));
	return (buf[0:n], nil);
}

# --- What the base was when the overlay first shadowed it ---
#
# A file is copied up (or replaced, created, removed) in the overlay when
# the task first changes it; what the base file was then is noted.  If the
# base has changed since (the user edited it, an earlier change was
# applied), promoting the overlay's copy would put back the old text with
# the task's change and lose the new: that file is not promoted, and stays
# staged, its conflict said.

basesig(bpath: string): string
{
	(ok, d) := sys->stat(bpath);
	if(ok < 0)
		return "absent";
	return sys->sprint("%bud.%ud.%ud.%bd", d.qid.path, d.qid.vers, d.mtime, d.length);
}

loadbases(overlaydir: string): list of (string, string)
{
	l: list of (string, string);
	(nil, lines) := sys->tokenize(rf(overlaydir + "/" + BASE_FILE), "\n");
	for(; lines != nil; lines = tl lines) {
		line := hd lines;
		for(i := len line - 1; i > 0; i--)
			if(line[i] == '\t') {
				l = (line[0:i], line[i+1:]) :: l;
				break;
			}
	}
	return l;
}

savebases(overlaydir: string, l: list of (string, string)): string
{
	path := overlaydir + "/" + BASE_FILE;
	if(l == nil) {
		if(exists(path) && sys->remove(path) < 0)
			return sys->sprint("cannot clear %s: %r", BASE_FILE);
		return nil;
	}
	out := "";
	for(; l != nil; l = tl l) {
		(rel, sig) := hd l;
		out += rel + "\t" + sig + "\n";
	}
	return putfile(path, out);
}

basefor(l: list of (string, string), rel: string): string
{
	for(; l != nil; l = tl l) {
		(r, sig) := hd l;
		if(r == rel)
			return sig;
	}
	return nil;
}

# The overlay is about to shadow relpath: note what the base is, the first
# time.  Not noted, the change would be applied over whatever the base had
# become: the caller refuses the change instead.
notebase(basepath, overlaydir, relpath: string): string
{
	l := loadbases(overlaydir);
	if(basefor(l, relpath) != nil)
		return nil;
	return savebases(overlaydir, (relpath, basesig(basepath + "/" + relpath)) :: l);
}

dropbase(overlaydir, relpath: string)
{
	l := loadbases(overlaydir);
	n: list of (string, string);
	for(; l != nil; l = tl l) {
		(r, nil) := hd l;
		if(r != relpath)
			n = hd l :: n;
	}
	savebases(overlaydir, n);
}

# The base of relpath has changed since the overlay shadowed it.
basechanged(basepath, overlaydir, relpath: string): int
{
	was := basefor(loadbases(overlaydir), relpath);
	return was != nil && was != basesig(basepath + "/" + relpath);
}

copyfile(src, dst: string): string
{
	sfd := sys->open(src, Sys->OREAD);
	if(sfd == nil)
		return sys->sprint("can't open %s: %r", src);

	dfd := sys->create(dst, Sys->OWRITE, FILE_PERM);
	if(dfd == nil)
		return sys->sprint("can't create %s: %r", dst);

	buf := array[8192] of byte;
	for(;;) {
		n := sys->read(sfd, buf, len buf);
		if(n < 0)	# taken for the end, a cut-short copy was a done one
			return sys->sprint("read %s: %r", src);
		if(n == 0)
			break;
		w := sys->write(dfd, buf, n);
		if(w != n)
			return sys->sprint("write %s: %r", dst);
	}
	return nil;
}

# A staged deletion made in the base: the one name, not what is under it.
# A file goes if it is as it was when the task removed it.  A directory
# goes if it is empty: what was removed from it has gone before it, which
# changed it, so what it was then says nothing; with anything in it now
# (put there since, or a file whose removal was not applied) it stays.
# 0: not applied.
applywhiteout(basepath, overlaydir, relpath: string): int
{
	bpath := basepath + "/" + relpath;
	(ok, d) := sys->stat(bpath);
	if(ok < 0)
		return 1;
	if(!(d.mode & Sys->DMDIR) && basechanged(basepath, overlaydir, relpath))
		return 0;
	return sys->remove(bpath) >= 0;
}

removefile(path: string)
{
	# Try removing file. If directory, remove contents first.
	(ok, dir) := sys->stat(path);
	if(ok < 0)
		return;

	if(dir.mode & Sys->DMDIR) {
		(dirs, n) := readdir->init(path, Readdir->NONE);
		for(i := 0; i < n; i++)
			removefile(path + "/" + dirs[i].name);
	}
	sys->remove(path);
}

# Everything staged goes, and the records of it; the overlay's metadata
# stays.  Removed with the rest, a promote lost the mark nsconstruct keeps
# there (boot=), and the overlay was taken for an earlier session's.
clearoverlay(overlaydir: string)
{
	(dirs, n) := readdir->init(overlaydir, Readdir->NONE);
	for(i := 0; i < n; i++)
		if(dirs[i].name != META_FILE)
			removefile(overlaydir + "/" + dirs[i].name);
}

# --- Diff / promote walk helpers ---

diffwalk(overlaydir, parentrel: string, meta: ref MetaInfo, result: list of string): list of string
{
	odir := overlaydir;
	if(parentrel != "")
		odir += "/" + parentrel;

	(dirs, n) := readdir->init(odir, Readdir->NAME);
	for(i := 0; i < n; i++) {
		name := dirs[i].name;
		childrel := joinrel(parentrel, name);
		if(internalrel(childrel))
			continue;

		if(dirs[i].mode & Sys->DMDIR) {
			# Recurse into subdirectories
			result = diffwalk(overlaydir, childrel, meta, result);
		} else {
			# Check if file exists in base
			bpath := meta.basepath + "/" + childrel;
			(bok, nil) := sys->stat(bpath);
			if(bok >= 0)
				result = ("M " + childrel) :: result;
			else
				result = ("A " + childrel) :: result;
		}
	}
	return result;
}

# Read basepath from .cowmeta for module-level diff function
readmeta(overlaydir: string): string
{
	content := rf(overlaydir + "/" + META_FILE);
	if(content == nil)
		return "";

	prefix := "basepath=";
	for(i := 0; i <= len content - len prefix; i++) {
		if(content[i:i + len prefix] == prefix) {
			# Find end of line
			j := i + len prefix;
			for(; j < len content && content[j] != '\n'; j++)
				;
			return content[i + len prefix:j];
		}
	}
	return "";
}

countfiles(overlaydir, parentrel: string): int
{
	n := 0;
	odir := overlaydir;
	if(parentrel != "")
		odir += "/" + parentrel;

	(dirs, dn) := readdir->init(odir, Readdir->NONE);
	for(i := 0; i < dn; i++) {
		name := dirs[i].name;
		if(internalrel(joinrel(parentrel, name)))
			continue;
		if(dirs[i].mode & Sys->DMDIR)
			n += countfiles(overlaydir, joinrel(parentrel, name));
		else
			n++;
	}
	return n;
}

promotewalk(basepath, overlaydir, parentrel: string): (int, string, list of string)
{
	count := 0;
	conflicts: list of string;
	odir := overlaydir;
	if(parentrel != "")
		odir += "/" + parentrel;

	(dirs, n) := readdir->init(odir, Readdir->NAME);
	for(i := 0; i < n; i++) {
		name := dirs[i].name;
		childrel := joinrel(parentrel, name);
		if(internalrel(childrel))
			continue;
		opath := overlaydir + "/" + childrel;
		bpath := basepath + "/" + childrel;

		if(dirs[i].mode & Sys->DMDIR) {
			# Ensure directory exists in base
			ensureparent(bpath + "/x");
			(ok, nil) := sys->stat(bpath);
			if(ok < 0) {
				fd := sys->create(bpath, Sys->OREAD, DIR_PERM);
				if(fd != nil)
					fd = nil;
			}
			# Recurse
			(cn, cerr, cc) := promotewalk(basepath, overlaydir, childrel);
			count += cn;
			for(; cc != nil; cc = tl cc)
				conflicts = hd cc :: conflicts;
			if(cerr != nil)
				return (count, cerr, conflicts);
		} else {
			if(basechanged(basepath, overlaydir, childrel)) {
				conflicts = childrel :: conflicts;
				continue;
			}
			# Copy file to base
			ensureparent(bpath);
			err := copyfile(opath, bpath);
			if(err != nil)
				return (count, err, conflicts);
			sys->remove(opath);
			count++;
		}
	}
	return (count, nil, conflicts);
}

# --- General helpers ---

basename(path: string): string
{
	for(i := len path - 1; i >= 0; i--)
		if(path[i] == '/')
			return path[i+1:];
	return path;
}

parentrel(relpath: string): string
{
	for(i := len relpath - 1; i >= 0; i--)
		if(relpath[i] == '/')
			return relpath[0:i];
	return "";
}

isinternal(name: string): int
{
	return name == WHITEOUT_FILE || name == META_FILE || name == BASE_FILE;
}

inlist(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

rf(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	result := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[part:], len buf - part);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	return result;
}

mkdirp(path: string): string
{
	(ok, nil) := sys->stat(path);
	if(ok >= 0)
		return nil;

	# Create parent first
	parent := "";
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			parent = path[0:i];
			break;
		}
	}
	if(parent != "" && parent != "/") {
		err := mkdirp(parent);
		if(err != nil)
			return err;
	}

	fd := sys->create(path, Sys->OREAD, DIR_PERM);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);
	fd = nil;
	return nil;
}

ensureparent(path: string)
{
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			mkdirp(path[0:i]);
			return;
		}
	}
}

hasprefix(s, prefix: string): int
{
	if(len prefix > len s)
		return 0;
	return s[0:len prefix] == prefix;
}
