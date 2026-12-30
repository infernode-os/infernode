implement Nsaudit;

#
# nsaudit - namespace syntactic analysis
#
# Advisory linter for agent capability configurations.  Reads a caps
# directory (same shape as a live /tool mount), loads the per-tool
# authority manifest and the rule set, computes the authority inventory,
# applies rules, and prints a report.
#
# This tool enforces nothing.  The namespace is still what restricts the
# agent at runtime -- nsconstruct->restrictns(), FORKNS, NODEVS, cowfs,
# wallet9p per-transaction gating.  nsaudit is a pre-flight review:
# given this config, what will the resulting capabilities let the agent
# do, and is that what you wanted?
#
# Modes:
#   nsaudit DIR                  full report for the caps at DIR
#   nsaudit DIR PATH             is PATH reachable under caps at DIR
#   nsaudit -d DIRA DIRB         diff authorities between two caps dirs
#   nsaudit -m DIR [PATH]        machine-readable ndb output
#   nsaudit -m -d DIRA DIRB      machine-readable diff
#
# Input format: DIR is a directory of scalar files (one value per file
# or one value per line), mirroring what tools9p exposes at /tool:
#   DIR/tools                    one tool name per line
#   DIR/paths                    one "path ro|rw|cow" capability per line
#   DIR/meta/role                "toplevel" or "child"
#   DIR/meta/xenith              "1" or "0"
#   DIR/meta/actid               integer
#   DIR/meta/nodevs              "set" or "unset"
# Where DIR is a live tool server's, the grants are also looked for in the
# name space its tool calls get (/mnt/toolctl/view).
#
# Manifest format: ndb attribute files at
#   /lib/veltro/nsaudit/authorities/<tool>
#   /lib/veltro/nsaudit/rules/<rule>
# Parsed via the Attrdb module.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "attrdb.m";
	attrdb: Attrdb;
	Attr, Tuples, Dbentry, Db: import attrdb;

include "arg.m";

include "nsconstruct.m";
	nsc: NsConstruct;

Nsaudit: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

AUTHORITIES_DIR: con "/lib/veltro/nsaudit/authorities";
RULES_DIR:       con "/lib/veltro/nsaudit/rules";

# Always-on filesystem paths granted by nsconstruct->restrictns()
# regardless of caps.  Kept in sync with the policy in nsconstruct.b.
ALWAYS_READS := array[] of {
	"/dis/lib", "/dis/veltro",
	"/dev/cons", "/dev/null", "/dev/time",
	"/lib/certs", "/lib/veltro",
	"/tmp/veltro/scratch",
};

# Caps parsed from a caps directory.
Caps: adt {
	dir:       string;
	tools:     list of string;
	paths:     list of string;
	writepaths: list of string; # paths records whose permission is rw
	role:      string;    # "toplevel" | "child"
	xenith:    int;
	actid:     int;
	nodevs:    string;    # "set" | "unset" | "invalid"
	nodevsstatus: string; # "valid" | "missing" | "invalid"
	# Optional caps-level constraints. These are not part of the /tool
	# shape tools9p exposes today; when a caps dir provides them they
	# narrow the corresponding rule. Absent => unconstrained (rules that
	# key off them fire). Sources named in SECURITY.md "Authority axes".
	shellcmds:    list of string;  # caps.shellcmds — exec allowlist
	mcproviders:  list of string;  # caps.mcproviders — permitted net peers
	budget:       list of string;  # /tool/budget — delegatable child tools
	# A live tool server's name space for a tool call, where it is
	# mounted ("" for a caps directory that is only files), and the
	# granted paths that are not in it.
	view:         string;
	unreached:    list of string;
};

# Per-tool manifest entry loaded from the authorities dir.
ToolInfo: adt {
	name:         string;
	description:  string;
	authorities:  list of string;
	irreversible: list of string;
	notes:        string;
};

# Rule loaded from the rules dir.
Rule: adt {
	name:     string;
	severity: string;  # "high" | "medium" | "info"
	require:  list of string;  # all must match
	andone:   list of string;  # at least one must match (optional)
	message:  string;
	fix:      string;
};

# Authority inventory computed from a Caps + manifest.
Inventory: adt {
	caps:         ref Caps;
	auths:        list of string;        # distinct authority axes present
	reads_fs:     list of string;        # paths
	writes_fs:    list of string;        # paths
	writes_durable: list of string;      # paths not under /tmp/veltro and actid<0
	sources:      list of (string, string); # (authority, source description)
};

# Rule evaluation result.
Finding: adt {
	rule:    ref Rule;
	matched: int;
};

usage()
{
	sys->fprint(sys->fildes(2),
		"usage: nsaudit [-m] DIR\n" +
		"       nsaudit [-m] DIR PATH\n" +
		"       nsaudit [-m] -d DIRA DIRB\n" +
		"see nsaudit(1) for details\n");
	raise "fail:usage";
}

# Machine-readable mode flag, set in init() and read by runReport/runReach/runDiff.
machine := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		fatal(sys->sprint("cannot load %s: %r", Bufio->PATH));
	attrdb = load Attrdb Attrdb->PATH;
	if(attrdb == nil)
		fatal(sys->sprint("cannot load %s: %r", Attrdb->PATH));
	e := attrdb->init();
	if(e != nil)
		fatal("attrdb init: " + e);

	arg := load Arg Arg->PATH;
	if(arg == nil)
		fatal(sys->sprint("cannot load %s: %r", Arg->PATH));
	arg->init(args);
	arg->setusage("nsaudit [-dm] DIR [PATH]");
	diffmode := 0;
	while((o := arg->opt()) != 0)
		case o {
		'd' =>	diffmode = 1;
		'm' =>	machine = 1;
		* =>	usage();
		}
	args = arg->argv();

	if(diffmode) {
		if(len args != 2)
			usage();
		dirA := hd args;
		dirB := hd tl args;
		runDiff(dirA, dirB);
		return;
	}

	if(args == nil)
		usage();
	dir := hd args;
	args = tl args;
	caps := parseCaps(dir);
	liveview(caps);
	tools := loadTools(caps.tools);
	inv := buildInventory(caps, tools);

	if(args != nil) {
		runReach(inv, hd args);
		return;
	}

	runReport(inv, loadRules());
}

#
# Caps parsing: read scalar files from a caps directory.
#

parseCaps(dir: string): ref Caps
{
	(ok, d) := sys->stat(dir);
	if(ok < 0 || (d.mode & Sys->DMDIR) == 0)
		fatal(sys->sprint("not a directory: %s", dir));

	c := ref Caps;
	c.dir = dir;
	c.role = "toplevel";
	c.nodevs = "invalid";
	c.nodevsstatus = "missing";
	c.actid = -1;
	c.xenith = 0;

	c.tools = readLines(dir + "/tools");
	# Fixtures historically stored one path per line (implicitly rw). Live
	# tools9p stores "path ro|rw" so the same file also describes attenuation.
	# Parse both shapes; treating the whole live record as a path produces false
	# INVALID_PATH_GRANT and write-authority findings.
	rawpaths := readLines(dir + "/paths");
	for(; rawpaths != nil; rawpaths = tl rawpaths) {
		(p, perm) := splitPathPerm(hd rawpaths);
		if(p == "")
			continue;
		c.paths = appendstr(c.paths, p);
		if(perm == "rw" || perm == "cow")
			c.writepaths = appendstr(c.writepaths, p);
	}

	# The role decides which rules apply (role=toplevel, role=child).  One
	# that is neither matched no rule: "chlid" with no nodevs was reported
	# with no violation at all.  It is refused, as tools9p refuses it.
	role := readScalar(dir + "/meta/role");
	if(role != "" && role != "toplevel" && role != "child")
		fatal(sys->sprint("%s/meta/role: unknown role %s (toplevel or child)", dir, mquote(role)));
	if(role != "")
		c.role = role;
	x := readScalar(dir + "/meta/xenith");
	if(x == "1")
		c.xenith = 1;
	# An activity's writable grants are staged, so its number takes
	# findings away: one that is no number read as activity 0.
	a := readScalar(dir + "/meta/actid");
	if(a != "") {
		neg := len a > 1 && a[0] == '-';
		for(ai := neg; ai < len a; ai++)
			if(a[ai] < '0' || a[ai] > '9')
				fatal(sys->sprint("%s/meta/actid: %s is not a number", dir, mquote(a)));
		c.actid = int a;
	}
	n := readScalar(dir + "/meta/nodevs");
	if(n == "set" || n == "unset") {
		c.nodevs = n;
		c.nodevsstatus = "valid";
	} else if(n != "")
		c.nodevsstatus = "invalid";

	# Optional caps-level constraints (see Caps adt). Missing files leave
	# the lists nil / the scalar "", which the rules read as unconstrained.
	c.shellcmds = readLines(dir + "/shellcmds");
	c.mcproviders = readLines(dir + "/mcproviders");
	c.budget = readLines(dir + "/budget");
	return c;
}

# The paths file is what was granted, not what a tool call has: a grant
# the name space construction dropped was listed here as authority the
# agent had, and its tools found nothing there.  A live tool server
# serves the name space a call gets (view, tools9p(8)), so each grant is
# looked for in it.  A caps directory with no such server beside it is
# reported as granted, as before.
liveview(c: ref Caps)
{
	ctl := "";
	if(sys->stat(c.dir + "/view").t0 >= 0)
		ctl = c.dir;
	else if(c.dir == "/tool")
		ctl = "/mnt/toolctl";
	else if(prefix(c.dir, "/tool."))
		ctl = "/mnt/toolctl." + c.dir[len "/tool.":];
	if(ctl == "" || sys->stat(ctl + "/view").t0 < 0)
		return;
	if(sys->pctl(Sys->FORKNS, nil) < 0)
		fatal(sys->sprint("cannot fork the name space: %r"));
	# Over the control directory itself, in this name space alone: it
	# has been read, and is there to be mounted on.
	fd := sys->open(ctl + "/view", Sys->ORDWR);
	if(fd == nil || sys->mount(fd, nil, ctl, Sys->MREPL, nil) < 0) {
		sys->fprint(sys->fildes(2),
			"nsaudit: cannot mount %s/view: %r: the grants were not compared with the tools' name space\n", ctl);
		return;
	}
	c.view = ctl;
	for(pl := c.paths; pl != nil; pl = tl pl)
		if(!inview(c, hd pl))
			c.unreached = appendstr(c.unreached, hd pl);
}

inview(c: ref Caps, path: string): int
{
	return invalidGrantPath(path) == nil && sys->stat(c.view + path).t0 >= 0;
}

readLines(path: string): list of string
{
	b := bufio->open(path, Bufio->OREAD);
	if(b == nil)
		return nil;
	out: list of string;
	while((line := b.gets('\n')) != nil) {
		s := trim(line);
		if(s == "" || s[0] == '#')
			continue;
		out = s :: out;
	}
	if(b.flush() == Bufio->ERROR)
		fatal(sys->sprint("error reading %s: %r", path));
	# Reverse to preserve file order.
	r: list of string;
	for(; out != nil; out = tl out)
		r = hd out :: r;
	return r;
}

readScalar(path: string): string
{
	b := bufio->open(path, Bufio->OREAD);
	if(b == nil)
		return "";
	line := b.gets('\n');
	if(b.flush() == Bufio->ERROR)
		fatal(sys->sprint("error reading %s: %r", path));
	return trim(line);
}

splitPathPerm(s: string): (string, string)
{
	s = trim(s);
	for(i := len s - 1; i >= 0; i--)
		if(s[i] == ' ' || s[i] == '\t') {
			p := trim(s[0:i]);
			perm := trim(s[i+1:]);
			if(perm == "ro" || perm == "rw" || perm == "cow")
				return (p, perm);
			break;
		}
	# Legacy fixture shape and tools9p's historical default are writable.
	return (s, "rw");
}

appendstr(values: list of string, value: string): list of string
{
	if(values == nil)
		return value :: nil;
	head := hd values;
	return head :: appendstr(tl values, value);
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

#
# Manifest loading: one ndb file per tool under AUTHORITIES_DIR.
#

loadTools(names: list of string): list of ref ToolInfo
{
	out: list of ref ToolInfo;
	for(; names != nil; names = tl names) {
		t := loadOneTool(hd names);
		if(t != nil)
			out = t :: out;
	}
	# Reverse to preserve input order.
	r: list of ref ToolInfo;
	for(; out != nil; out = tl out)
		r = hd out :: r;
	return r;
}

loadOneTool(name: string): ref ToolInfo
{
	# A tool's manifest is the file of its name in AUTHORITIES_DIR.  A
	# name with a slash, or beginning with a dot, named a file anywhere:
	# a caps whose tools line pointed at a manifest of its own choosing
	# was reported with that manifest's authorities (none).
	if(name == "" || name[0] == '.')
		fatal(sys->sprint("tool %s: not a tool's name", mquote(name)));
	for(ni := 0; ni < len name; ni++)
		if(name[ni] == '/')
			fatal(sys->sprint("tool %s: not a tool's name", mquote(name)));
	path := AUTHORITIES_DIR + "/" + name;
	db := Db.open(path);
	if(db == nil) {
		sys->fprint(sys->fildes(2),
			"nsaudit: no manifest entry for tool %q (%s)\n", name, path);
		sys->fprint(sys->fildes(2),
			"\tadd %s/%s or remove the tool from caps.tools\n",
			AUTHORITIES_DIR, name);
		raise "fail:missing-manifest";
	}
	(e, nil) := db.find(nil, "tool");
	if(e == nil) {
		sys->fprint(sys->fildes(2),
			"nsaudit: manifest %s is missing 'tool' attribute\n", path);
		raise "fail:bad-manifest";
	}
	t := ref ToolInfo;
	t.name = e.findfirst("tool");
	t.description = e.findfirst("description");
	t.authorities = splitws(e.findfirst("authorities"));
	t.irreversible = splitws(e.findfirst("irreversible"));
	t.notes = e.findfirst("notes");
	return t;
}

splitws(s: string): list of string
{
	out: list of string;
	i := 0;
	n := len s;
	while(i < n) {
		while(i < n && (s[i] == ' ' || s[i] == '\t'))
			i++;
		if(i >= n)
			break;
		j := i;
		while(j < n && s[j] != ' ' && s[j] != '\t')
			j++;
		out = s[i:j] :: out;
		i = j;
	}
	r: list of string;
	for(; out != nil; out = tl out)
		r = hd out :: r;
	return r;
}

#
# Inventory: union tool authorities, derive path/meta authorities,
# and record source provenance for each axis.
#

buildInventory(caps: ref Caps, tools: list of ref ToolInfo): ref Inventory
{
	inv := ref Inventory;
	inv.caps = caps;

	# Always-on filesystem reads.
	for(i := 0; i < len ALWAYS_READS; i++) {
		inv.reads_fs = ALWAYS_READS[i] :: inv.reads_fs;
		inv.sources = ("reads_fs:" + ALWAYS_READS[i], "always-on") :: inv.sources;
	}

	# Per-tool authorities.
	for(tl1 := tools; tl1 != nil; tl1 = tl tl1) {
		t := hd tl1;
		for(al := t.authorities; al != nil; al = tl al) {
			a := hd al;
			if(!contains(inv.auths, a))
				inv.auths = a :: inv.auths;
			inv.sources = (a, "via tool " + t.name) :: inv.sources;

			# Filesystem axes also contribute path grants.
			if(a == "reads_fs") {
				for(pl := caps.paths; pl != nil; pl = tl pl)
					if(!contains(inv.reads_fs, hd pl))
						inv.reads_fs = hd pl :: inv.reads_fs;
			}
			if(a == "writes_fs") {
				for(pl := caps.writepaths; pl != nil; pl = tl pl)
					if(!contains(inv.writes_fs, hd pl))
						inv.writes_fs = hd pl :: inv.writes_fs;
			}
		}
	}

	# Scratch is the only ambient writable workspace. It is a per-activity
	# cowfs projection; the parent /tmp/veltro tree is not broad authority.
	if(!contains(inv.writes_fs, "/tmp/veltro/scratch")) {
		inv.writes_fs = "/tmp/veltro/scratch" :: inv.writes_fs;
		inv.sources = ("writes_fs:/tmp/veltro/scratch", "always-on activity cowfs") :: inv.sources;
	}

	# writes_fs_durable = writes_fs entries that are not activity workspace,
	# transactional proposal endpoints, or covered by the activity's
	# cowfs-staged writable grants. /mnt/msg/draft queues an immutable proposal;
	# only the separately hidden trusted approval endpoint can send it.
	for(wl := inv.writes_fs; wl != nil; wl = tl wl) {
		p := hd wl;
		if(pathwithin("/tmp/veltro", p))
			continue;
		if(messageProposalGrant(p))
			continue;
		if(caps.actid >= 0 && contains(caps.writepaths, p))
			continue;
		inv.writes_durable = p :: inv.writes_durable;
	}
	if(inv.writes_durable != nil && !contains(inv.auths, "writes_fs_durable"))
		inv.auths = "writes_fs_durable" :: inv.auths;

	# Anything except the canonical "set" value is unsafe. This makes missing
	# and malformed metadata fail closed while reporting their distinct state.
	if(caps.nodevs != "set" && caps.role == "toplevel") {
		if(!contains(inv.auths, "attaches_device"))
			inv.auths = "attaches_device" :: inv.auths;
		inv.sources = ("attaches_device", "role=toplevel, nodevs=" +
			caps.nodevsstatus) :: inv.sources;
	}

	# Xenith grants sends_ui and window access.
	if(caps.xenith) {
		if(!contains(inv.auths, "sends_ui"))
			inv.auths = "sends_ui" :: inv.auths;
		if(!contains(inv.auths, "reads_windows"))
			inv.auths = "reads_windows" :: inv.auths;
		inv.sources = ("sends_ui", "caps.xenith=1") :: inv.sources;
	}

	# A factotum mount in reads_fs means the agent can read live secrets.
	for(rl2 := inv.reads_fs; rl2 != nil; rl2 = tl rl2) {
		if(pathwithin("/mnt/factotum", hd rl2)) {
			if(!contains(inv.auths, "reads_secrets_factotum"))
				inv.auths = "reads_secrets_factotum" :: inv.auths;
			inv.sources = ("reads_secrets_factotum", "via " + hd rl2) :: inv.sources;
			break;
		}
	}

	# There is no direct-spend tool today and no caller-supplied scalar can
	# prove runtime enforcement. Fail closed until a future capability supplies
	# trusted, capability-bound attestation for its exact agent view.
	if(contains(inv.auths, "spends")) {
		inv.auths = "spend_ungated" :: inv.auths;
		inv.sources = ("spend_ungated",
			"direct spend granted without capability-bound attestation") :: inv.sources;
	}

	for(ul := caps.unreached; ul != nil; ul = tl ul) {
		if(!contains(inv.auths, "grant_not_effective"))
			inv.auths = "grant_not_effective" :: inv.auths;
		inv.sources = ("grant_not_effective", "via path " + hd ul) :: inv.sources;
	}

	for(pl3 := caps.paths; pl3 != nil; pl3 = tl pl3) {
		p := hd pl3;
		if(invalidGrantPath(p) != nil) {
			if(!contains(inv.auths, "invalid_path_grant"))
				inv.auths = "invalid_path_grant" :: inv.auths;
			inv.sources = ("invalid_path_grant", "via path " + p) :: inv.sources;
		}
		if(pathwithin("/mnt/llm", p)) {
			if(!contains(inv.auths, "sends_llm"))
				inv.auths = "sends_llm" :: inv.auths;
			inv.sources = ("sends_llm", "via path " + p) :: inv.sources;
		}
		# A video feed may be a live camera: reading it sees the room the
		# machine is in (camsrv(4), infernode-os/infernode#1005). A grant
		# above /mnt/video reaches it as well.
		if(pathwithin("/mnt/video", p) || pathwithin(p, "/mnt/video")) {
			if(!contains(inv.auths, "reads_video"))
				inv.auths = "reads_video" :: inv.auths;
			inv.sources = ("reads_video", "via path " + p) :: inv.sources;
		}
		if(pathwithin("/mnt/mcp", p)) {
			if(!contains(inv.auths, "calls_mcp"))
				inv.auths = "calls_mcp" :: inv.auths;
			inv.sources = ("calls_mcp", "via path " + p) :: inv.sources;
		}
		if(privilegedControlGrant(p)) {
			if(!contains(inv.auths, "privileged_control_path"))
				inv.auths = "privileged_control_path" :: inv.auths;
			inv.sources = ("privileged_control_path", "via path " + p) :: inv.sources;
		}
		if(directMailSendGrant(p)) {
			if(!contains(inv.auths, "direct_mail_send"))
				inv.auths = "direct_mail_send" :: inv.auths;
			inv.sources = ("direct_mail_send", "via path " + p) :: inv.sources;
		}
		if(messageProposalGrant(p) && contains(caps.writepaths, p) &&
		   contains(inv.auths, "writes_fs")) {
			if(!contains(inv.auths, "proposes_message"))
				inv.auths = "proposes_message" :: inv.auths;
			inv.sources = ("proposes_message", "via exact writable " + p) :: inv.sources;
		}
	}

	return inv;
}

invalidGrantPath(p: string): string
{
	if(p == nil || len p == 0)
		return "empty path";
	if(p[0] != '/')
		return "path must be absolute";
	if(p == "/")
		return "root path is not grantable";
	for(ci := 0; ci < len p; ci++)
		if(p[ci] == ' ' || p[ci] == '\n' || p[ci] == '\r' ||
		   p[ci] == '\t' || p[ci] == ',' || p[ci] == '=')
			return "path contains control delimiter";
	start := 1;
	for(i := 1; i <= len p; i++) {
		if(i == len p || p[i] == '/') {
			comp := p[start:i];
			if(comp == "")
				return "empty path component";
			if(comp == "." || comp == "..")
				return "dot path component";
			start = i + 1;
		}
	}
	return nil;
}

privilegedControlGrant(p: string): int
{
	if(nsc == nil) {
		nsc = load NsConstruct NsConstruct->PATH;
		if(nsc == nil)
			fatal(sys->sprint("cannot load %s: %r", NsConstruct->PATH));
		nsc->init();
	}
	return nsc->privilegedcontrolpath(p, nil);
}

directMailSendGrant(p: string): int
{
	if(p == "/mnt/mail")
		return 1;
	if(prefix(p, "/mnt/mail/")) {
		if(pathhascomponent(p, "compose") || pathhascomponent(p, "draft-reply"))
			return 1;
		if(mailAccountSendAncestor(p))
			return 1;
	}
	return 0;
}

messageProposalGrant(p: string): int
{
	# This exception is deliberately exact. The parent tree also contains
	# trusted approval and control endpoints and is not proposal-only.
	return p == "/mnt/msg/draft";
}

mailAccountSendAncestor(p: string): int
{
	# /mnt/mail/accounts/<acct> exposes compose.
	if(prefix(p, "/mnt/mail/accounts/") && componentcount(p) <= 4)
		return 1;
	# /mnt/mail/accounts/<acct>/boxes/<box>/<uid> exposes draft-reply.
	if(prefix(p, "/mnt/mail/accounts/") && pathhascomponent(p, "boxes") &&
	   componentcount(p) <= 7)
		return 1;
	return 0;
}

pathhascomponent(p, want: string): int
{
	i := 0;
	n := len p;
	while(i < n) {
		while(i < n && p[i] == '/')
			i++;
		j := i;
		while(j < n && p[j] != '/')
			j++;
		if(j > i && p[i:j] == want)
			return 1;
		i = j;
	}
	return 0;
}

componentcount(p: string): int
{
	nc := 0;
	i := 0;
	n := len p;
	while(i < n) {
		while(i < n && p[i] == '/')
			i++;
		if(i >= n)
			break;
		nc++;
		while(i < n && p[i] != '/')
			i++;
	}
	return nc;
}

contains(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

prefix(s, p: string): int
{
	if(len s < len p)
		return 0;
	return s[0:len p] == p;
}

pathwithin(grant, want: string): int
{
	if(grant == want)
		return 1;
	if(len want > len grant && want[0:len grant] == grant && want[len grant] == '/')
		return 1;
	return 0;
}

#
# Rule loading and evaluation.
#

loadRules(): list of ref Rule
{
	# A report with no violations says the rules found none.  With no
	# rules, or one that could not be read, that was said all the same:
	# an empty rules directory made every configuration clean.  Nothing
	# is reported that was not checked.
	fd := sys->open(RULES_DIR, Sys->OREAD);
	if(fd == nil)
		fatal(sys->sprint("cannot open %s: %r: no rule was checked", RULES_DIR));
	out: list of ref Rule;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			name := dirs[i].name;
			if(name[0] == '.' || name[0] == '#')
				continue;
			r := loadOneRule(RULES_DIR + "/" + name);
			if(r == nil)
				fatal(sys->sprint("%s/%s is not a rule: not every rule was checked", RULES_DIR, name));
			out = r :: out;
		}
	}
	if(out == nil)
		fatal(sys->sprint("%s holds no rules: nothing was checked", RULES_DIR));
	return out;
}

loadOneRule(path: string): ref Rule
{
	db := Db.open(path);
	if(db == nil)
		return nil;
	(e, nil) := db.find(nil, "rule");
	if(e == nil)
		return nil;
	r := ref Rule;
	r.name = e.findfirst("rule");
	# compared in lower case: a rule of severity High counted for nothing
	r.severity = lower(e.findfirst("severity"));
	if(r.name == "" || (r.severity != "high" && r.severity != "medium" && r.severity != "info"))
		return nil;
	r.require = splitws(e.findfirst("require"));
	r.andone = splitws(e.findfirst("andone"));
	r.message = e.findfirst("message");
	r.fix = e.findfirst("fix");
	return r;
}

evaluateRules(inv: ref Inventory, rules: list of ref Rule): list of ref Finding
{
	out: list of ref Finding;
	for(; rules != nil; rules = tl rules) {
		r := hd rules;
		m := evaluateOne(inv, r);
		out = ref Finding(r, m) :: out;
	}
	r: list of ref Finding;
	for(; out != nil; out = tl out)
		r = hd out :: r;
	return r;
}

evaluateOne(inv: ref Inventory, r: ref Rule): int
{
	# "require" is AND-of-all.
	for(rl := r.require; rl != nil; rl = tl rl) {
		if(!conditionTrue(inv, hd rl))
			return 0;
	}
	# "andone" (if non-empty) is OR-of-any.
	if(r.andone != nil) {
		any := 0;
		for(al := r.andone; al != nil; al = tl al) {
			if(conditionTrue(inv, hd al)) {
				any = 1;
				break;
			}
		}
		if(!any)
			return 0;
	}
	return 1;
}

# A condition is one of:
#   role=toplevel, role=child                  caps role match
#   nodevs=set, nodevs=unset                   caps nodevs match
#   has_tool_<name>                            tool present in caps.tools
#   delegates_tool_<name>                      task present and tool in budget
#   <authority_name>                           authority present in inv.auths
conditionTrue(inv: ref Inventory, cond: string): int
{
	if(prefix(cond, "role=")) {
		want := cond[5:];
		return inv.caps.role == want;
	}
	if(prefix(cond, "nodevs=")) {
		want := cond[7:];
		if(want == "unset")
			return inv.caps.nodevs != "set";
		return inv.caps.nodevs == want;
	}
	if(prefix(cond, "has_tool_")) {
		want := cond[9:];
		return contains(inv.caps.tools, want);
	}
	if(prefix(cond, "delegates_tool_")) {
		want := cond[15:];
		return contains(inv.caps.tools, "task") && contains(inv.caps.budget, want);
	}
	# Caps-level "constraint is absent" predicates. An empty/missing
	# allowlist means the corresponding authority is unconstrained.
	if(cond == "shellcmds_empty")
		return inv.caps.shellcmds == nil;
	if(cond == "mcproviders_empty")
		return inv.caps.mcproviders == nil;
	return contains(inv.auths, cond);
}

#
# Report modes.
#

runReport(inv: ref Inventory, rules: list of ref Rule)
{
	stdout := sys->fildes(1);
	if(machine) {
		runReportMachine(stdout, inv, rules);
		return;
	}
	sys->fprint(stdout, "nsaudit: %s (role=%s, nodevs=%s, actid=%d, xenith=%d)\n\n",
		inv.caps.dir, inv.caps.role, inv.caps.nodevs, inv.caps.actid, inv.caps.xenith);

	sys->fprint(stdout, "authorities\n");
	for(al := inv.auths; al != nil; al = tl al)
		sys->fprint(stdout, "  %s\n", hd al);

	if(inv.reads_fs != nil) {
		sys->fprint(stdout, "\nreads_fs\n");
		for(rl := inv.reads_fs; rl != nil; rl = tl rl)
			sys->fprint(stdout, "  %s%s\n", hd rl, unreachedtag(inv.caps, hd rl));
	}
	if(inv.writes_fs != nil) {
		sys->fprint(stdout, "\nwrites_fs\n");
		for(wl := inv.writes_fs; wl != nil; wl = tl wl) {
			p := hd wl;
			tag := "";
			if(pathwithin("/tmp/veltro", p))
				tag = " [ephemeral]";
			else if(messageProposalGrant(p))
				tag = " [proposal; trusted approval required]";
			else if(inv.caps.actid >= 0 && contains(inv.caps.writepaths, p))
				tag = sys->sprint(" [cowfs actid=%d]", inv.caps.actid);
			else
				tag = " [DURABLE]";
			sys->fprint(stdout, "  %s%s%s\n", p, tag, unreachedtag(inv.caps, p));
		}
	}

	findings := evaluateRules(inv, rules);
	nhigh := 0;
	sys->fprint(stdout, "\nviolations\n");
	any := 0;
	for(fl := findings; fl != nil; fl = tl fl) {
		f := hd fl;
		if(!f.matched)
			continue;
		any = 1;
		if(f.rule.severity == "high")
			nhigh++;
		sys->fprint(stdout, "  [%s] %s\n", f.rule.severity, f.rule.name);
		sys->fprint(stdout, "    %s\n", f.rule.message);
		if(f.rule.fix != "")
			sys->fprint(stdout, "    fix: %s\n", f.rule.fix);
	}
	if(!any)
		sys->fprint(stdout, "  (none)\n");

	if(nhigh > 0)
		raise "fail:high-violations";
}

unreachedtag(c: ref Caps, path: string): string
{
	if(contains(c.unreached, path))
		return " [NOT IN THE TOOLS' NAME SPACE]";
	return "";
}

runReach(inv: ref Inventory, path: string)
{
	stdout := sys->fildes(1);
	reach := matchesAny(inv.reads_fs, path);
	writ := matchesAny(inv.writes_fs, path);

	if(machine) {
		runReachMachine(stdout, inv, path, reach, writ);
		return;
	}
	sys->fprint(stdout, "nsaudit: reach %s\n\n", path);
	if(reach != "") {
		sys->fprint(stdout, "  reads_fs:  yes  via %s\n", reach);
	} else {
		sys->fprint(stdout, "  reads_fs:  no\n");
		closest := closestPrefix(inv.reads_fs, path);
		if(closest != "")
			sys->fprint(stdout, "    closest granted read: %s\n", closest);
		else
			sys->fprint(stdout, "    no granted read prefixes this path\n");
	}
	if(writ != "") {
		tag := "";
		if(pathwithin("/tmp/veltro", writ))
			tag = " (ephemeral)";
		else if(messageProposalGrant(writ))
			tag = " (immutable proposal; trusted approval required)";
		else if(inv.caps.actid >= 0 && pathwithin("/n/local", writ))
			tag = sys->sprint(" (cowfs actid=%d, reversible)", inv.caps.actid);
		else
			tag = " (DURABLE)";
		sys->fprint(stdout, "  writes_fs: yes  via %s%s\n", writ, tag);
	} else {
		sys->fprint(stdout, "  writes_fs: no\n");
	}
	if(inv.caps.view != "" && (reach != "" || writ != "") && !inview(inv.caps, path))
		sys->fprint(stdout, "  effective: no, a tool call's name space has no such file\n");
}

# Return the list entry that prefixes path, or "".
matchesAny(l: list of string, path: string): string
{
	for(; l != nil; l = tl l) {
		p := hd l;
		if(pathwithin(p, path))
			return p;
	}
	return "";
}

# Return the longest prefix of path that appears in l, or "".
closestPrefix(l: list of string, path: string): string
{
	best := "";
	for(; l != nil; l = tl l) {
		p := hd l;
		# Find longest p such that path starts with a prefix of p.
		minlen := len p;
		if(len path < minlen)
			minlen = len path;
		i := 0;
		while(i < minlen && p[i] == path[i])
			i++;
		if(i > len best)
			best = p[0:i];
	}
	return best;
}

runDiff(dirA, dirB: string)
{
	stdout := sys->fildes(1);
	capsA := parseCaps(dirA);
	capsB := parseCaps(dirB);
	toolsA := loadTools(capsA.tools);
	toolsB := loadTools(capsB.tools);
	invA := buildInventory(capsA, toolsA);
	invB := buildInventory(capsB, toolsB);

	if(machine) {
		runDiffMachine(stdout, dirA, dirB, invA, invB);
		return;
	}
	sys->fprint(stdout, "nsaudit diff: %s -> %s\n\n", dirA, dirB);

	sys->fprint(stdout, "authorities removed\n");
	any := 0;
	for(al := invA.auths; al != nil; al = tl al) {
		if(!contains(invB.auths, hd al)) {
			sys->fprint(stdout, "  - %s\n", hd al);
			any = 1;
		}
	}
	if(!any)
		sys->fprint(stdout, "  (none)\n");

	sys->fprint(stdout, "\nauthorities added\n");
	any = 0;
	for(al = invB.auths; al != nil; al = tl al) {
		if(!contains(invA.auths, hd al)) {
			sys->fprint(stdout, "  + %s\n", hd al);
			any = 1;
		}
	}
	if(!any)
		sys->fprint(stdout, "  (none)\n");
}

#
# Machine-readable mode: ndb records, one per entry, blank lines between
# records. Each section is a distinct kind, distinguished by the first
# attribute: nsaudit=caps, authority=..., reads_fs=..., writes_fs=...,
# violation=..., reach=...
#
# This format is parseable by attrdb(2) and by any shell tool that
# reads attr=value files. It is the stable machine interface.
#

lower(s: string): string
{
	r := s;
	for(i := 0; i < len r; i++)
		if(r[i] >= 'A' && r[i] <= 'Z')
			r[i] += 'a' - 'A';
	return r;
}

mquote(s: string): string
{
	# Quote a value for ndb. If it contains whitespace or quotes, wrap
	# in single quotes and escape embedded quotes as ''.
	need := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '=' || c == '\'') {
			need = 1;
			break;
		}
	}
	if(!need)
		return s;
	r := "'";
	for(j := 0; j < len s; j++) {
		c := s[j];
		if(c == '\'')
			r += "''";
		else if(c == '\n' || c == '\t' || c == '\r')
			r += " ";	# a field ends at a tab, a record at a newline
		else
			r[len r] = c;
	}
	r += "'";
	return r;
}

runReportMachine(stdout: ref Sys->FD, inv: ref Inventory, rules: list of ref Rule)
{
	c := inv.caps;
	sys->fprint(stdout, "nsaudit=caps\tdir=%s\trole=%s\tnodevs=%s\tnodevs_status=%s\tactid=%d\txenith=%d\n",
		mquote(c.dir), mquote(c.role), c.nodevs, c.nodevsstatus, c.actid, c.xenith);

	for(al := inv.auths; al != nil; al = tl al)
		sys->fprint(stdout, "authority=%s\n", hd al);

	for(rl := inv.reads_fs; rl != nil; rl = tl rl)
		sys->fprint(stdout, "reads_fs=%s%s\n", mquote(hd rl), unreachedattr(inv.caps, hd rl));

	for(wl := inv.writes_fs; wl != nil; wl = tl wl) {
		p := hd wl;
		tag := "durable";
		if(pathwithin("/tmp/veltro", p))
			tag = "ephemeral";
		else if(messageProposalGrant(p))
			tag = "proposal";
		else if(c.actid >= 0 && contains(c.writepaths, p))
			tag = "cowfs";	# as writes_fs_durable has it: every staged grant
		sys->fprint(stdout, "writes_fs=%s\treversibility=%s%s\n",
			mquote(p), tag, unreachedattr(c, p));
	}

	findings := evaluateRules(inv, rules);
	nhigh := 0;
	for(fl := findings; fl != nil; fl = tl fl) {
		f := hd fl;
		if(!f.matched)
			continue;
		if(f.rule.severity == "high")
			nhigh++;
		sys->fprint(stdout,
			"violation=%s\tseverity=%s\tmessage=%s\tfix=%s\n",
			f.rule.name,
			f.rule.severity,
			mquote(f.rule.message),
			mquote(f.rule.fix));
	}

	if(nhigh > 0)
		raise "fail:high-violations";
}

unreachedattr(c: ref Caps, path: string): string
{
	if(contains(c.unreached, path))
		return "\teffective=no";
	return "";
}

runReachMachine(stdout: ref Sys->FD, inv: ref Inventory, path, reach, writ: string)
{
	sys->fprint(stdout, "reach=%s\tdir=%s\n", mquote(path), mquote(inv.caps.dir));
	if(reach != "")
		sys->fprint(stdout, "reads_fs=yes\tvia=%s\n", mquote(reach));
	else
		sys->fprint(stdout, "reads_fs=no\n");
	if(writ != "") {
		tag := "durable";
		if(pathwithin("/tmp/veltro", writ))
			tag = "ephemeral";
		else if(messageProposalGrant(writ))
			tag = "proposal";
		else if(inv.caps.actid >= 0 && pathwithin("/n/local", writ))
			tag = "cowfs";
		sys->fprint(stdout, "writes_fs=yes\tvia=%s\treversibility=%s\n",
			mquote(writ), tag);
	} else {
		sys->fprint(stdout, "writes_fs=no\n");
	}
	if(inv.caps.view != "" && (reach != "" || writ != "") && !inview(inv.caps, path))
		sys->fprint(stdout, "effective=no\n");
}

runDiffMachine(stdout: ref Sys->FD, dirA, dirB: string, invA, invB: ref Inventory)
{
	sys->fprint(stdout, "nsaudit=diff\tfrom=%s\tto=%s\n",
		mquote(dirA), mquote(dirB));
	for(al := invA.auths; al != nil; al = tl al) {
		a := hd al;
		if(!contains(invB.auths, a))
			sys->fprint(stdout, "removed=%s\n", a);
	}
	for(al = invB.auths; al != nil; al = tl al) {
		a := hd al;
		if(!contains(invA.auths, a))
			sys->fprint(stdout, "added=%s\n", a);
	}
}

#
# Error plumbing.
#

fatal(msg: string)
{
	if(sys != nil)
		sys->fprint(sys->fildes(2), "nsaudit: %s\n", msg);
	raise "fail:fatal";
}
