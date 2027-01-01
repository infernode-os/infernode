implement Tools9p;

#
# tools9p - Tool Filesystem Server for Veltro Agent
#
# Registry-based 9P file server. Unlike OODA's tools9p which filters from
# a full list, Veltro's tools9p takes an explicit tool list and ONLY serves
# those tools. If a tool isn't in the registry, it doesn't exist.
#
# This is the "build up" model:
#   - Start with nothing
#   - Only serve what was explicitly requested
#   - No concept of "unavailable" tools
#
# Usage:
#   tools9p read list             # Serve only read and list tools
#   tools9p -D read list find     # With debug tracing
#   tools9p -m /mytool read       # Custom mount point
#
# Filesystem structure:
#   /tool/
#   ├── tools        (r)   List available tool names
#   ├── grantable    (r)   Tools this agent may delegate, with summaries
#   ├── help         (rw)  Write name, read documentation
#   ├── ctl          (rw)  trusted control plane (user/UI only)
#   ├── provision    (rw)  child-task provisioning (narrowing only)
#   ├── _registry    (r)   Space-separated tool names
#   ├── paths        (r)   Effective namespace capabilities
#   ├── activity     (r)   Activity identifier
#   ├── meta/        (dir) Audit metadata scalars
#   └── <tool>/      (dir) Per-tool directory
#       ├── ctl      (rw)  Write args, read result
#       ├── run      (rw)  Write args, read result (alias of ctl, per INFR-2)
#       │                  e.g. /tool/limbo/run authors Limbo via limbo->exec()
#       ├── doc      (r)   Tool documentation
#       └── schema   (r)   OpenAI function-schema JSON (per INFR-126)
#

include "sys.m";
	sys: Sys;
	Qid: import Sys;

include "draw.m";

include "arg.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm, Ebadarg: import styxservers;

include "string.m";
	str: String;

include "daytime.m";
	daytime: Daytime;

include "tool.m";

include "nsconstruct.m";
	nsc: NsConstruct;
	ambientauthoritypath, asciilower, mailaccountancestor, pathhascomponent, pathwithin, prefix, validatepath: import nsc;

include "audit.m";

include "veltrosrv.m";

include "post9p.m";

Tools9p: module {
	init: fn(nil: ref Draw->Context, nil: list of string);
	# A child task's tools9p, started by its parent's provisionrun: ready
	# is sent "" once its first name space is made, or why it was not.
	provisioned: fn(args: list of string, ready: chan of string);

	# An agent's tool service, started by its parent's tools9p in the
	# agent's own name space (agentproc): up its account on its parent's
	# tree file, tree the tree's name, id the agent's.  ready as for
	# provisioned.
	agent: fn(args: list of string, up: ref Sys->FD, tree: string, id: int, ready: chan of string);

	# A child this agent has made, alive.
	Agent: adt {
		id:	int;
		pid:	int;			# its process: killtree ends it and all below
		up:	int;			# its views are posted
		session: int;			# whose it is: its maker's (sessionkey)
		stop:	chan of int;		# to its process: stop its turns
		at:	string;			# not made here: where the user mounted it (lend)
		convs:	list of ref Conv;	# and the conversations with it
		lock:	chan of int;		# held while one is opened
	};

	# A conversation with a lent agent: a session of the far harness's,
	# one for each view of this server that has written to it.
	Conv: adt {
		session: int;			# whose (sessionkey)
		sess:	string;			# its name there
		key:	int;			# in notify, late and answered: below 0
		end:	chan of int;		# to the proc that holds it open
	};
	# An account on the tree file: the agents alive below its holder.
	Account: adt {
		fid:	int;
		n:	int;
		ans:	array of byte;		# the answer to its last request
	};
	Limit: adt {
		name:	string;
		val:	int;
	};
};

# Qid types for synthetic files
Qroot, Qtools, Qhelp, Qregistry, Qctl, Qpaths, Qbudget, Qactivity, Qprovision,
	Qmeta, Qmetarole, Qmetaxenith, Qmetaactid, Qmetanodevs, Qgrantable,
	Qns, Qevent, Qview, Qmetaaudit, Qsessions, Qstore, Qsessnew,
	Qagent, Qagentnew, Qagentctl, Qagentlimits, Qagentk, Qtree: con iota;
Qtoolbase: con 100;       # Tool qid blocks start at 100
TOOL_STRIDE: con 5;       # Qids per tool: 0=dir, 1=ctl, 2=doc, 3=schema, 4=run
Qtool_dir: con 0;         # Offset: tool directory
Qtool_ctl: con 1;         # Offset: ctl subfile (write args, read result)
Qtool_doc: con 2;         # Offset: doc subfile (read-only documentation)
Qtool_schema: con 3;      # Offset: schema subfile (OpenAI function-schema JSON)
Qtool_run: con 4;         # Offset: run subfile (write args, read result — alias of ctl, INFR-2)

# Tool info structure
ToolInfo: adt {
	name:    string;         # Tool name (lowercase)
	path:    string;         # Path to .dis module
	mod:     Tool;           # Loaded module (nil if not yet loaded)
	qid:     int;            # Qid for this tool
	result:  array of byte;  # Last execution result
};

# What each loaded tool's calls read beyond the agent's grants, from the
# paths= of its authority manifest, checked when it is loaded.
manifestgrants: list of (string, list of string);

stderr: ref Sys->FD;
user: string;
tools: list of ref ToolInfo;     # active (exposed) tools; mutated by serveloop, read by asyncexec (snapshot-safe)
alltools: list of ref ToolInfo;  # pre-loaded inactive tools (available for ctl-add)

# Bound namespace paths with per-path permissions.
# Each entry is "path perm" where perm is "ro" or "rw".
# bindpath's default perm is "rw"; a -p path that names none is "ro".
# This is the only list of path grants, so that a change made through ctl
# reaches every one: -p paths with no perm were in a list of their own,
# and unbindpath of one was reported done with the grant left in force.
BoundPath: adt {
	path: string;
	perm: string;  # "ro" or "rw"
};
boundpaths: list of ref BoundPath;  # Explicit ordinary path capabilities
budget: list of string;    # Tools delegatable to child tasks (-b flag)
activityid := 0;           # Activity ID this tools9p serves (-a flag)
mountpt_g := "/tool";      # This instance's mount point (set from -m flag)
verbose := 0;              # Verbose logging (-v flag); forwarded to child lucibridge
# Agent metadata exposed read-only at /tool/meta/ for nsaudit (INFR-18).
# The role is declared by whoever launches this tools9p; the provisioning
# path passes the child value (see provisionchild).
agentrole := "toplevel";   # "toplevel" | "child" (-r flag)
# Not declared: every tool this server runs is run by asyncexec, which
# applies NODEVS (exec's wrapper applies its own) or refuses the call, so
# no tool reached through /tool can attach a device (INFR-456).
agentnodevs: con "set";
vers: int;

# Shadow directories for per-invocation namespace restriction
# Must match SHADOW_BASE in nsconstruct.b
SHADOW_BASE: con "/tmp/.veltro-ns/shadow";
AUDIT_DIR: con "/tmp/.veltro-ns/audit";	# nsconstruct's

# Buffered channel for async shadow dir cleanup; asyncexec sends PID when done.
# Reclaim, with linger set, waits until the call's process group is empty:
# a spawn call's subagents live in name spaces built on its shadows.
Reclaim: adt {
	pid:	int;
	linger:	int;
	ack:	chan of int;	# linger: sent to once the group is watched
};
cleanupchan: chan of ref Reclaim;
# The shadows each call's restriction made, by the call's pid
# (applynsrestriction records them, removepidshadows takes them).  A
# shadow's name begins with its maker's pid, but another emulator
# sharing /tmp (Lucifer and a standalone Xenith both use
# ~/.infernode/tmp) has the same pids: removing every "PID-" name took
# that emulator's live shadows, and the names its calls were bound
# through went with them ("'/mnt' file does not exist" in the middle of
# a call: subagents could not open a model session).
callshadows: list of (int, list of string);
shadowlock: chan of int;
# `activity create` plus the following activity-list read is one allocation
# transaction. The long-lived dispatcher owns its serialization (INFR-362).
taskcreatelock: chan of int;
ProvisionState: adt {
	id: int;
	state: string;
};
provisionstates: list of ref ProvisionState;
helpresult: array of byte;  # Last help query result (global, not per-fid)
manifestgate: chan of int;  # Closed startup manifest phase before tool calls
provready: chan of string;	# a provisioned child's parent, told when it is ready
evpostc: chan of string;    # events posted by procs other than serveloop
# A call's answer goes to its caller through the serve loop, which knows
# whether the caller has flushed it meanwhile.
Callanswer: adt {
	cr:	ref Callreply;
	r:	ref Rmsg;
};
answerc: chan of ref Callanswer;
serving := 1;
nextqid := 0;	# the next tool's block of qids; only grows

# The agent tree this server is part of, and this agent's id in it (0:
# the root, the tools9p started by hand).  The rest is in files (treereq).
treename: string;			# agent K is posted as #sagent.<treename>.K
myid := 0;
up: ref Sys->FD;			# not the root: its account on its parent's tree file
agents: list of ref Agent;		# its children, alive; replaced, not changed in place
agl: chan of int;			# held while agents changes
accounts: list of ref Account;		# the tree file's fids (serve loop only)
treel: chan of int;			# held while a request is on up
limits: list of ref Limit;		# the root's
nextid := 1;				# the root's: no id is used twice in a tree
LIMITSFILE: con "/lib/veltro/limits";	# the limits a root starts with

# Mapping from tool name to .dis path
# Veltro tools are in /dis/veltro/tools/
TOOL_PATHS := array[] of {
	# Core file operations
	("read",    "/dis/veltro/tools/read.dis"),
	("list",    "/dis/veltro/tools/list.dis"),
	("find",    "/dis/veltro/tools/find.dis"),
	("search",  "/dis/veltro/tools/search.dis"),
	("write",   "/dis/veltro/tools/write.dis"),
	("edit",    "/dis/veltro/tools/edit.dis"),
	# Execution
	("exec",    "/dis/veltro/tools/exec.dis"),
	("launch",  "/dis/veltro/tools/launch.dis"),
	("spawn",   "/dis/veltro/tools/spawn.dis"),
	# UI
	("xenith",  "/dis/veltro/tools/xenith.dis"),
	("present", "/dis/veltro/tools/present.dis"),
	("gap",     "/dis/veltro/tools/gap.dis"),
	# New tools (Phase 1c)
	("diff",    "/dis/veltro/tools/diff.dis"),
	("json",    "/dis/veltro/tools/json.dis"),
	("webfetch", "/dis/veltro/tools/webfetch.dis"),
	("git",     "/dis/veltro/tools/git.dis"),
	("grep",    "/dis/veltro/tools/grep.dis"),
	("memory",  "/dis/veltro/tools/memory.dis"),
	("todo",    "/dis/veltro/tools/todo.dis"),
	# Network tools
	("websearch", "/dis/veltro/tools/websearch.dis"),
	# Mail: read-only client over mail9p's read-only view. See man/4/mail9p.
	("mail", "/dis/veltro/tools/mail.dis"),
	# Calendar: read-only client over calendar9p (/mnt/cal)
	("calendar", "/dis/veltro/tools/calendar.dis"),
	# Web browsing
	("browse",    "/dis/veltro/tools/browse.dis"),
	("charon",    "/dis/veltro/tools/charon.dis"),
	# Where this machine is (requires gpsfs at /mnt/gps; read only)
	("gps",     "/dis/veltro/tools/gps.dis"),
	# Speech tools (require /mnt/speech via speech9p)
	("say",     "/dis/veltro/tools/say.dis"),
	("hear",    "/dis/veltro/tools/hear.dis"),
	# What is in a picture (requires visionfs at /mnt/vision)
	("vision",  "/dis/veltro/tools/vision.dis"),
	("editor", "/dis/veltro/tools/editor.dis"),
	("shell", "/dis/veltro/tools/shell.dis"),
	# Fractal viewer control (requires fractals running)
	("fractal", "/dis/veltro/tools/fractal.dis"),
	# Man page viewer control (requires wm/man running)
	("man", "/dis/veltro/tools/man.dis"),
	# Matrix compositional module runtime (requires wm/matrix running)
	("matrix", "/dis/veltro/tools/matrix.dis"),
	# Pictures of this activity's windows (wmsrv wsys at /mnt/wsys)
	("window", "/dis/veltro/tools/window.dis"),
	# Task delegation (requires luciuisrv)
	("task",    "/dis/veltro/tools/task.dis"),
	# Agents made, told, read and closed (/tool/agents)
	("agent",   "/dis/veltro/tools/agent.dis"),
	# Structured planning
	("plan",    "/dis/veltro/tools/plan.dis"),
	# Knowledge base operations via wiki9p
	("wiki",    "/dis/veltro/tools/wiki.dis"),
	# Credential management (launches GUI, no key access)
	("keyring", "/dis/veltro/tools/keyring.dis"),
	# Wallet operations (crypto/fiat payments via wallet9p)
	("wallet",  "/dis/veltro/tools/wallet.dis"),
	# Paid web fetch (x402 payment-enabled HTTP client)
	("payfetch", "/dis/veltro/tools/payfetch.dis"),
	# Limbo authoring via LLM-as-tool (delegates to devstral-limbo-v3
	# through a private /mnt/llm session). See appl/veltro/tools/limbo.b
	# and docs/LLM-AS-TOOL.md.
	("limbo",   "/dis/veltro/tools/limbo.dis"),
	# Phone bridge tools (mobile builds + desktops mounting a phone).
	# `findtool()` lookups in the auto-grant block below check
	# TOOL_PATHS, so these must be listed here — without them the
	# auto-grant of /phone to subagent namespaces silently no-ops.
	("sms",      "/dis/veltro/tools/sms.dis"),
	("dial",     "/dis/veltro/tools/dial.dis"),
	("contacts", "/dis/veltro/tools/contacts.dis"),
};

# Built here and not offered: http dials any host and method, which the
# fetch tools do with checks of their own; mount is a stub that says the
# user mounts.  Not taken from /dis/veltro/tools either.
WITHHELD := array[] of { "http", "mount" };

# A tool tools9p's table does not name is the name space's: a module
# bound into /dis/veltro/tools, with its authority manifest in
# /lib/veltro/nsaudit/authorities and its documentation in
# /lib/veltro/tools.  It is offered only with a manifest that names it,
# as every tool of the table has one, so that what it may do is written
# down where nsaudit(8) and a reviewer read it.  (path, nil), or
# (nil, why not).
foundtool(name: string): (string, string)
{
	if(!validtooltoken(name) || str->tolower(name) != name)
		return (nil, "not a tool name");
	for(i := 0; i < len WITHHELD; i++)
		if(WITHHELD[i] == name)
			return (nil, "withheld");
	path := "/dis/veltro/tools/" + name + ".dis";
	if(sys->stat(path).t0 < 0)
		return (nil, "no " + path);
	(err, nil, nil) := nsc->toolmanifest(name);
	if(err != nil)
		return (nil, err);
	(nil, perr) := manifestpaths(name);
	if(perr != nil)
		return (nil, perr);
	return (path, nil);
}

# The modules in /dis/veltro/tools that the table does not name.
foundtools(): list of string
{
	fd := sys->open("/dis/veltro/tools", Sys->OREAD);
	if(fd == nil)
		return nil;
	names: list of string;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			nm := d[i].name;
			if(len nm <= 4 || nm[len nm - 4:] != ".dis")
				continue;
			nm = nm[0:len nm - 4];
			if(tablepath(nm) == nil && !strlist_contains(names, nm))
				names = nm :: names;
		}
	}
	return names;
}

usage()
{
	sys->fprint(stderr, "Usage: tools9p [-DvN] [-a activityid] [-r role] [-m mountpoint] [-b tool,tool,...] [-p path[:ro|:rw]] ... tool [tool ...]\n");
	sys->fprint(stderr, "  -D            Enable 9P debug tracing\n");
	sys->fprint(stderr, "  -v            Verbose logging (forwarded to child lucibridge)\n");
	sys->fprint(stderr, "  -r role       Agent role for /tool/meta: toplevel (default) or child\n");
	sys->fprint(stderr, "  -N            Accepted and ignored: tools always run with NODEVS\n");
	sys->fprint(stderr, "  -m mountpoint Mount point (default: /tool)\n");
	sys->fprint(stderr, "  -b tools      Delegation budget: the maximum tool set a child/subagent\n");
	sys->fprint(stderr, "                may ever be granted (comma-separated; children narrow, never expand)\n");
	sys->fprint(stderr, "  -p path       Expose extra path to agent namespace (repeatable; :ro/:rw\n");
	sys->fprint(stderr, "                makes it a typed grant). e.g. -p /dis/wm for GUI app discovery\n");
	sys->fprint(stderr, "\n");
	sys->fprint(stderr, "Available tools:\n");
	sys->fprint(stderr, "  Core:    read, list, find, search, grep, write, edit\n");
	sys->fprint(stderr, "  Execute: exec, launch, agent\n");
	sys->fprint(stderr, "  UI:      xenith, ask, present, gap\n");
	sys->fprint(stderr, "  Utils:   diff, json, webfetch, git, memory, todo, websearch\n");
	sys->fprint(stderr, "  Vision:  vision, gpu\n");
	raise "fail:usage";
}

controlmount(mpt: string): string
{
	if(mpt == "/tool")
		return "/mnt/toolctl";
	if(len mpt > 6 && mpt[0:6] == "/tool.")
		return "/mnt/toolctl." + mpt[6:];
	return "/mnt/toolctl";
}

nomod(s: string)
{
	sys->fprint(stderr, "tools9p: can't load %s: %r\n", s);
	raise "fail:load";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
	# Not one of the standard three: every call keeps this descriptor
	# and takes /dev/null as its descriptor 0.
	held: list of ref Sys->FD;
	stderr = sys->fildes(2);
	for(;;) {
		if(stderr == nil)
			stderr = sys->open("/dev/null", Sys->OWRITE);
		if(stderr == nil || stderr.fd > 2)
			break;
		held = stderr :: held;
		stderr = sys->fildes(2);
	}
	held = nil;
	if(stderr == nil)
		raise "fail:no standard error";

	styx = load Styx Styx->PATH;
	if(styx == nil)
		nomod(Styx->PATH);
	styx->init();

	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil)
		nomod(Styxservers->PATH);
	styxservers->init(styx);

	str = load String String->PATH;
	daytime = load Daytime Daytime->PATH;
	if(str == nil)
		nomod(String->PATH);
	nsc = load NsConstruct NsConstruct->PATH;
	if(nsc == nil)
		nomod(NsConstruct->PATH);
	nsc->init();

	arg := load Arg Arg->PATH;
	if(arg == nil)
		nomod(Arg->PATH);
	arg->init(args);

	mountpt := "/tool";
	bare: list of string;	# -p paths that name no permission

	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'v' =>	verbose = 1;
		'r' =>
			rarg := arg->earg();
			if(rarg != "toplevel" && rarg != "child") {
				sys->fprint(stderr, "tools9p: -r role must be toplevel or child\n");
				raise "fail:usage";
			}
			agentrole = rarg;
		'N' =>	;	# nodevs is a fact of asyncexec, not a declaration
		'm' =>	mountpt = arg->earg();
		'p' =>
			parg := arg->earg();
			explicitperm := "";
			if(len parg > 3 && (parg[len parg - 3:] == ":ro" || parg[len parg - 3:] == ":rw"))
				explicitperm = parg[len parg - 2:];
			(ppath, pperm) := splitpathperm(parg);
			perr := validatepath(ppath);
			if(perr != nil) {
				sys->fprint(stderr, "tools9p: invalid -p path %s: %s\n", ppath, perr);
				raise "fail:usage";
			}
			if(!bindpathallowed(ppath)) {
				sys->fprint(stderr, "tools9p: privileged -p path not grantable: %s\n", ppath);
				raise "fail:usage";
			}
			# Scratch is an implicit per-activity cowfs capability. Feeding it
			# back through generic path staging recursively overlays the mount.
			if(ppath != "/tmp/veltro/scratch") {
				if(explicitperm == "")
					bare = ppath :: bare;
				else if(findboundpath(ppath) == nil)
					boundpaths = ref BoundPath(ppath, pperm) :: boundpaths;
			}
		'a' =>
			aarg := arg->earg();
			(aid, nil) := str->toint(aarg, 10);
			activityid = aid;
		'b' =>
			# Parse comma-separated budget tools
			barg := arg->earg();
			(nil, btoks) := sys->tokenize(barg, ",");
			for(; btoks != nil; btoks = tl btoks)
				budget = hd btoks :: budget;
		* =>	usage();
		}
	args = arg->argv();
	arg = nil;
	mountpt_g = mountpt;
	# read-only, unless another -p of the same path says otherwise
	for(; bare != nil; bare = tl bare)
		if(findboundpath(hd bare) == nil)
			boundpaths = ref BoundPath(hd bare, "ro") :: boundpaths;
	agl = chan[1] of int;
	treel = chan[1] of int;
	if(up == nil) {
		treename = string sys->pctl(0, nil);
		limits = readlimits(LIMITSFILE);
	}
	# Remaining args are tool names to register
	if(args == nil)
		usage();  # Need at least one tool

	if(verbose)
		sys->fprint(stderr, "tools9p[%s]: starting with %d tool args\n", mountpt, len args);

	# Build tool registry from args
	inittools(args);

	if(tools == nil) {
		sys->fprint(stderr, "tools9p: no valid tools specified\n");
		raise "fail:no tools";
	}
	# Shadow dirs left by a previous session (crash or kill) are swept by
	# shadowcleanloop when it starts; the current session's are cleaned
	# per invocation by the same proc.
	cleanupchan = chan[32] of ref Reclaim;
	shadowlock = chan[1] of int;
	calllock = chan[1] of int;
	taskcreatelock = chan[1] of int;
	manifestgate = chan[1] of int;
	evpostc = chan[4] of string;
	answerc = chan[64] of ref Callanswer;
	changedc = chan[1] of string;	# not held if the server has gone
	spawn shadowcleanloop();

	# Write agent name file so the UI can display it.
	# Done before FORKNS so the file is visible from the user's process.
	sys->create("/tmp/veltro", Sys->OREAD, 8r755 | Sys->DMDIR);
	sys->create("/tmp/veltro/.ns", Sys->OREAD, 8r755 | Sys->DMDIR);
	{
		afd := sys->create("/tmp/veltro/.ns/agentname", Sys->OWRITE, 8r644);
		if(afd != nil) {
			sys->fprint(afd, "Veltro");
			afd = nil;
		}
	}

	sys->pctl(Sys->FORKFD, nil);

	user = rf("/dev/user");
	if(user == nil)
		user = "inferno";

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0) {
		sys->fprint(stderr, "tools9p: can't create pipe: %r\n");
		raise "fail:pipe";
	}

	navops := chan of ref Navop;
	spawn navigator(navops);

	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
	fds[0] = nil;

	pidc := chan of int;
	mounted := chan[1] of int;
	spawn serveloop(tchan, srv, pidc, navops, mounted);
	<-pidc;

	# Ensure mount point exists
	ensuredir(mountpt);

	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		sys->fprint(stderr, "tools9p: mount failed: %r\n");
		raise "fail:mount";
	}

	ctlmount := controlmount(mountpt);
	ensuredir(ctlmount);
	if(sys->bind(mountpt, ctlmount, Sys->MREPL) < 0)
		sys->fprint(stderr, "tools9p: control bind %s -> %s failed: %r\n", mountpt, ctlmount);

	# Signal serveloop that mount is complete — safe to FORKNS now
	mounted <-= 1;

	# Emit namespace manifest immediately so the UI shows the agent's
	# namespace before any tool calls. Spawned goroutine does FORKNS +
	# restrictns + emitmanifest — its namespace is discarded after.
	# Each tools9p writes to its own manifest path so activities don't
	# overwrite each other's namespace descriptions.
	spawn emitmanifestnow(manifestpath(mountpt), manifestgate);
}

provisioned(args: list of string, ready: chan of string)
{
	provready = ready;
	init(nil, args);
}

agent(args: list of string, u: ref Sys->FD, t: string, id: int, ready: chan of string)
{
	up = u;
	treename = t;
	myid = id;
	provready = ready;
	init(nil, args);
}

# Look up tool path by name: the table's, or one the name space offers
toolpath(name: string): string
{
	p := tablepath(name);
	if(p == nil)
		(p, nil) = foundtool(str->tolower(name));
	return p;
}

tablepath(name: string): string
{
	lname := str->tolower(name);
	for(i := 0; i < len TOOL_PATHS; i++) {
		(n, p) := TOOL_PATHS[i];
		if(n == lname)
			return p;
	}
	return nil;
}

# Initialize tool registry from argument list
inittools(args: list of string)
{
	tools = nil;
	vers = 0;
	qid := Qtoolbase;

	for(; args != nil; args = tl args) {
		name := str->tolower(hd args);
		path := tablepath(name);
		if(path == nil) {
			why: string;
			(path, why) = foundtool(name);
			if(path == nil) {
				sys->fprint(stderr, "tools9p: unknown tool '%s' (%s), skipping\n", name, why);
				continue;
			}
		}

		# Check for duplicates
		if(findtool(name) != nil)
			continue;

		ti := ref ToolInfo(name, path, nil, qid, nil);
		tools = ti :: tools;
		qid += TOOL_STRIDE;
	}

	nextqid = qid;
	# Reverse to maintain argument order
	rev: list of ref ToolInfo;
	for(t := tools; t != nil; t = tl t)
		rev = hd t :: rev;
	tools = rev;

	# Pre-load all tool modules now, before namespace restriction.
	# Tools like exec need to load sh.dis which won't be visible
	# after restrictns() restricts /dis. Loading eagerly here ensures
	# all tool dependencies are resolved while /dis is unrestricted.
	if(verbose)
		sys->fprint(stderr, "tools9p[%s]: loading %d active tools\n", mountpt_g, len tools);
	for(t = tools; t != nil; t = tl t) {
		ti := hd t;
		err := loadtool(ti);
		if(err != nil)
			sys->fprint(stderr, "tools9p: warning: %s\n", err);
		else if(verbose)
			sys->fprint(stderr, "tools9p[%s]: loaded %s\n", mountpt_g, ti.name);
	}

	# Pre-load ALL remaining known tools into alltools (inactive pool).
	# This must happen before namespace restriction so /dis is accessible.
	# Later ctl-add can activate these without needing to load new modules.
	alltools = nil;
	nall := 0;
	for(i := 0; i < len TOOL_PATHS; i++) {
		(pnm, ppath) := TOOL_PATHS[i];
		if(findtool(pnm) != nil)  # already in active set
			continue;
		ati := ref ToolInfo(pnm, ppath, nil, 0, nil);
		if((lerr := loadtool(ati)) != nil)
			sys->fprint(stderr, "tools9p[%s]: pre-load %s failed: %s\n",
				mountpt_g, pnm, lerr);
		alltools = ati :: alltools;
		nall++;
	}
	# and those the name space offers
	for(fl := foundtools(); fl != nil; fl = tl fl) {
		fnm := hd fl;
		if(findtool(fnm) != nil)
			continue;
		(fpath, why) := foundtool(fnm);
		if(fpath == nil) {
			if(why != "withheld")
				sys->fprint(stderr, "tools9p[%s]: %s.dis not offered: %s\n", mountpt_g, fnm, why);
			continue;
		}
		ati := ref ToolInfo(fnm, fpath, nil, 0, nil);
		if((lerr := loadtool(ati)) != nil) {
			sys->fprint(stderr, "tools9p[%s]: pre-load %s failed: %s\n", mountpt_g, fnm, lerr);
			continue;
		}
		alltools = ati :: alltools;
		nall++;
	}
	if(verbose)
		sys->fprint(stderr, "tools9p[%s]: pre-loaded %d inactive tools\n", mountpt_g, nall);
}

# Find tool by name
findtool(name: string): ref ToolInfo
{
	lname := str->tolower(name);
	for(t := tools; t != nil; t = tl t) {
		ti := hd t;
		if(ti.name == lname)
			return ti;
	}
	return nil;
}

# Find tool by qid (aligns to stride base for subfile qids)
findtoolbyqid(qid: int): ref ToolInfo
{
	if(qid < Qtoolbase)
		return nil;
	base := Qtoolbase + ((qid - Qtoolbase) / TOOL_STRIDE) * TOOL_STRIDE;
	for(t := tools; t != nil; t = tl t) {
		ti := hd t;
		if(ti.qid == base)
			return ti;
	}
	return nil;
}

# Find tool in inactive pool (alltools)
findalltool(name: string): ref ToolInfo
{
	lname := str->tolower(name);
	for(t := alltools; t != nil; t = tl t) {
		ti := hd t;
		if(ti.name == lname)
			return ti;
	}
	return nil;
}

# A tool is delegatable to a child if it is loaded anywhere — the active
# set (`tools`, what this agent exposes directly) OR the pre-loaded
# inactive pool (`alltools`). The parent need NOT have the tool active to
# delegate it: the meta-agent's own toolset is intentionally restricted,
# but it holds a broader delegation budget (-b) of tools it may hand to
# task agents, which each get their own tools9p with the tool activated.
# Checking only the active set (the old `findtool` test) wrongly denied
# every budget-only tool (write, edit, exec, websearch, ...), so the meta
# could never delegate the very tools it is meant to delegate.
toolavailable(name: string): int
{
	return findtool(name) != nil || findalltool(name) != nil;
}

# The tool that "add <name>" makes active, or why there is none; ctladd
# moves it from alltools to the active set.
addable(name: string): (ref ToolInfo, string)
{
	lname := str->tolower(name);
	if((active := findtool(lname)) != nil)
		return (active, nil);  # already active
	ti := findalltool(lname);
	if(ti == nil && tablepath(lname) == nil) {
		# bound into the name space since this server started
		(fpath, why) := foundtool(lname);
		if(fpath == nil)
			return (nil, "unknown tool: " + name + " (" + why + ")");
		ti = ref ToolInfo(lname, fpath, nil, 0, nil);
		if((lerr := loadtool(ti)) != nil)
			return (nil, lerr);
		alltools = ti :: alltools;
	}
	if(ti == nil)
		return (nil, "unknown tool: " + name);
	if(ti.mod == nil)
		return (nil, "tool module not loaded: " + name);
	return (ti, nil);
}

ctladd(ti: ref ToolInfo)
{
	if(findtool(ti.name) != nil)
		return;
	# A block of qids no tool has had.  The next above the highest in
	# use was the block of the tool last removed: a fid opened on that
	# tool's ctl before it went was then a fid on this one, and a write
	# to it called a tool its holder was never given.
	ti.qid = nextqid;
	nextqid += TOOL_STRIDE;
	# Remove from alltools
	newlist: list of ref ToolInfo;
	for(at := alltools; at != nil; at = tl at)
		if((hd at).name != ti.name)
			newlist = hd at :: newlist;
	alltools = newlist;
	tools = ti :: tools;
	vers++;
}

# Move a tool from the active set back to alltools (deactivate)
ctlremove(name: string)
{
	lname := str->tolower(name);
	newlist: list of ref ToolInfo;
	for(t := tools; t != nil; t = tl t) {
		ti := hd t;
		if(ti.name == lname) {
			ti.qid = 0;
			ti.result = nil;
			alltools = ti :: alltools;
		} else
			newlist = hd t :: newlist;
	}
	tools = newlist;
	vers++;
}

# Load tool module if not already loaded
# Note: tool exec is now async (spawned), but in practice each tool is
# only invoked by one agent at a time, so no lock is needed.
loadtool(ti: ref ToolInfo): string
{
	if(ti.mod != nil)
		return nil;

	# What its calls read beyond the agent's grants, checked before
	# anything of it runs.
	(grants, gerr) := manifestpaths(ti.name);
	if(gerr != nil)
		return sys->sprint("cannot load tool %s: %s", ti.name, gerr);

	ti.mod = load Tool ti.path;
	if(ti.mod == nil)
		return sys->sprint("cannot load tool %s: %r", ti.name);
	if(grants != nil)
		manifestgrants = (ti.name, grants) :: manifestgrants;

	# Initialize the tool module
	err := ti.mod->init();
	if(err != nil)
		return sys->sprint("cannot init tool %s: %s", ti.name, err);

	return nil;
}

# A manifest's paths= are each a path a call of the tool reads: valid,
# and grantable as a path is to the agent, but for the model service,
# which a tool that says it sends_llm may open a session on (as spawn and
# limbo do).  One that is not makes the tool unloadable: a tool that would
# run without what it was reviewed as reading is not offered.
manifestpaths(name: string): (list of string, string)
{
	(err, auths, paths) := nsc->toolmanifest(name);
	if(err != nil)
		return (nil, nil);	# the table's tools are not all required to have one
	ok: list of string;
	for(; paths != nil; paths = tl paths) {
		p := hd paths;
		if((perr := validatepath(p)) != nil)
			return (nil, sys->sprint("manifest path %s: %s", p, perr));
		if(asciilower(p) == "/mnt/llm") {
			if(!strlist_contains(auths, "sends_llm"))
				return (nil, "manifest grants /mnt/llm without sends_llm");
		} else if(!bindpathallowed(p))
			return (nil, sys->sprint("manifest path %s is not grantable", p));
		ok = p :: ok;
	}
	return (ok, nil);
}

strlist_contains(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

isdigit(c: int): int
{
	return c >= '0' && c <= '9';
}

parseactivityid(s: string): (int, string)
{
	if(s == nil || len s == 0)
		return (-1, "missing activity id");
	for(i := 0; i < len s; i++)
		if(!isdigit(s[i]))
			return (-1, "activity id must be decimal digits");
	(id, nil) := str->toint(s, 10);
	if(id < 0)
		return (-1, "invalid activity id");
	return (id, nil);
}

validtooltoken(name: string): int
{
	if(name == nil || len name == 0)
		return 0;
	for(i := 0; i < len name; i++) {
		c := name[i];
		if((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.')
			continue;
		return 0;
	}
	return 1;
}

# Generate the effective path capability list. Scratch is constructed by
# nsconstruct for every activity and is never an ordinary caller grant.
genpathlist(): string
{
	result := "/tmp/veltro/scratch cow";
	for(p := boundpaths; p != nil; p = tl p) {
		bp := hd p;
		if(bp.path != "/tmp/veltro/scratch")
			result += "\n" + bp.path + " " + effectiveperm(bp.path, bp.perm);
	}
	return result;
}

# What a grant's permission is in the name space, which is what this
# list is read for.  A file tree is lent to be read when its grant says
# ro.  A service under /mnt is not: its files are the service's own
# protocol (a request is a write), which its server answers, and a
# grant shown ro there could be written.  It is shown as it is.
effectiveperm(path, perm: string): string
{
	# The message service and the wallet are the exceptions: the name
	# space narrows each itself, to what an agent may read and the
	# proposals it may make, whatever the grant's word.
	if(path == "/mnt/msg" || path == "/mnt/wallet")
		return perm;
	if(len path > 5 && path[0:5] == "/mnt/")
		return "rw";
	return perm;
}

# Find a BoundPath by path string, or nil if not found.
findboundpath(path: string): ref BoundPath
{
	for(bp := boundpaths; bp != nil; bp = tl bp)
		if((hd bp).path == path)
			return hd bp;
	return nil;
}

# Split "path [perm]" into (path, perm). Default perm is "rw".
splitpathperm(s: string): (string, string)
{
	if(len s > 3 && s[len s - 3] == ':' && (s[len s - 2:] == "ro" || s[len s - 2:] == "rw"))
		return (s[0:len s - 3], s[len s - 2:]);

	# Find last space — everything after it is perm if it's "ro" or "rw"
	for(i := len s - 1; i > 0; i--) {
		if(s[i] == ' ') {
			tail := s[i+1:];
			if(tail == "ro" || tail == "rw")
				return (s[0:i], tail);
			break;
		}
	}
	return (s, "rw");
}

# Paths every agent's namespace has, read-only (nsconstruct's infra list).
baselinepath(p: string): int
{
	base := array[] of {"/lib/veltro", "/lib/certs", "/dis/veltro",
		"/dev/time", "/dev/cons", "/dev/null"};
	for(i := 0; i < len base; i++)
		if(pathwithin(base[i], p))
			return 1;
	return 0;
}

childbudget(): list of string
{
	ok: list of string;
	for(bl := budget; bl != nil; bl = tl bl)
		if(toolavailable(hd bl))
			ok = hd bl :: ok;
	return ok;
}

childpathallowed(path: string): int
{
	check := asciilower(path);
	# Trusted control endpoints are never delegatable through child task
	# provisioning. A broad parent grant such as /mnt/msg or /mnt/wallet may be
	# intentionally attenuated by nsconstruct; it must not become lexical
	# authority to mint hidden controller files in a child namespace.
	if(privilegedcontrolpath(check))
		return 0;
	if(directmailsendpath(check))
		return 0;
	if(ambientauthoritypath(check))
		return 0;

	# Bare /mnt/msg is deliberately attenuated by nsconstruct to the read-only
	# status surface. It must not act as a lexical parent capability for hidden
	# proposal/control endpoints when an agent provisions a child task.
	if(path == "/mnt/msg/draft" || path == "/mnt/msg/flag") {
		for(bp0 := boundpaths; bp0 != nil; bp0 = tl bp0)
			if((hd bp0).path == path)
				return 1;
		return 0;
	}
	for(bp := boundpaths; bp != nil; bp = tl bp)
		if(grantcovers((hd bp).path, path))
			return 1;
	return 0;
}

bindpathallowed(path: string): int
{
	check := asciilower(path);
	if(privilegedcontrolpath(check))
		return 0;
	if(directmailsendpath(check))
		return 0;
	if(ambientauthoritypath(check))
		return 0;
	return 1;
}

directmailsendpath(path: string): int
{
	if(path == "/mnt/mail")
		return 1;
	if(prefix(path, "/mnt/mail/")) {
		if(pathhascomponent(path, "compose") || pathhascomponent(path, "draft-reply"))
			return 1;
		if(mailaccountancestor(path))
			return 1;
	}
	return 0;
}

privilegedcontrolpath(path: string): int
{
	return nsc->privilegedcontrolpath(path, nil);
}

grantcovers(grant, path: string): int
{
	if(!pathwithin(grant, path))
		return 0;
	if(grant != path && nsc->policyroot(grant))
		return 0;
	# A lexical ancestor is not authority to invent a child the parent cannot
	# currently name. This also preserves attenuation for non-policy roots.
	(ok, nil) := sys->stat(path);
	return ok >= 0;
}

# Mount the running browser's session at /mnt/charon in this forked namespace.
mountcharon()
{
	fd := sys->open("#scharon/fs", Sys->ORDWR);
	if(fd == nil)
		return;
	if(sys->mount(fd, nil, "/mnt/charon", Sys->MREPL, nil) < 0)
		sys->fprint(stderr, "tools9p: mount charon: %r\n");
}

# Mount a server posted in #s (post9p(2)) for this invocation: the
# editor's, shell's, man's, fractals' and gpsfs's, for their tools.  None posted, no mount: the tool says
# it is not running.
mountposted(posted, mnt: string)
{
	ensuredir(mnt);
	fd := sys->open(posted, Sys->ORDWR);
	if(fd == nil) {
		# nothing posted: the srv directory, empty, over the mount
		# point, so the tool sees no files there (not whatever an
		# earlier run left in the host's directory) and says so
		(dir, nil) := str->splitstrr(posted, "/");
		if(dir != nil)
			sys->bind(dir[0:len dir - 1], mnt, Sys->MREPL);
		return;
	}
	if(sys->mount(fd, nil, mnt, Sys->MREPL, nil) < 0)
		sys->fprint(stderr, "tools9p: mount %s: %r\n", posted);
}
pathperm(path: string): string
{
	if(path == "/tmp/veltro/scratch")
		return "cow";
	# The narrowest grant controls. Otherwise a broad rw grant can override a
	# more specific ro grant solely because of command-line/list ordering.
	best := "";
	perm := "ro";
	for(bp := boundpaths; bp != nil; bp = tl bp) {
		b := hd bp;
		if(pathwithin(b.path, path) &&
		   (len b.path > len best || (len b.path == len best && b.perm == "ro"))) {
			best = b.path;
			perm = b.perm;
		}
	}
	return perm;
}

genwritepaths(bound: list of ref BoundPath): list of string
{
	paths: list of string;
	for(bp := bound; bp != nil; bp = tl bp)
		if((hd bp).perm == "rw")
			paths = (hd bp).path :: paths;
	return paths;
}

execpaths(): list of string
{
	# Raw shell execution can write through the filesystem directly, bypassing
	# write/edit's /tool/paths checks. So it is shown only what something
	# other than those checks guards: rw grants, which restrictns stages
	# through cowfs via genwritepaths(); files granted to be read, which it
	# lends by an export that refuses every write (lentgrant); and the
	# commands granted by name, /dis being lent the same way.  Not a service
	# granted to be read (/mnt/x): it is given with its control files, and
	# only read's and write's checks keep an agent to reading it.
	paths: list of string;
	for(bp := boundpaths; bp != nil; bp = tl bp)
		if((hd bp).perm == "rw" || iscommand((hd bp).path) || nsc->lentgrant((hd bp).path))
			paths = (hd bp).path :: paths;
	return paths;
}

# A command granted by name: /dis/<name>.dis.  Not one in a directory of
# /dis, for which the whole directory would be shown.
iscommand(path: string): int
{
	n := len path;
	if(n <= len "/dis/.dis" || path[0:5] != "/dis/" || path[n-4:] != ".dis")
		return 0;
	for(i := 5; i < n; i++)
		if(path[i] == '/')
			return 0;
	return 1;
}

execwritepaths(): list of string
{
	# Exec always sees baseline read-only config/tool trees that nsconstruct
	# keeps for normal tool operation. Raw shell code can still open those
	# files for write if the backing filesystem permits it, so stage them
	# through cowfs as well as explicit rw grants.
	paths := genwritepaths(boundpaths);
	paths = addpath(paths, "/lib/veltro");
	paths = addpath(paths, "/lib/certs");
	paths = addpath(paths, "/dis/veltro");
	return paths;
}

# Generate list of delegatable budget tools (newline-separated for /tool/budget)
genbudgetlist(): string
{
	result := "";
	for(b := budget; b != nil; b = tl b) {
		if(result != "")
			result += "\n";
		result += hd b;
	}
	return result;
}

toolsummary(name: string): string
{
	doc := readfile("/lib/veltro/tools/" + name + ".txt");
	for(i := 0; i < len doc; i++)
		if(doc[i] == '\n' || doc[i] == '\r')
			break;
	if(i == 0)
		return name + " - no description available";
	line := doc[0:i];
	if(len line >= 6 && line[0:3] == "== " && line[len line - 3:] == " ==")
		line = line[3:len line - 3];
	if(len line >= len name && str->tolower(line[0:len name]) == name) {
		j := len name;
		for(; j < len line; j++) {
			c := line[j];
			if((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))
				break;
		}
		if(j < len line)
			line = line[j:];
	}
	return name + " - " + line;
}

gengrantablelist(): string
{
	result := "";
	for(b := childbudget(); b != nil; b = tl b) {
		if(result != "")
			result += "\n";
		result += toolsummary(hd b);
	}
	return result;
}

# Generate list of tool names (newline-separated for /tool/tools)
gentoollist(): string
{
	result := "";
	for(t := tools; t != nil; t = tl t) {
		ti := hd t;
		if(result != "")
			result += "\n";
		result += ti.name;
	}
	return result;
}

# Generate registry list (space-separated for /_registry)
genregistrylist(): string
{
	result := "";
	for(t := tools; t != nil; t = tl t) {
		ti := hd t;
		if(result != "")
			result += " ";
		result += ti.name;
	}
	return result;
}

# Get documentation for a tool
# First tries /lib/veltro/tools/<name>.txt, then falls back to module doc()
gettooldoc(name: string): string
{
	ti := findtool(name);
	if(ti == nil)
		return "error: unknown tool: " + name;

	# Try file-based documentation first
	docpath := "/lib/veltro/tools/" + ti.name + ".txt";
	doc := readfile(docpath);
	if(doc != nil && len doc > 0)
		return doc;

	# Fallback to module doc()
	err := loadtool(ti);
	if(err != nil)
		return "error: " + err;

	return ti.mod->doc();
}

# Get OpenAI-format function-schema for a tool.
# Returns the tool's schema() output, or a generic fallback if the tool
# hasn't published one yet. The fallback matches the legacy contract
# (single "args" string parameter) so partially-rolled-out toolsets
# remain valid for an OpenAI tool-call client.
gettoolschema(name: string): string
{
	ti := findtool(name);
	if(ti == nil)
		return "error: unknown tool: " + name;

	err := loadtool(ti);
	if(err != nil)
		return "error: " + err;

	s := ti.mod->schema();
	if(s == "" || s == nil)
		return defaultschema(ti.name);
	return s;
}

# Generic legacy schema: one free-form string argument. Used when a
# tool hasn't been migrated to a per-tool schema yet. Matches the shape
# the agentlib bridge formerly hardcoded for every tool.
defaultschema(name: string): string
{
	return "{\"name\":\"" + name + "\"," +
		"\"description\":\"Run the " + name + " tool with the given arguments\"," +
		"\"parameters\":{\"type\":\"object\"," +
		"\"properties\":{\"args\":{\"type\":\"string\"," +
		"\"description\":\"Tool arguments as a single string\"}}," +
		"\"required\":[\"args\"]}}";
}

# Read entire file contents (for documentation files)
readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;

	content := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[part:], len buf - part);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		content += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	if(content == "")
		return nil;
	return content;
}

# Execute a tool with arguments
exectool(name, args: string): string
{
	ti := findtool(name);
	if(ti == nil)
		return "error: unknown tool: " + name;

	err := loadtool(ti);
	if(err != nil)
		return "error: " + err;

	return ti.mod->exec(args);
}

# Async wrapper: runs tool execution in a spawned thread so the
# serveloop continues processing 9P messages while the tool runs.
# The Styx reply is sent from this thread when execution completes.
# Namespace restriction is applied HERE (not in serveloop) so each
# invocation uses the current boundpaths at call time — essential for
# paths bound via the GUI after the server was already running.
# What the task tool takes for a create: the verb in any case, or left
# out before label=, tools= or brief=.  The lock was keyed on the
# lower-case verb alone, so the other forms ran two creates at once.
istaskcreate(ti: ref ToolInfo, data: string): int
{
	if(ti == nil || ti.name != "task")
		return 0;
	i := 0;
	while(i < len data && (data[i] == ' ' || data[i] == '\t' || data[i] == '\n'))
		i++;
	j := i;
	while(j < len data && data[j] != ' ' && data[j] != '\t' && data[j] != '\n')
		j++;
	word := str->tolower(data[i:j]);
	if(word == "create")
		return 1;
	for(k := 0; k < len word; k++)
		if(word[k] == '=') {
			key := word[0:k];
			return key == "label" || key == "tools" || key == "brief";
		}
	return 0;
}

releasetaskcreate(locked: int)
{
	if(locked) {
		<-taskcreatelock;
		if(verbose) sys->fprint(stderr, "tools9p: task create released transaction lock\n");
	}
}

# A tool worker must not inherit the launcher's environment group.  /env is
# narrowed later by restrictns(), but the private #e device otherwise names
# the inherited group directly.  Preserve only the session pointer that the
# plan and todo tools consume through the canonical /env path.
KEPTENV := array[] of {"VELTRO_SESSION"};

isolateenv(): string
{
	vals := array[len KEPTENV] of string;
	for(i := 0; i < len KEPTENV; i++)
		vals[i] = rfall("/env/" + KEPTENV[i], 16384);
	if(sys->pctl(Sys->NEWENV, nil) < 0)
		return sys->sprint("cannot create private environment: %r");
	for(i = 0; i < len KEPTENV; i++) {
		if(vals[i] == nil)
			continue;
		fd := sys->create("/env/" + KEPTENV[i], Sys->OWRITE, 8r600);
		if(fd == nil)
			return sys->sprint("cannot restore %s in the environment: %r", KEPTENV[i]);
		b := array of byte vals[i];
		if(sys->write(fd, b, len b) != len b)
			return sys->sprint("cannot restore %s in the environment: %r", KEPTENV[i]);
	}
	return nil;
}

# A call's result, kept on the fid that made it (c.data) so concurrent
# callers of one tool each read their own, and on the tool (ti.result)
# for a read from a fid that wrote nothing (echo args >ctl; cat ctl).
setresult(ti: ref ToolInfo, c: ref Fid, r: string)
{
	b := array of byte r;
	ti.result = b;
	if(c != nil)
		c.data = b;
}

# How a tool call answers its caller. A call is made by the Twrite that
# completes its arguments (answered with Rwrite), or, when the arguments
# end exactly on a message boundary, by the read or clunk that follows
# (answered with Rread, or not at all).
Callreply: adt {
	tag:	int;
	count:	int;			# Rwrite count
	rd:	ref Tmsg.Read;		# Rread instead
	none:	int;			# clunk: no reply

	# with calllock held
	pid:	int;			# the proc to stop, once its tool runs
	owngroup:	int;		# it leads a group (a spawn call: its subagents' are below)
	off:	int;			# its caller gave it up
};

# The serve loop sends a call's answer, and only while the call is still
# waited for.  A caller killed in its call flushes it: the flush is
# answered at once and the mount then gives the tag to another request,
# which took the old call's answer when it came (a write "done" before
# its tool had run).  Sent from the call's own proc, nothing knew.
answer(cr: ref Callreply, r: ref Rmsg)
{
	if(cr.none || !serving)
		return;
	answerc <-= ref Callanswer(cr, r);
}

replyerr(cr: ref Callreply, e: string)
{
	answer(cr, ref Rmsg.Error(cr.tag, e));
}

replydone(cr: ref Callreply, ti: ref ToolInfo, c: ref Fid)
{
	if(cr.none)
		return;
	if(cr.rd == nil) {
		answer(cr, ref Rmsg.Write(cr.tag, cr.count));
		return;
	}
	r := ti.result;
	if(c != nil && c.data != nil)
		r = c.data;
	answer(cr, styxservers->readbytes(cr.rd, r));
}

# The calls whose answers are awaited (serve loop only).  A call is known
# by itself and not by its tag: the mount gives a flushed call's tag to
# its next request at once, and an answer queued before the flush, or that
# of a call flushed before it could be stopped, was the new one's (a write
# "done", of another's length, before its tool had run).
inflight: list of ref Callreply;
calllock: chan of int;

# The tool of this call is about to run in pid: 0 if the call was given up
# while its name space was made, and is not to run.
notecall(cr: ref Callreply, pid, owngroup: int): int
{
	calllock <-= 1;
	go := !cr.off;
	if(go) {
		cr.pid = pid;
		cr.owngroup = owngroup;
	}
	<-calllock;
	return go;
}

# It has run: there is no more of it to stop.
ranout(cr: ref Callreply)
{
	calllock <-= 1;
	cr.pid = 0;
	<-calllock;
}

# The caller of the call with this tag gave it up (veltrosrv's cancel
# kills the proc waiting on its write): it is ended, or never begun.  A
# cancelled spawn ran its subagents to the end, minutes after the user had
# stopped the turn.
flushcall(tag: int)
{
	for(l := inflight; l != nil; l = tl l) {
		cr := hd l;
		if(cr.tag != tag)
			continue;
		callend(cr);
		calllock <-= 1;
		cr.off = 1;
		pid := cr.pid;
		cr.pid = 0;
		<-calllock;
		if(pid > 0)
			spawn stopcall(pid, cr.owngroup);
		return;
	}
}

# End a call whose answer is no longer wanted, and reclaim its shadows
# (its own proc would have, at its end).
stopcall(pid, owngroup: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil) {
		if(owngroup)
			sys->fprint(fd, "killtree");
		else
			sys->fprint(fd, "kill");
	}
	fd = nil;
	cleanupchan <-= ref Reclaim(pid, 0, nil);
}

callstart(tag, count: int, rd: ref Tmsg.Read): ref Callreply
{
	cr := ref Callreply(tag, count, rd, 0, 0, 0, 0);
	inflight = cr :: inflight;
	return cr;
}

# Take a call off the list: 1 if it was there.
callend(cr: ref Callreply): int
{
	found := 0;
	nl: list of ref Callreply;
	for(l := inflight; l != nil; l = tl l)
		if(hd l == cr)
			found = 1;
		else
			nl = hd l :: nl;
	inflight = nl;
	return found;
}

# A tool's arguments can be longer than one message: the mnt device
# splits a write into Twrites of at most iounit bytes. A fragment that
# fills the iounit may have more after it, so it is kept on its fid and
# acknowledged; the call runs once, on the whole, at the first shorter
# fragment (INFR-521). Arguments that end exactly on a boundary run at
# the fid's next read, or at its clunk.
MAXARGS: con 1024*1024;
pendingargs: list of (int, array of byte);

takeargs(fid: int): array of byte
{
	b: array of byte;
	rest: list of (int, array of byte);
	for(l := pendingargs; l != nil; l = tl l) {
		(f, a) := hd l;
		if(f == fid)
			b = a;
		else
			rest = (f, a) :: rest;
	}
	pendingargs = rest;
	return b;
}

keepargs(fid: int, b: array of byte)
{
	pendingargs = (fid, b) :: pendingargs;
}

catargs(a, b: array of byte): array of byte
{
	if(a == nil)
		return b;
	n := array[len a + len b] of byte;
	n[0:] = a;
	n[len a:] = b;
	return n;
}

# The arguments as the tool takes them: one trailing newline dropped.
argstring(b: array of byte): string
{
	data := string b;
	if(len data > 0 && data[len data - 1] == '\n')
		data = data[0:len data - 1];
	return data;
}

# The call's proc holds nothing of the server's connection (its answer
# goes by answerc): a call that outlives the server, as a spawn call
# with a scheduled subagent does, would otherwise keep the server's end
# of the mount open, and what was mounted on it would wait for ever
# where it should be told the server has gone.
asyncexec(cr: ref Callreply, ti: ref ToolInfo, c: ref Fid, session: int, data: string)
{
	# The trusted startup manifest needs a restricted namespace in which .ns
	# remains writable. Finish that one-time probe before model-facing workers
	# use restricttoolns(), which hides .ns before sealing /tmp.
	<-manifestgate;
	manifestgate <-= 1;
	# Keep batched creates single-file before either invocation forks its
	# namespace. This covers the whole allocation/provision transaction and
	# leaves status/list/result calls independently responsive.
	locked := istaskcreate(ti, data);
	if(locked) {
		if(verbose) sys->fprint(stderr, "tools9p: task create waiting for transaction lock\n");
		taskcreatelock <-= 1;
		if(verbose) sys->fprint(stderr, "tools9p: task create acquired transaction lock\n");
	}
	# A call's descriptors are its own.  Every call shared the serve
	# loop's table, so a descriptor one call had open was another's by
	# number: a command exec started kept whatever was in slot 0 at that
	# moment (another call's open file or directory, a mount's pipe), and
	# a tool that redirects its output did it to every call's.  The call
	# keeps the console and nothing else, with /dev/null as its input.
	if(sys->pctl(Sys->NEWFD, 1 :: 2 :: stderr.fd :: nil) < 0) {
		setresult(ti, c, "error: cannot isolate descriptors");
		replyerr(cr, "cannot isolate tool descriptors");
		releasetaskcreate(locked);
		return;
	}
	null := sys->open("/dev/null", Sys->OREAD);
	if(null == nil || (null.fd != 0 && sys->dup(null.fd, 0) < 0)) {
		setresult(ti, c, "error: cannot isolate descriptors");
		replyerr(cr, "cannot isolate tool descriptors");
		releasetaskcreate(locked);
		return;
	}
	mypid := sys->pctl(Sys->FORKNS, nil);
	if(mypid < 0) {
		setresult(ti, c, "error: cannot fork namespace");
		replyerr(cr, "cannot fork namespace");
		releasetaskcreate(locked);
		return;
	}
	enverr := isolateenv();
	if(enverr != nil) {
		setresult(ti, c, "error: " + enverr);
		replyerr(cr, "cannot isolate tool environment");
		cleanupchan <-= ref Reclaim(mypid, 0, nil);
		releasetaskcreate(locked);
		return;
	}
	# The browser posts its session in #scharon (charonfs(2)); only this
	# trusted wrapper can attach it, and only for the charon tool, so the
	# mount has to happen here, before NODEVS shuts device attachment off.
	if(ti.name == "charon")
		mountcharon();
	case ti.name {
	"agent" =>
		mountchildren(session);
	"editor" or "shell" or "man" or "fractal" =>
		mountposted("#s" + ti.name + "/fs", "/mnt/" + ti.name);
	"gps" =>
		# gpsfs mounted where tools9p was started, or posted
		if(sys->stat("/mnt/gps/position").t0 < 0)
			mountposted("#sgps/fs", "/mnt/gps");
	}
	# Exec opens only its own wait descriptor inside the trusted wrapper, then
	# applies NODEVS before parsing or running model-supplied shell text.
	if(ti.name != "exec" && sys->pctl(Sys->NODEVS, nil) < 0) {
		setresult(ti, c, "error: cannot disable device attachment");
		replyerr(cr, "cannot disable device attachment");
		cleanupchan <-= ref Reclaim(mypid, 0, nil);
		releasetaskcreate(locked);
		return;
	}
	# Bind our mount point over /tool BEFORE namespace restriction.
	# /tool.N is still visible in the inherited namespace at this point.
	# restrictdir("/", safe) preserves "tool" and captures the current
	# binding — so /tool (now pointing to /tool.N) survives restriction.
	# If this bind were AFTER restriction, /tool.N would already be hidden
	# (not in the safe list) and the bind would fail silently, leaving
	# /tool pointing to the parent instance (wrong activity ID).
	if(mountpt_g != "/tool" && sys->bind(mountpt_g, "/tool", Sys->MREPL) < 0) {
		setresult(ti, c, "error: cannot bind activity tool service");
		replyerr(cr, "cannot bind activity tool service");
		cleanupchan <-= ref Reclaim(mypid, 0, nil);
		releasetaskcreate(locked);
		return;
	}
	# A call made through a session's view (.s/N) is that session's: its
	# /tool is the view, whose store is the session's, and from which no
	# other session's is named (.s is not there).
	if(session != 0 &&
	   sys->bind(sys->sprint("%s/.s/%d", mountpt_g, session-1), "/tool", Sys->MREPL) < 0) {
		setresult(ti, c, "error: cannot bind the session's tool view");
		replyerr(cr, "cannot bind the session's tool view");
		cleanupchan <-= ref Reclaim(mypid, 0, nil);
		releasetaskcreate(locked);
		return;
	}
	# Every call is restricted.  A task create was not: it ran with the
	# server's own name space (the host's root, every device's files, the
	# control tree) on arguments the model wrote, and nothing it does
	# needs that: the UI's ctl, the provision file and the task files are
	# the task tool's grants.
	nserr := applynsrestriction(ti.name);
	if(nserr != nil) {
		setresult(ti, c, "error: namespace restriction failed: " + nserr);
		replyerr(cr, "namespace restriction failed");
		cleanupchan <-= ref Reclaim(mypid, 0, nil);
		releasetaskcreate(locked);
		return;
	}
	# A spawn call is the parent of the subagents it starts: they, and
	# all they start, are in process groups below this one, made here
	# once the call's own servers (its scratch and overlays, which must
	# outlive them) have been started in the server's.
	linger := ti.name == "spawn";
	if(linger && sys->pctl(Sys->NEWPGRP, nil) < 0) {
		setresult(ti, c, "error: cannot create process group");
		replyerr(cr, "cannot create process group");
		cleanupchan <-= ref Reclaim(mypid, 0, nil);
		releasetaskcreate(locked);
		return;
	}
	# (a task create, which holds taskcreatelock, is not stopped once
	# begun: killed, it would hold it for good)
	npid := mypid;
	if(locked)
		npid = 0;
	if(!notecall(cr, npid, linger)) {
		cleanupchan <-= ref Reclaim(mypid, 0, nil);
		releasetaskcreate(locked);
		return;
	}
	result := exectool(ti.name, data);
	ranout(cr);
	# Assign result before replying so it is visible for subsequent reads.
	setresult(ti, c, result);
	replydone(cr, ti, c);
	releasetaskcreate(locked);
	# Hand this invocation's shadow dirs to the cleanup goroutine.
	#
	# This send used to be non-blocking, dropping the pid whenever the
	# 32-slot buffer was full — i.e. exactly under the concurrent tool
	# load that creates shadows fastest.  A dropped pid is a permanent
	# leak: nothing else knows those directories exist, and the startup
	# sweep only runs on the next process.  The client has already been
	# replied to above, so blocking here delays only this proc's exit.
	#
	# A spawn call's are kept while anything of the call is left: a
	# subagent it scheduled runs in a name space built on them, and with
	# them gone had no file it could name.  The cleanup proc watches the
	# call's group and reclaims when its last process has gone.
	if(linger) {
		ack := chan of int;
		cleanupchan <-= ref Reclaim(mypid, 1, ack);
		<-ack;
	} else
		cleanupchan <-= ref Reclaim(mypid, 0, nil);
}

rf(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[Sys->NAMEMAX] of byte;
	n := sys->read(fd, b, len b);
	if(n < 0)
		return nil;
	return string b[0:n];
}

# The whole of a small file (to max bytes), or nil
rfall(f: string, max: int): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[max] of byte;
	n := 0;
	while(n < max && (m := sys->read(fd, b[n:], max - n)) > 0)
		n += m;
	if(n <= 0)
		return nil;
	return string b[0:n];
}

# A subagent's name space is made inside its parent's, so the manifest of its
# restriction is written in a /tmp/.veltro-ns of its own, which is a shadow
# directory here and goes with the call. The audit chain has the manifest's
# hash for good: keep the manifest too, where the others are, or the record
# is of something nobody can read.
#
# The agent may have been able to write there. So a file is taken only if it
# is named as a manifest is, is a file, and is no bigger than one; it never
# replaces one that is here; and a call leaves only so many. What one says
# is believed only as far as its hash is in the chain.
MANIFEST_MAX: con 256*1024;	# bytes
MANIFESTS_MAX: con 256;		# from one shadow directory

keepmanifests(dir: string, left: int): int
{
	for(base := dir :: (dir + "/.veltro-ns") :: nil; base != nil; base = tl base) {
		for(names := dirnames(hd base + "/audit", 0); names != nil && left > 0; names = tl names)
			if(ismanifest(hd names) && keepmanifest(hd base + "/audit/" + hd names, hd names))
				left--;
		for(names = dirnames(hd base + "/shadow", 1); names != nil && left > 0; names = tl names)
			left = keepmanifests(hd base + "/shadow/" + hd names, left);
	}
	return left;
}

# The names in a directory: of its directories, or of its files.
dirnames(path: string, wantdir: int): list of string
{
	names: list of string;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(((d[i].mode & Sys->DMDIR) != 0) == wantdir && d[i].name != "." && d[i].name != "..")
				names = d[i].name :: names;
	}
	return names;
}

# PID.ns or PID.N.ns, as nsconstruct names them.
ismanifest(name: string): int
{
	if(len name < 4 || name[len name - 3:] != ".ns")
		return 0;
	name = name[0:len name - 3];
	dots := 0;
	for(i := 0; i < len name; i++) {
		if(name[i] == '.') {
			if(i == 0 || i == len name - 1 || ++dots > 1)
				return 0;
		} else if(name[i] < '0' || name[i] > '9')
			return 0;
	}
	return 1;
}

# Copy a manifest to AUDIT_DIR. 1 if it was.
keepmanifest(path, name: string): int
{
	kept := AUDIT_DIR + "/" + name;
	if(sys->stat(kept).t0 >= 0)
		return 0;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return 0;
	(ok, d) := sys->fstat(fd);
	if(ok < 0 || (d.mode & Sys->DMDIR) || d.length <= big 0 || d.length > big MANIFEST_MAX)
		return 0;
	buf := array[int d.length] of byte;
	n := sys->readn(fd, buf, len buf);
	if(n != len buf) {
		sys->fprint(stderr, "tools9p: %s: cannot read the manifest: %r\n", path);
		return 0;
	}
	ofd := sys->create(kept, Sys->OWRITE|Sys->OEXCL, 8r600);
	if(ofd == nil || sys->write(ofd, buf, n) != n) {
		sys->fprint(stderr, "tools9p: %s: a subagent's manifest is not kept: %r\n", kept);
		return 0;
	}
	return 1;
}

# Remove a shadow directory and everything beneath it.
#
# From the parent namespace (no FORKNS) a shadow dir's own entries are just
# empty placeholder dirs/files — the bind mounts over them live in child
# goroutine namespaces and are invisible here.  But the tree is not flat.
#
# Shadow dirs nest.  restrictns() restricts /tmp last, so every shadow a
# *child* namespace builds lands inside its parent's shadow:
#   shadow/<a>/.veltro-ns/shadow/<b>/.veltro-ns/shadow/<c>...
# The previous one-level version could not remove those: sys->remove()
# fails on a non-empty directory, so the nested child survived, the
# remove of its parent then failed too, and the whole tree stayed on
# disk for ever.  Both callers (removepidshadows per invocation and
# cleanshadows at startup) funnel through here, so nothing ever reaped
# a nested shadow — they accumulated across sessions without bound.
#
# Collect each directory's entries before deleting any of them: removing
# during the dirread loop shifts the directory offset and silently skips
# siblings.
removeshadowdir(dir: string)
{
	# whole if it can go so: a link on the host does, and not what it leads to
	if(sys->remove(dir) >= 0)
		return;
	entries: list of (string, int);
	fd := sys->open(dir, Sys->OREAD);
	if(fd != nil) {
		for(;;) {
			(n, d) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++)
				entries = (d[i].name, d[i].mode & Sys->DMDIR) :: entries;
		}
		fd = nil;
	}
	for(; entries != nil; entries = tl entries) {
		(name, isdir) := hd entries;
		if(name == "." || name == "..")
			continue;
		child := dir + "/" + name;
		if(isdir)
			removeshadowdir(child);
		else
			sys->remove(child);
	}
	sys->remove(dir);
}

# Remove all shadow dirs created by a specific PID.
# Those its restriction recorded, by name (see callshadows).
removepidshadows(pid: int)
{
	for(names := takeshadows(pid); names != nil; names = tl names) {
		keepmanifests(hd names, MANIFESTS_MAX);
		removeshadowdir(hd names);
	}
}

# Remove the shadow dirs left by processes that are gone — used at startup to
# clear a previous session's dirs.  A live process's are left alone: an agent
# (veltrosrv) holds its restricted namespace for its whole life, bound through
# its shadows, and removing them under it makes every walk through them fail
# ("tool not found").  Every child task starts a tools9p of its own, so
# sweeping them all took activity 0's tools away at its first delegation.
#
# /prog shows only this emulator's processes, and another one may share
# this /tmp (Lucifer and a standalone Xenith both use ~/.infernode/tmp), so
# a dir whose owner is not here is swept only once it is old: a crashed
# session's leftovers, not a running neighbour's namespace.
SHADOW_STALE: con 2*24*60*60;	# seconds

cleanshadows()
{
	fd := sys->open(SHADOW_BASE, Sys->OREAD);
	if(fd == nil)
		return;
	if(daytime == nil)
		return;
	now := daytime->now();
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			name := dirs[i].name;
			if(name == "." || name == ".." || shadowowneralive(name))
				continue;
			if(now - dirs[i].mtime < SHADOW_STALE)
				continue;
			keepmanifests(SHADOW_BASE + "/" + name, MANIFESTS_MAX);
			removeshadowdir(SHADOW_BASE + "/" + name);
		}
	}
	fd = nil;
}

# Is the process that made shadow dir PID-SEQ-MS still running?
shadowowneralive(name: string): int
{
	(pid, rest) := str->toint(name, 10);
	if(rest == name || rest == "" || rest[0] != '-' || pid <= 0)
		return 0;
	(ok, nil) := sys->stat(sys->sprint("/prog/%d", pid));
	return ok >= 0;
}

# Goroutine: drains cleanupchan and removes shadow dirs for each completed
# asyncexec invocation.  Runs in the unrestricted parent namespace so it can
# reach SHADOW_BASE regardless of what child goroutines have restricted.
shadowcleanloop()
{
	# The sweep of an earlier session's leftovers, here and not before
	# the server is mounted: it looks at every directory left, and with
	# thousands of them (a test suite's, say) the server was seconds
	# late, and whoever started it and then used it found no /tool.
	cleanshadows();
	for(;;) {
		r := <-cleanupchan;
		if(r == nil)
			break;
		# A fork that failed gave no pid: nothing was made to remove.
		# (It was sent as it came, -1, which ended this loop: no
		# shadow was reclaimed again.)
		if(r.pid <= 0)
			continue;
		if(r.linger)
			spawn reclaimwhengone(r);
		else
			removepidshadows(r.pid);
	}
}

# Reclaim a call's shadows once its process group has no process left
# (prog(3)'s grpwait).  The call waits for ack: the file must be open
# before the group's leader has gone.
reclaimwhengone(r: ref Reclaim)
{
	fd := sys->open(sys->sprint("/prog/%d/grpwait", r.pid), Sys->OREAD);
	r.ack <-= 1;
	if(fd != nil) {
		buf := array[64] of byte;
		sys->read(fd, buf, len buf);
	}
	removepidshadows(r.pid);
}

# Ensure a directory exists
ensuredir(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil)
		return;

	# Try to create parent first
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			ensuredir(path[0:i]);
			break;
		}
	}

	# Create this directory
	fd = sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
	if(fd == nil)
		sys->fprint(stderr, "tools9p: cannot create directory %s: %r\n", path);
}

# Provision a child task: spawn tools9p + lucibridge in the UNRESTRICTED
# parent namespace.  Called from serveloop via "provision" ctl command.
# args format: "<id> [tools=<csv>] [paths=<csv>]"
ShCommand: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

# Validate a provision request and build the child tools9p argument list.
# Runs INLINE on the serveloop (INFR-405) so a rejected request fails the
# ctl write itself: the caller learns provisioning was refused instead of
# being told an activity was created and silently getting a default grant.
# Every check aborts. A denied tool or path is a refused delegation, never a
# quietly narrowed one — partial provisioning is how a child ends up with the
# broad default authority the request never asked for.
provisionparse(args: string): (int, string, list of string, string)
{
	# Parse id and optional key=value attrs
	(nil, toks) := sys->tokenize(args, " ");
	if(toks == nil)
		return (-1, nil, nil, "no activity id");
	idstr := hd toks;
	toks = tl toks;
	(id, iderr) := parseactivityid(idstr);
	if(iderr != nil)
		return (-1, nil, nil, sys->sprint("invalid id %s: %s", idstr, iderr));

	(toollist, pathcaps, derr) := delegation(toks);
	if(derr != nil)
		return (id, nil, nil, derr);
	return (id, "/tool." + string id, childargs("/tool." + string id, id, toollist, pathcaps), nil);
}

# What a request to delegate (tools=<csv> paths=<csv>) asks for, if this
# agent may give it: the tools and the path grants, or why not.  Every
# check refuses the whole request (see provisionparse).
delegation(toks: list of string): (list of string, list of ref BoundPath, string)
{
	# Parse optional tools= and paths= attrs
	toolsarg := "";
	pathsarg := "";
	seentools := 0;
	seenpaths := 0;
	for(; toks != nil; toks = tl toks) {
		tok := hd toks;
		if(len tok > 6 && tok[0:6] == "tools=") {
			if(seentools)
				return (nil, nil, "duplicate tools= attr");
			seentools = 1;
			toolsarg = tok[6:];
		} else if(len tok > 6 && tok[0:6] == "paths=") {
			if(seenpaths)
				return (nil, nil, "duplicate paths= attr");
			seenpaths = 1;
			pathsarg = tok[6:];
		} else {
			return (nil, nil, sys->sprint("unknown attr %s", tok));
		}
	}

	# Build tool list: requested tools must stay within the delegation
	# budget and be loaded (active OR pre-loaded inactive). The budget,
	# not the parent's active set, is the delegation boundary — a child
	# may receive any budget tool even when the parent holds it inactive.
	# Child tasks may narrow, never expand beyond the budget. A tool the
	# budget denies aborts the whole request: dropping it would launch a
	# child whose authority nobody asked for and nobody was told about.
	toollist: list of string;
	if(toolsarg != "") {
		(nil, ttoks) := sys->tokenize(toolsarg, ",");
		for(; ttoks != nil; ttoks = tl ttoks) {
			tname := hd ttoks;
			if(!validtooltoken(tname))
				return (nil, nil, sys->sprint("invalid tool name %s", tname));
			if(!strlist_contains(childbudget(), tname) || !toolavailable(tname))
				return (nil, nil, sys->sprint("denied tool %s (not in delegation budget)", tname));
			toollist = tname :: toollist;
		}
	}

	# Baseline tools are read-only namespace navigation. Persistence, recursive
	# delegation, planning state, and UI effects are explicit capabilities and
	# must never appear merely because the subject is a child agent.
	#
	# An omitted tools= is a request for the baseline, NOT for the whole
	# delegation budget (INFR-405). Defaulting to the budget let a parent
	# holding thirteen read-mostly tools mint a child holding twenty-six,
	# including write, exec, launch and spawn — delegation that amplifies
	# rather than narrows. Authority beyond the baseline must be named.
	basics := "read" :: "list" :: "find" :: "search" :: "grep" :: nil;
	for(bl := basics; bl != nil; bl = tl bl)
		if(findtool(hd bl) != nil && !strlist_contains(toollist, hd bl))
			toollist = hd bl :: toollist;

	pathcaps: list of ref BoundPath;
	if(pathsarg != "") {
		(nil, ptoks0) := sys->tokenize(pathsarg, ",");
		for(; ptoks0 != nil; ptoks0 = tl ptoks0) {
			raw := hd ptoks0;
			if(raw == "")
				return (nil, nil, "empty path in paths=");
			(ppath, pperm) := splitpathperm(raw);
			# Validated before anything is skipped: a name with ".." in it
			# within the scratch prefix was dropped as the scratch, not
			# refused, and the request went through.
			perr := validatepath(ppath);
			if(perr != nil)
				return (nil, nil, sys->sprint("denied invalid path %s: %s", ppath, perr));
			# Every task has its own workspace at /tmp/veltro/scratch
			# already; asking for it is asking for what it has.  Refused,
			# it cost a retry and left a dead activity behind.
			if(pathwithin("/tmp/veltro/scratch", ppath))
				continue;
			# Nor to read what every agent reads already (its baseline:
			# /lib/veltro, /lib/certs, /dis/veltro, the clock and console).
			# Asked for, it was refused as outside this agent's grants.
			# Write access to them is another matter, checked as any grant.
			# (A grant names no permission more often than not, and that
			# reads as rw: only an rw asked for is a request to write.)
			explicitrw := len raw > 3 && (raw[len raw - 3:] == ":rw" || raw[len raw - 3:] == " rw");
			if(!explicitrw && baselinepath(ppath))
				continue;
			if(!childpathallowed(ppath))
				return (nil, nil, sys->sprint("denied path %s (outside this agent's grants)", ppath));
			if(pathperm(ppath) == "ro")
				pperm = "ro";
			pathcaps = ref BoundPath(ppath, pperm) :: pathcaps;
		}
	}

	return (toollist, pathcaps, nil);
}

# The argument list of a child's tools9p, mounted at mpt.
# Its budget is what it was given: a task agent, or one agent made, may give a
# part of it on, if it was given a delegation tool.  (A task had none: it
# was refused "tools=read" for its own agent, holding read.)
childargs(mpt: string, id: int, toollist: list of string, pathcaps: list of ref BoundPath): list of string
{
	# Build tools9p args list (reversed, then flip at end)
	rargs: list of string;
	# Tool names go last — prepend in reverse
	for(tl2 := toollist; tl2 != nil; tl2 = tl tl2)
		rargs = hd tl2 :: rargs;
	# Paths go before tools: explicit paths from task create
	if(pathcaps != nil) {
		for(pl := pathcaps; pl != nil; pl = tl pl) {
			bp := hd pl;
			parg := bp.path + ":" + bp.perm;
			rargs = parg :: rargs;
			rargs = "-p" :: rargs;
		}
	}
	# Do not inherit the parent's path grants wholesale: a child should
	# receive only paths named in the provision request. Tool-required support paths are added by addtoolpaths().
	# Mount point, activity id, verbose, and program name go first
	rargs = mpt :: rargs;
	rargs = "-m" :: rargs;
	rargs = string id :: rargs;
	rargs = "-a" :: rargs;
	# The provisioned tools9p declares role=child at /tool/meta for
	# nsaudit (INFR-18).
	rargs = "child" :: rargs;
	rargs = "-r" :: rargs;
	if(toollist != nil) {
		b := "";
		for(t := toollist; t != nil; t = tl t) {
			if(b != "")
				b += ",";
			b += hd t;
		}
		rargs = "-b" :: b :: rargs;
	}
	if(verbose)
		rargs = "-v" :: rargs;
	rargs = "tools9p" :: rargs;
	return rargs;
}

# An activity being provisioned, or with its agent running, is not
# provisioned again: that emptied its scratch and mounted a second tool
# server over the one its agent was using.
provisionbusy(id: int): string
{
	st := getprovisionstate(id);
	if(st == "starting" || st == "ready")
		return sys->sprint("activity %d is already provisioned", id);
	return nil;
}

setprovisionstate(id: int, state: string)
{
	for(ps := provisionstates; ps != nil; ps = tl ps)
		if((hd ps).id == id) {
			(hd ps).state = state;
			return;
		}
	provisionstates = ref ProvisionState(id, state) :: provisionstates;
}

getprovisionstate(id: int): string
{
	for(ps := provisionstates; ps != nil; ps = tl ps)
		if((hd ps).id == id)
			return (hd ps).state;
	return "";
}

genprovisionstates(): string
{
	out := "";
	for(ps := provisionstates; ps != nil; ps = tl ps)
		out += sys->sprint("%d %s\n", (hd ps).id, (hd ps).state);
	return out;
}

provisionstatus(id: int, status: string)
{
	fd := sys->open(sys->sprint("/mnt/ui/activity/%d/status", id), Sys->OWRITE);
	if(fd == nil)
		return;
	b := array of byte status;
	sys->write(fd, b, len b);
}

# A task's memory, plans and todo list (memory/<id>, plans/a<id>,
# todo/<id>) go when the task
# is made and when it is closed: its number is given to a later task.
removetaskstores(id: int)
{
	removestores(string id);
}

# The stores kept under a store key (/tool/store's): an activity's, or a
# session's of it ("A.N"), which goes when its session closes.
removestores(key: string)
{
	removeshadowdir("/tmp/veltro/memory/" + key);
	removeshadowdir("/tmp/veltro/plans/a" + key);
	removeshadowdir("/tmp/veltro/todo/" + key);
}

provisioncleanup(mpt: string)
{
	sys->unmount(nil, controlmount(mpt));
	sys->unmount(nil, mpt);
}

provisionfail(id: int, mpt, reason: string): string
{
	setprovisionstate(id, "failed: " + reason);
	provisionstatus(id, "failed: " + reason);
	provisioncleanup(mpt);
	return "provision failed: " + reason;
}

runprovisionedagent(lb: ShCommand, id: int, lbargs: list of string)
{
	# The agent runs in a process of its own: it forks its namespace, and
	# the unmount below must happen in this one, where the mount is.
	done := chan of int;
	spawn runlucibridge(lb, id, lbargs, done);
	if(!<-done) {
		# it failed: its status says so, and it may be provisioned again
		setprovisionstate(id, "failed: task agent exited");
		return;
	}
	# The task's agent is done, its activity closed: its tool server goes
	# too, unmounted here, its last reference.
	setprovisionstate(id, "closed");
	provisioncleanup("/tool." + string id);
	removetaskstores(id);
	if(verbose)
		sys->fprint(stderr, "tools9p: activity %d closed\n", id);
}

runlucibridge(lb: ShCommand, id: int, lbargs: list of string, done: chan of int)
{
	{
		lb->init(nil, lbargs);
	} exception e {
	"*" =>
		provisionstatus(id, "failed: task agent exited");
		sys->fprint(stderr, "tools9p: lucibridge activity %d exited: %s\n", id, e);
		done <-= 0;
		return;
	}
	done <-= 1;
}

# Launch the validated child and publish a narrow lifecycle result only after
# the namespace manifest exists. This keeps trusted readiness metadata out of
# the task tool's namespace.
# The write that asked for it is answered here, when the child is ready
# or has failed: the task tool waits on its write, not on the state.
provisionrun(srv: ref Styxserver, tag, n: int, id: int, mpt: string, rargs: list of string)
{
	err := provisionstart(id, mpt, rargs);
	if(err != nil)
		srv.reply(ref Rmsg.Error(tag, err));
	else
		srv.reply(ref Rmsg.Write(tag, n));
}

provisionstart(id: int, mpt: string, rargs: list of string): string
{
	sys->fprint(stderr, "tools9p: provisioning activity %d at %s\n", id, mpt);
	mpath := manifestpath(mpt);
	sys->remove(mpath);
	# A new task starts with an empty workspace.  Activity ids start again
	# at 1 every session and /tmp persists, so task 1 found the files of
	# every earlier session's task 1 there, and reported them as its own.
	removeshadowdir(sys->sprint("/tmp/veltro/scratch/%d", id));
	# And with no memory and no plans: the stores of an earlier task of
	# this number.  Done here, where they can be named: the task tool's
	# own call sees none of the memory and plan directories.
	removetaskstores(id);

	t9p := load Tools9p "/dis/veltro/tools9p.dis";
	if(t9p == nil) {
		sys->fprint(stderr, "tools9p: provision: cannot load tools9p.dis: %r\n");
		return provisionfail(id, mpt, "cannot load tools9p");
	}
	lb := load ShCommand "/dis/lucibridge.dis";
	if(lb == nil) {
		sys->fprint(stderr, "tools9p: provision: cannot load lucibridge.dis: %r\n");
		return provisionfail(id, mpt, "cannot load lucibridge");
	}
	# The child says when its tree is mounted and its name space made;
	# one that fails says why, and one that hangs is given up on.
	ready := chan[1] of string;
	spawn childtools(t9p, rargs, ready);
	tick := chan of int;
	spawn provisiontimer(tick, 30*1000);
	why: string;
	alt {
	why = <-ready =>
		;
	<-tick =>
		why = "child did not finish namespace setup";
	}
	if(why == nil && sys->stat(mpath).t0 < 0)
		why = "child did not finish namespace setup";
	if(why != nil) {
		sys->fprint(stderr, "tools9p: provision: activity %d: %s\n", id, why);
		return provisionfail(id, mpt, why);
	}

	if(getprovisionstate(id) == "cancelled") {
		provisioncleanup(mpt);
		return "provision failed: provisioning cancelled";
	}
	sys->fprint(stderr, "tools9p: provision: %s confined\n", mpt);
	setprovisionstate(id, "ready");
	provisionstatus(id, "ready");
	lbargs := "lucibridge" :: "-a" :: string id :: "-s" :: nil;
	if(verbose)
		lbargs = "lucibridge" :: "-v" :: "-a" :: string id :: "-s" :: nil;
	spawn runprovisionedagent(lb, id, lbargs);
	return nil;
}

provisionbg(id: int, mpt: string, rargs: list of string)
{
	provisionstart(id, mpt, rargs);
}

childtools(t9p: Tools9p, args: list of string, ready: chan of string)
{
	{
		t9p->provisioned(args, ready);
	} exception e {
	"*" =>
		ready <-= "child tool service did not start: " + e;
	}
}

provisiontimer(tick: chan of int, ms: int)
{
	sys->sleep(ms);
	alt {
	tick <-= 1 =>
		;
	* =>
		;
	}
}

# provisiontimer's, but gone at once when not needed: an agent's
# processes are all it leaves.
agenttimer(tick: chan of int, pidc: chan of int, ms: int)
{
	pidc <-= sys->pctl(0, nil);
	provisiontimer(tick, ms);
}

killpid(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

#
# Agents (docs/AGENT-TREE.md).  An agent is a tool service (a tools9p at
# /tool) and a harness (veltrosrv) over it, in a name space of its own,
# made by the agent above it through /tool/agents/new and gone when that
# agent closes it.  Its views are posted for whoever may have them:
# #sagent.<tree>.<id>/fs the client view, what its parent's delegation
# calls get at /tool/agents/<id>; #sagent.<tree>.<id>/ctl the operator
# view.  A process with NODEVS cannot attach either.
#
# What is made is bounded by limits the user sets (limit <name> <n> to
# ctl), read at agents/limits, none of them in this code: agents, the
# most alive in one root's tree; children, the most alive under one
# agent.  A root reads its first values from LIMITSFILE.
#
# The count and the limits are the root's, and reach the rest of the tree
# through files: each agent's tools9p holds a fid of its parent's tree
# file (Qtree, at the root of the control plane and in no call's /tool)
# for its life, its account, and sends what it is asked up it.  An
# account counts the agents alive below its holder, so the root counts
# them all, made here or anywhere else; when its fid goes, closed or
# with its holder's processes killed, what it counted goes with it.
#

LIMITS := array[] of {"agents", "children", "hops"};

# How far each session's turn is from a person's word (veltrosrv's
# nexthop, written to its view's agents/ctl), by the view's key: shown
# in its limits, where the agent tool holds it to the limit "hops".
hops: list of (int, int, string);

sethop(session, n: int, word: string)
{
	rest: list of (int, int, string);
	for(l := hops; l != nil; l = tl l)
		if((hd l).t0 != session)
			rest = hd l :: rest;
	if(word != "")
		rest = (session, n, word) :: rest;
	hops = rest;
}

genhop(session: int): string
{
	for(l := hops; l != nil; l = tl l)
		if((hd l).t0 == session)
			return sys->sprint("hop %d %s\n", (hd l).t1, (hd l).t2);
	return "hop 0\n";
}

knownlimit(name: string): int
{
	for(i := 0; i < len LIMITS; i++)
		if(LIMITS[i] == name)
			return 1;
	return 0;
}

limitnum(s: string): int
{
	if(len s < 1 || len s > 9)
		return -1;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return -1;
	return int s;
}

readlimits(f: string): list of ref Limit
{
	l: list of ref Limit;
	(nil, lines) := sys->tokenize(rfall(f, 8192), "\n");
	for(; lines != nil; lines = tl lines) {
		(n, w) := sys->tokenize(hd lines, " \t");
		if(n == 0 || (hd w)[0] == '#')
			continue;
		v := -1;
		if(n == 2)
			v = limitnum(hd tl w);
		if(v < 0 || !knownlimit(hd w)) {
			sys->fprint(stderr, "tools9p: %s: not a limit: %s\n", f, hd lines);
			continue;
		}
		l = ref Limit(hd w, v) :: l;
	}
	return l;
}

limitval(name: string): int
{
	for(l := limits; l != nil; l = tl l)
		if((hd l).name == name)
			return (hd l).val;
	return -1;
}

# "limit <name> <n>", from ctl: the tree's, so it holds for every agent
# of it from the next one made.
setlimit(args: string): string
{
	(n, w) := sys->tokenize(args, " \t");
	if(n != 2 || !knownlimit(hd w))
		return "usage: limit agents|children|hops <n>";
	v := limitnum(hd tl w);
	if(v < 0)
		return "limit: not a number: " + hd tl w;
	if(up != nil)
		return treereq("limit " + args).t1;
	for(l := limits; l != nil; l = tl l)
		if((hd l).name == hd w)
			break;
	if(l != nil)
		(hd l).val = v;
	else
		limits = ref Limit(hd w, v) :: limits;
	return nil;
}

# A request of the tree, answered by the root: here, or up the chain of
# accounts.  (answer, error).
treereq(req: string): (string, string)
{
	if(up == nil)
		return treeanswer(req);
	b := array of byte req;
	buf := array[1024] of byte;
	treel <-= 1;
	err: string;
	n := 0;
	if(sys->write(up, b, len b) != len b)
		err = sys->sprint("%r");
	else if((n = sys->pread(up, buf, len buf, big 0)) < 0)
		err = sys->sprint("%r");
	<-treel;
	if(err != nil)
		return (nil, err);
	return (string buf[0:n], nil);
}

# The root's answer: reserve <children>, the id of a new agent if the
# limits leave room for one (children is how many its maker has);
# limits; limit.
treeanswer(req: string): (string, string)
{
	(n, w) := sys->tokenize(req, " \t");
	if(n == 0)
		return (nil, "empty request");
	case hd w {
	"reserve" =>
		if(n != 2 || (nc := limitnum(hd tl w)) < 0)
			return (nil, "usage: reserve <children>");
		total := len agents;
		for(l := accounts; l != nil; l = tl l)
			total += (hd l).n;
		ma := limitval("agents");
		mc := limitval("children");
		if(ma < 0 || mc < 0)
			return (nil, "the limits on agents are not set (limit agents|children <n>, to /mnt/toolctl/ctl)");
		if(total >= ma)
			return (nil, sys->sprint("limit reached: %d agents alive in this tree (limit agents %d)", total, ma));
		if(nc >= mc)
			return (nil, sys->sprint("limit reached: %d children of this agent alive (limit children %d)", nc, mc));
		return (string nextid++, nil);
	"limits" =>
		return (genlimits(), nil);
	"limit" =>
		if(n < 2)
			return (nil, "usage: limit agents|children|hops <n>");
		return (nil, setlimit(req[len "limit ":]));
	"release" =>
		return ("", nil);
	}
	return (nil, "unknown request: " + hd w);
}

findaccount(fid: int): ref Account
{
	for(l := accounts; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	return nil;
}

# A write to the tree file, in the serve loop: a request of the account
# the fid is.  An account's reservations and releases are its, and are
# passed up as the holder's own, so each account above counts them too.
treewrite(srv: ref Styxserver, fid: int, req: string): string
{
	if(len req > 6 && req[0:6] == "event ") {
		w := req[6:];
		if(!blockedline(w))
			return "event: not an agent's blocked call: " + w;
		if(up == nil)
			postevent(srv, w);
		else
			spawn treeup(req);
		return nil;
	}
	a := findaccount(fid);
	if(a == nil) {
		a = ref Account(fid, 0, nil);
		accounts = a :: accounts;
	}
	a.ans = nil;
	(n, w) := sys->tokenize(req, " \t");
	if(n == 2 && hd w == "release") {
		k := limitnum(hd tl w);
		if(k < 0 || k > a.n)
			return "release: not that many: " + hd tl w;
		a.n -= k;
		if(up != nil && k > 0)
			treereq(req);
		return nil;
	}
	ans, err: string;
	if(up == nil) {
		# the account's own count is in the total already
		(ans, err) = treeanswer(req);
	} else
		(ans, err) = treereq(req);
	if(err != nil)
		return err;
	if(n > 0 && hd w == "reserve")
		a.n++;
	a.ans = array of byte ans;
	return nil;
}

# A call waiting for approval anywhere in the tree is told to the root,
# whose presenter answers it through the agent's operator view (#s, which
# no agent's name space has): "agent <id> <session> blocked #s<spec>",
# passed up the tree files as "event <that>".  The other events go to the
# agent's parent alone.
blockedline(w: string): int
{
	(n, f) := sys->tokenize(w, " \t\n");
	if(n != 5 || hd f != "agent" || hd tl tl tl f != "blocked")
		return 0;
	id := limitnum(hd tl f);
	sess := limitnum(hd tl tl f);
	return id > 0 && sess >= 0 && hd tl tl tl tl f == "#s" + agentspec(id);
}

# Not in the serve loop: the parent's serve loop may be passing a request
# of its own up, and no tools9p waits on one below it.
treeup(req: string)
{
	(nil, err) := treereq(req);
	if(err != nil)
		sys->fprint(stderr, "tools9p: %s: %s\n", req, err);
}

# The tree file's fid gone: what its account counted goes.
treeclunk(fid: int)
{
	a := findaccount(fid);
	if(a == nil)
		return;
	rest: list of ref Account;
	for(l := accounts; l != nil; l = tl l)
		if(hd l != a)
			rest = hd l :: rest;
	accounts = rest;
	if(up != nil && a.n > 0)
		treereq("release " + string a.n);
}

genlimits(): string
{
	if(up != nil) {
		(ans, err) := treereq("limits");
		if(err != nil)
			return "error " + err + "\n";
		return ans;
	}
	out := "";
	for(i := 0; i < len LIMITS; i++) {
		v := limitval(LIMITS[i]);
		if(v < 0)
			out += LIMITS[i] + " unset\n";
		else
			out += sys->sprint("%s %d\n", LIMITS[i], v);
	}
	return out;
}

# This agent's children, alive.  Read by the navigator too: the list is
# replaced, never changed in place.
#
# Through a session's view (.s/N) they are that session's own, as its
# stores are: another session's agents were listed to it, and it could
# talk to them and close them.  Outside one (0) they are all of them.
mychildren(session: int): list of ref Agent
{
	if(session == 0)
		return agents;
	own: list of ref Agent;
	for(l := agents; l != nil; l = tl l)
		if((hd l).session == session || (hd l).at != nil)
			own = hd l :: own;
	return own;
}

findchild(id, session: int): ref Agent
{
	for(a := mychildren(session); a != nil; a = tl a)
		if((hd a).id == id)
			return hd a;
	return nil;
}

genagents(session: int): string
{
	out := "";
	for(l := mychildren(session); l != nil; l = tl l) {
		a := hd l;
		st := "";
		if(a.at == nil)
			st = keystate(a.id);
		else if(session != 0)
			st = keystate(convkey(a, session));
		else
			for(c := a.convs; c != nil && st == ""; c = tl c)
				st = keystate((hd c).key);
		if(st == "") {
			st = "starting";
			if(a.up)
				st = "ready";
		}
		if(a.at != nil) {
			sess := "-";		# none yet
			if((v := findconv(a, session)) != nil)
				sess = v.sess;
			out += sys->sprint("%d %s %s %s\n", a.id, st, a.at, sess);
		} else
			out += sys->sprint("%d %s #s%s\n", a.id, st, agentspec(a.id));
	}
	return out;
}

keystate(key: int): string
{
	if(intlist_contains(notify, key)) {
		if(intlist_contains(late, key))
			return "late";		# it was in a turn when written to
		return "busy";			# its answer is still to be told of
	}
	if(intlist_contains(answered, key))
		return "answered";		# told of, and not read yet
	return "";
}

findconv(a: ref Agent, session: int): ref Conv
{
	for(l := a.convs; l != nil; l = tl l)
		if((hd l).session == session)
			return hd l;
	return nil;
}

# What stands for an agent in notify, late and answered: its id, or for
# one that was lent this session's conversation with it (0, none).
convkey(a: ref Agent, session: int): int
{
	if(a.at == nil)
		return a.id;
	if((c := findconv(a, session)) != nil)
		return c.key;
	return 0;
}

forget(key: int)
{
	notify = intlist_remove(notify, key);
	answered = intlist_remove(answered, key);
	late = intlist_remove(late, key);
}

agentspec(id: int): string
{
	return sys->sprint("agent.%s.%d", treename, id);
}

# An id for a new child of this agent, if the limits leave room for one.
# In the serve loop.
agentreserve(session: int): (int, string)
{
	(ans, err) := treereq("reserve " + string len agents);
	if(err != nil)
		return (0, err);
	(nil, w) := sys->tokenize(ans, " \t\n");
	id := 0;
	if(w != nil)
		id = limitnum(hd w);
	if(id <= 0)
		return (0, "the tree's answer is no id: " + ans);
	agl <-= 1;
	agents = ref Agent(id, 0, 0, session, chan[1] of int, nil, nil, chan[1] of int) :: agents;
	<-agl;
	return (id, nil);
}

# Take a child out: the pid that ends it and all below it (they are its
# processes), or 0.  What was below it goes from the count with its
# account; the child itself from this agent's.
agentdrop(id: int): int
{
	agl <-= 1;
	pid := 0;
	found := 0;
	rest: list of ref Agent;
	for(a := agents; a != nil; a = tl a)
		if((hd a).id == id) {
			pid = (hd a).pid;
			found = 1;
			for(l := (hd a).convs; l != nil; l = tl l)
				(hd l).end <-= 1;	# (once: it is in no list now)
			(hd a).convs = nil;
		} else
			rest = hd a :: rest;
	agents = rest;
	<-agl;
	if(found && up != nil)
		treereq("release 1");
	return pid;
}

intlist_contains(l: list of int, v: int): int
{
	for(; l != nil; l = tl l)
		if(hd l == v)
			return 1;
	return 0;
}

killtree(pid: int)
{
	if(pid <= 0)
		return;
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killtree");
}

# End an agent that agentdrop has taken out, and all below it, and take
# away what its processes kept on disk.
endagent(id, pid: int)
{
	if(pid <= 0)
		return;
	sys->remove("/tmp/veltro/.ns/manifest." + agentspec(id));
	spawn reapagent(pid, agentshadows(id, pid));
}

# In a proc of its own: a kill returns when the last of the processes has
# gone, a quarter of a second for each agent of the tree, and twenty of
# them closed held every session's requests for five seconds.
reapagent(pid: int, shadows: string)
{
	killtree(pid);
	removeshadowdir(shadows);
}

# The directory an agent's name space has at SHADOW_BASE, so that what
# its processes and its agents' make there is under one name, to be
# removed when the agent is closed.  Its processes are killed, and none
# is left to say what it had made: each agent made and closed left some
# seventy directories.  The name begins with the pid, as a shadow's
# does, so what a killed server leaves is swept with them (cleanshadows).
agentshadows(id, pid: int): string
{
	return sys->sprint("%s/%d-agent-%d", SHADOW_BASE, pid, id);
}

# "cancel" and "close all", from agents/ctl: the agents made there (a
# session's, through its view) stop what they are doing, or go.  The
# harness writes them when the user stops the session's turn and when the
# session closes: agents a stopped turn was waiting for went on asking the
# model for minutes, and a closed session's were alive until the server
# went.  A stopped agent's own harness does the same for those it made.
agentsstop(session, close: int)
{
	for(l := agents; l != nil; l = tl l) {
		a := hd l;
		if(a.at != nil) {
			# lent, for as long as the user likes: this session's
			# conversation with it is stopped, or ends
			c := findconv(a, session);
			if(c == nil)
				continue;
			forget(c.key);
			if(close)
				endconv(a, c);
			else
				spawn writenote(a.at + "/" + c.sess + "/ctl", "cancel");
			continue;
		}
		if(a.session != session)
			continue;
		# its answer is no news now: it would begin a turn
		forget(a.id);
		if(close)
			endagent(a.id, agentdrop(a.id));
		else
			alt {
			a.stop <-= 1 =>
				;
			* =>
				;	# told already
			}
	}
}

# "lend <path>", from ctl: an agent this server did not make, at the
# client view the user has mounted (another machine's, say, exported
# there and authenticated by the mount).  It is given an id as one made
# is, and the delegation tool reaches it the same way, at
# /tool/agents/<id>; no path is granted, so nothing else can write to it,
# and a write to it is a message sent, never staged with the agent's
# changes.  What the far harness lists of others' is not chosen from:
# each session of this server's harness has a conversation of its own with
# it, opened here (openconv).
lend(c: ref Fid, m: ref Tmsg.Write, srv: ref Styxserver, path: string)
{
	err := validatepath(path);
	for(l := agents; err == nil && l != nil; l = tl l)
		if((hd l).at == path)
			err = sys->sprint("lent already: agent %d", (hd l).id);
	id := 0;
	if(err == nil)
		(id, err) = agentreserve(-1);
	if(err != nil) {
		srv.reply(ref Rmsg.Error(m.tag, "lend refused: " + err));
		return;
	}
	c.data = nil;
	spawn lendproc(callstart(m.tag, len m.data, nil), c, id, path, c.uname);
}

lendproc(cr: ref Callreply, c: ref Fid, id: int, path, who: string)
{
	pid := sys->pctl(Sys->NEWPGRP, nil);
	(sess, hold, why) := newconv(path);
	if(why == nil && sys->stat(path + "/" + sess + "/approve").t0 >= 0)
		why = path + " is an operator's view, which may allow what its agent asks: lend the client view (veltrosrv -c)";
	ev: ref Sys->FD;
	if(why == nil && (ev = sys->open(path + "/event", Sys->OREAD)) == nil)
		why = sys->sprint("%s/event: %r", path);
	# recorded, as a grant is, before anything can reach it
	if(why == nil)
		why = recordlend("lend", path, id, who);
	agl <-= 1;
	a := findchild(id, 0);
	if(why == nil && a != nil) {
		a.at = path;
		a.convs = c0 := ref Conv(0, sess, --convkeys, chan[1] of int) :: nil;
		spawn holdconv(hd c0, hold);
		a.pid = pid;
		a.up = 1;
	}
	<-agl;
	hold = nil;
	if(why != nil) {
		agentdrop(id);
		replyerr(cr, "not lent: " + why);
		return;
	}
	answer(cr, ref Rmsg.Write(cr.tag, cr.count));
	evpostc <-= "agents";
	buf := array[Sys->ATOMICIO] of byte;
	while((n := sys->read(ev, buf, len buf)) > 0) {
		(nil, lines) := sys->tokenize(string buf[0:n], "\n");
		for(; lines != nil; lines = tl lines) {
			(k, w) := sys->tokenize(hd lines, " ");
			if(k < 2 || hd tl w != "done" || a == nil)
				continue;
			for(l := a.convs; l != nil; l = tl l)
				if((hd l).sess == hd w)
					evpostc <-= sys->sprint("agent %d %s done %s", id, hd w, path);
		}
	}
	# the far end has gone, and with it the conversation
	sys->fprint(stderr, "tools9p: agent %d (%s) has gone\n", id, path);
	if(agentdrop(id) != 0)	# (0: unlent, and recorded so)
		recordlend("gone", path, id, user);
	evpostc <-= "agents";
}

# A session of the harness at path, and the descriptor that keeps it: the
# far harness ends it when that closes ("hold"), so nothing stays there of
# an asker that was killed or whose link was cut.
newconv(path: string): (string, ref Sys->FD, string)
{
	fd := sys->open(path + "/new", Sys->OREAD);
	b := array[64] of byte;
	n := 0;
	if(fd == nil || (n = sys->read(fd, b, len b)) <= 0)
		return (nil, nil, sys->sprint("%s is no agent: %r", path));
	(nil, w) := sys->tokenize(string b[0:n], " \n");
	if(w == nil || limitnum(hd w) < 0)
		return (nil, nil, path + " gave no conversation");
	hold := sys->open(path + "/" + hd w + "/ctl", Sys->OWRITE);
	if(hold != nil)
		sys->fprint(hold, "hold");
	return (hd w, hold, nil);
}

# In a proc of its own: what it closes may be on a machine that does not
# answer.
holdconv(c: ref Conv, hold: ref Sys->FD)
{
	<-c.end;
	if(hold != nil)
		sys->fprint(hold, "close");
}

convkeys := 0;		# with agl held

endconv(a: ref Agent, c: ref Conv)
{
	agl <-= 1;
	rest: list of ref Conv;
	found := 0;
	for(l := a.convs; l != nil; l = tl l)
		if(hd l == c)
			found = 1;
		else
			rest = hd l :: rest;
	a.convs = rest;
	<-agl;
	if(found)
		c.end <-= 1;
}

# "open <id>", from agents/ctl: the session's own conversation with a lent
# agent, if it has none.  They had one between them, which the lending
# opened: two sessions that asked at once were each given the other's
# answer, and a cancel of one stopped both.
openconv(cr: ref Callreply, a: ref Agent, session: int)
{
	a.lock <-= 1;
	why: string;
	if(findconv(a, session) == nil) {
		(sess, hold, e) := newconv(a.at);
		why = e;
		if(why == nil) {
			agl <-= 1;
			if(findchild(a.id, 0) == a) {
				c := ref Conv(session, sess, --convkeys, chan[1] of int);
				a.convs = c :: a.convs;
				spawn holdconv(c, hold);
			} else
				why = "it was unlent";
			<-agl;
		}
	}
	<-a.lock;
	if(why != nil)
		replyerr(cr, why);
	else
		answer(cr, ref Rmsg.Write(cr.tag, cr.count));
}

# The record of an agent lent ("lend"), or gone of itself ("gone"); with
# no audit sink there is none.  Not in the serve loop.
recordlend(op, path: string, id: int, who: string): string
{
	required := op == "lend" && sys->stat(Audit->ONFILE).t0 >= 0;
	if(sys->stat(Audit->LOGFILE).t0 < 0) {
		if(required)
			return unrecorded(sys->sprint("%r"), required);
		return nil;
	}
	audit := load Audit Audit->PATH;
	if(audit == nil)
		return unrecorded(sys->sprint("cannot load %s: %r", Audit->PATH), required);
	audit->init();
	return sealgrant(audit, op, lendmsg(audit, path, id, op == "lend"), who, required);
}

lendmsg(audit: Audit, path: string, id, on: int): string
{
	return sys->sprint("path=%s was=%s now=%s agent=%d", audit->value(path),
		onoff(!on), onoff(on), id);
}

# The id of the agent lent at path, or 0.
lentid(path: string): int
{
	for(l := agents; l != nil; l = tl l)
		if((hd l).at == path)
			return (hd l).id;
	return 0;
}

# "unlend <path>", from ctl, once it is recorded.
unlend(path: string): string
{
	for(l := agents; l != nil; l = tl l)
		if((hd l).at == path) {
			a := hd l;
			for(c := a.convs; c != nil; c = tl c)
				forget((hd c).key);
			agentdrop(a.id);
			# (its reader of events; the conversations' procs end themselves)
			fd := sys->open(sys->sprint("/prog/%d/ctl", a.pid), Sys->OWRITE);
			if(fd != nil)
				sys->fprint(fd, "kill");
			return nil;
		}
	return "not lent: " + path;
}

# "close <id>", from agents/ctl: a child of this agent and all below it.
agentclose(args: string, session: int): string
{
	(n, w) := sys->tokenize(args, " \t");
	if(n != 1)
		return "usage: close <id>";
	id := limitnum(hd w);
	if(id <= 0 || findchild(id, session) == nil)
		return "no agent " + hd w + " of this agent";
	if(findchild(id, 0).at != nil)
		return sys->sprint("agent %d was lent by the user, who ends that (unlend)", id);
	endagent(id, agentdrop(id));
	return nil;
}

# A write to agents/new: "[tools=<csv>] [paths=<csv>]", checked here, in
# the write, as provision is (delegation); the agent is made by a proc of
# its own, and the write answered when it is ready or has failed.
agentnew(srv: ref Styxserver, m: ref Tmsg.Write, c: ref Fid, spec: string)
{
	(nil, toks) := sys->tokenize(spec, " \t");
	# type=<persona>: its harness's sessions take that role
	# (/lib/veltro/agents/<persona>.txt); the rest is the grant
	persona := "";
	err: string;
	rest: list of string;
	for(; toks != nil; toks = tl toks)
		if(len hd toks > 5 && (hd toks)[0:5] == "type=") {
			if(persona != "")
				err = "duplicate type= attr";
			persona = (hd toks)[5:];
			if(!personaname(persona) || rf("/lib/veltro/agents/" + persona + ".txt") == nil)
				err = "no such agent type: " + persona;
		} else
			rest = hd toks :: rest;
	toollist: list of string;
	pathcaps: list of ref BoundPath;
	if(err == nil)
		(toollist, pathcaps, err) = delegation(rest);
	id := 0;
	if(err == nil)
		(id, err) = agentreserve(sessionkey(c.path));
	if(err != nil) {
		srv.reply(ref Rmsg.Error(m.tag, "agent refused: " + err));
		return;
	}
	c.data = nil;
	rargs := childargs("/tool", activityid, toollist, pathcaps);
	spawn agentstart(callstart(m.tag, len m.data, nil), c, id, rargs, persona);
}

personaname(s: string): int
{
	if(s == "" || len s > 64)
		return 0;
	for(i := 0; i < len s; i++)
		if(!(s[i] >= 'a' && s[i] <= 'z' || s[i] >= '0' && s[i] <= '9' || s[i] == '-' || s[i] == '_'))
			return 0;
	return 1;
}

agentstart(cr: ref Callreply, c: ref Fid, id: int, rargs: list of string, persona: string)
{
	ready := chan[1] of string;
	pidc := chan[1] of int;
	stop := chan[1] of int;
	if((sa := findchild(id, 0)) != nil)
		stop = sa.stop;
	spawn agentproc(id, rargs, persona, pidc, ready, stop);
	pid := <-pidc;
	closed := 0;
	agl <-= 1;
	if((ag := findchild(id, 0)) != nil)
		ag.pid = pid;
	else
		closed = 1;
	<-agl;
	why: string;
	if(closed)
		why = "closed while it was made";
	else {
		tick := chan of int;
		tpid := chan[1] of int;
		spawn agenttimer(tick, tpid, 30*1000);
		tp := <-tpid;
		alt {
		why = <-ready =>
			killpid(tp);
		<-tick =>
			why = "did not start in 30 s";
		}
	}
	if(why != nil) {
		agentdrop(id);
		endagent(id, pid);
		sys->fprint(stderr, "tools9p: agent %d: %s\n", id, why);
		replyerr(cr, "agent not made: " + why);
		return;
	}
	agl <-= 1;
	if((ag = findchild(id, 0)) != nil)
		ag.up = 1;
	<-agl;
	c.data = array of byte (string id + "\n");
	answer(cr, ref Rmsg.Write(cr.tag, cr.count));
	evpostc <-= "agents";
}

# The agent's process: its name space, its tool service and harness in
# it, and its views posted, served by exporting them from here.
agentproc(id: int, rargs: list of string, persona: string, pidc: chan of int, ready: chan of string, stop: chan of int)
{
	# descriptors of its own: its account's fid goes when it is gone
	pid := sys->pctl(Sys->FORKNS|Sys->FORKFD, nil);
	pidc <-= pid;
	why: string;
	shadows := agentshadows(id, pid);
	ensuredir(shadows);
	if(sys->bind(shadows, SHADOW_BASE, Sys->MREPL|Sys->MCREATE) < 0)
		sys->fprint(stderr, "tools9p: agent %d: %s: %r\n", id, shadows);
	acct := sys->open(controlmount(mountpt_g) + "/tree", Sys->ORDWR);
	if(acct == nil)
		why = sys->sprint("no account on the tree: %r");
	else
		why = agentup(id, acct, rargs, persona);
	post9p: Post9p;
	if(why == nil) {
		post9p = load Post9p Post9p->PATH;
		if(post9p == nil)
			why = sys->sprint("cannot load post9p: %r");
	}
	cc := chan of ref Sys->FD;
	oc := chan of ref Sys->FD;
	if(why == nil) {
		post9p->init();
		(pc, e) := post9p->postas(agentspec(id), "fs", cc);
		if(pc != nil)
			(pc, e) = post9p->postas(agentspec(id), "ctl", oc);
		if(pc == nil)
			why = "cannot post its views: " + e;
	}
	ready <-= why;
	if(why != nil)
		return;
	spawn agentwatch(id);
	for(;;) alt {
	fd := <-cc =>
		sys->export(fd, "/mnt/agent", Sys->EXPASYNC);
	fd := <-oc =>
		sys->export(fd, "/mnt/veltro", Sys->EXPASYNC);
	<-stop =>
		spawn tosessions("ctl", "cancel");
	}
}

# The agent's harness's events, to its parent: "agent <id> <session>
# <what>" on the parent's event file (agentevent).
agentwatch(id: int)
{
	fd := sys->open("/mnt/veltro/event", Sys->OREAD);
	if(fd == nil) {
		sys->fprint(stderr, "tools9p: agent %d: no events: %r\n", id);
		return;
	}
	buf := array[Sys->ATOMICIO] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0) {
		(nil, lines) := sys->tokenize(string buf[0:n], "\n");
		for(; lines != nil; lines = tl lines)
			evpostc <-= sys->sprint("agent %d %s #s%s", id, hd lines, agentspec(id));
	}
}

# Whom to tell when a child's turn ends: the children the agent said it
# is not waiting for ("notify <id>", from the delegation tool's send).
notify: list of int;
late: list of int;		# and of those, lent agents that were in a turn when written to ("late <id>")
answered: list of int;		# and of those, whose answer it has not taken up

# A child's event, in the serve loop.  A turn's end the agent asked to
# be told of is told to it as a harness note, in each of its sessions;
# its own harness is at /mnt/veltro in this name space (agentup).  A
# root's harness is its presenter's, which is told on event: "agent <id>
# <session> answered <spec>".
agentevent(srv: ref Styxserver, w: string)
{
	(n, f) := sys->tokenize(w, " ");
	if(n != 5 || hd tl tl tl f != "done")
		return;
	id := limitnum(hd tl f);
	key := id;
	if((a := findchild(id, 0)) != nil && a.at != nil) {
		key = 0;
		for(l := a.convs; l != nil; l = tl l)
			if((hd l).sess == hd tl tl f)
				key = (hd l).key;
	}
	if(!intlist_contains(notify, key))
		return;
	forget(key);
	if(myid == 0) {
		answered = key :: answered;
		postevent(srv, sys->sprint("agent %d %s answered %s", id, hd tl tl f, hd tl tl tl tl f));
	} else
		spawn note(sys->sprint("agent %d has answered your last message to it: 'agent wait %d' gives its answer.", id, id));
}

intlist_remove(l: list of int, v: int): list of int
{
	out: list of int;
	for(; l != nil; l = tl l)
		if(hd l != v)
			out = hd l :: out;
	return out;
}

note(text: string)
{
	tosessions("note", text);
}

# text, written to file f of each session of the harness in this name
# space.
tosessions(f, text: string)
{
	fd := sys->open("/mnt/veltro", Sys->OREAD);
	if(fd == nil)
		return;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(d[i].mode & Sys->DMDIR && limitnum(d[i].name) >= 0)
				writenote("/mnt/veltro/" + d[i].name + "/" + f, text);
	}
}

writenote(f, text: string)
{
	fd := sys->open(f, Sys->OWRITE);
	if(fd == nil)
		return;
	b := array of byte text;
	sys->write(fd, b, len b);
}

agentup(id: int, acct: ref Sys->FD, rargs: list of string, persona: string): string
{
	t9p := load Tools9p "/dis/veltro/tools9p.dis";
	if(t9p == nil)
		return sys->sprint("cannot load tools9p: %r");
	tready := chan[1] of string;
	{
		t9p->agent(rargs, acct, treename, id, tready);
	} exception e {
	"*" =>
		return "its tool service did not start: " + e;
	}
	if((why := <-tready) != nil)
		return why;
	vs := load VeltroSrv VeltroSrv->PATH;
	if(vs == nil)
		return sys->sprint("cannot load veltrosrv: %r");
	vargs := "veltrosrv" :: "-m" :: "/tool" :: "-M" :: "/mnt/veltro" :: "-c" :: "/mnt/agent" ::
		"-S" :: sys->sprint("/tmp/veltro/scratch/%d", activityid) ::
		"-a" :: "child=" + agentspec(id) :: nil;
	if(persona != "")
		vargs = "veltrosrv" :: "-P" :: persona :: tl vargs;
	{
		vs->init(nil, vargs);
	} exception e {
	"*" =>
		return "its harness did not start: " + e;
	}
	return nil;
}

# A delegation call's view of this agent's children: each one's client
# view at /tool/agents/<id>, mounted here, before NODEVS, from what it
# posted.
mountchildren(session: int)
{
	# on what the call's /tool will be: its session's view, if it has one
	tool := mountpt_g;
	if(session != 0)
		tool = sys->sprint("%s/.s/%d", mountpt_g, session-1);
	for(l := mychildren(session); l != nil; l = tl l) {
		a := hd l;
		if(!a.up)
			continue;
		if(a.at != nil) {
			if(sys->bind(a.at, sys->sprint("%s/agents/%d", tool, a.id), Sys->MREPL) < 0)
				sys->fprint(stderr, "tools9p: agent %d: %s: %r\n", a.id, a.at);
			continue;
		}
		fd := sys->open("#s" + agentspec(a.id) + "/fs", Sys->ORDWR);
		if(fd == nil || sys->mount(fd, nil, sys->sprint("%s/agents/%d", tool, a.id), Sys->MREPL, nil) < 0)
			sys->fprint(stderr, "tools9p: agent %d: cannot mount its view: %r\n", a.id);
	}
}

# Return manifest file path for a given tools9p mount point.
# /tool → /tmp/veltro/.ns/manifest
# /tool.N → /tmp/veltro/.ns/manifest.N
manifestpath(mpt: string): string
{
	# an agent's tools9p is at /tool in its own name space
	if(myid != 0)
		return sys->sprint("/tmp/veltro/.ns/manifest.agent.%s.%d", treename, myid);
	if(mpt == "/tool")
		return "/tmp/veltro/.ns/manifest";
	# Extract suffix after "/tool."
	if(len mpt > 6 && mpt[0:6] == "/tool.")
		return "/tmp/veltro/.ns/manifest." + mpt[6:];
	return "/tmp/veltro/.ns/manifest";
}

# Write namespace manifest at startup so the UI shows the agent's
# namespace before any tool calls happen. Runs in a throwaway goroutine
# with its own FORKNS — the restricted namespace is discarded after
# emitmanifest completes.
emitmanifestnow(mpath: string, ready: chan of int)
{
	nsconstruct := load NsConstruct NsConstruct->PATH;
	if(nsconstruct == nil) {
		ready <-= 1;
		if(provready != nil)
			provready <-= "cannot load nsconstruct";
		return;
	}
	nsconstruct->init();
	if(sys->pctl(Sys->FORKNS, nil) < 0) {
		# not restricted here: it would be the server's own name space
		sys->fprint(stderr, "tools9p: manifest: cannot fork the name space: %r\n");
		ready <-= 1;
		if(provready != nil)
			provready <-= "cannot fork the name space";
		return;
	}

	hasxenith := 0;
	if(findtool("xenith") != nil)
		hasxenith = 1;
	toolnames: list of string = nil;
	for(t := tools; t != nil; t = tl t)
		toolnames = (hd t).name :: toolnames;
	allpaths: list of string;
	for(bp := boundpaths; bp != nil; bp = tl bp)
		if(!strlist_contains(allpaths, (hd bp).path))
			allpaths = (hd bp).path :: allpaths;
	if(findtool("wallet") != nil || findtool("payfetch") != nil)
		if(!strlist_contains(allpaths, "/mnt/wallet"))
			allpaths = "/mnt/wallet" :: allpaths;
	for(tl3 := toolnames; tl3 != nil; tl3 = tl tl3)
		allpaths = addtoolpaths(allpaths, hd tl3);
	caps := ref NsConstruct->Capabilities(
		toolnames, allpaths, nil, nil, nil, nil, 0, hasxenith, activityid, genwritepaths(boundpaths)
	, nil);
	# Why the first name space could not be made, for the parent that
	# provisioned this server: told "", it reported the child confined
	# and ready when no call of it would run.
	why := "";
	{
		mfd := nsconstruct->openmanifest(mpath);
		nserr := nsconstruct->restrictns(caps);
		if(nserr != nil) {
			sys->fprint(stderr, "tools9p: manifest restrictns failed: %s\n", nserr);
			why = "namespace restriction failed: " + nserr;
		} else {
			nsconstruct->emitmanifest(caps, mfd);
		}
	} exception e {
	"*" =>
		sys->fprint(stderr, "tools9p: manifest exception: %s\n", e);
		why = "namespace restriction failed: " + e;
	}
	ready <-= 1;
	if(provready != nil)
		provready <-= why;
	# the first name space is made: a reader of event (lucictx) reads
	# the manifest now rather than looking for it
	evpostc <-= "paths";
}

# Apply namespace restriction to the current (already-forked) namespace.
# Caller (asyncexec) is responsible for FORKNS and the /tool bind
# BEFORE calling this — that ordering ensures /tool.N survives restriction.
applynsrestriction(invokedtool: string): string
{
	return restrictwith(invokedtool, boundpaths);
}

# The same with other bound paths than those in force: a grant change is
# recorded with what it gives before it is made (checkpath).
restrictwith(invokedtool: string, bound: list of ref BoundPath): string
{
	nsconstruct := load NsConstruct NsConstruct->PATH;
	if(nsconstruct == nil)
		return sys->sprint("cannot load nsconstruct: %r");
	nsconstruct->init();
	# /chan is an explicit per-operation capability. Browse creates a Xenith
	# window; xenith controls windows. No other invocation sees window contents.
	hasxenith := invokedtool == "xenith" || invokedtool == "browse";
	# Attenuate to the current operation. The agent may have many tools in its
	# menu, but this child namespace receives only the invoked tool's authority.
	# Passing caps.tools lets restrictns() apply the security model:
	#   - sh.dis bound to /dis when exec is in the list (step 1)
	#   - /dis/veltro/tools restricted to registered .dis files (step 2)
	# sh.dis appears ONLY if exec was explicitly passed by the caller.
	toolnames := invokedtool :: nil;
	# spawn delegates. Its children load their tools from /dis/veltro/tools
	# when it runs, in namespaces forked from this one and narrowed to each
	# child's spec; so the spawn invocation holds the delegation budget's
	# authority, and only that (INFR-486). A tool outside the budget is not
	# in this namespace for a child to load.
	if(invokedtool == "spawn")
		for(cb := childbudget(); cb != nil; cb = tl cb)
			if(!strlist_contains(toolnames, hd cb))
				toolnames = hd cb :: toolnames;
	# The path grants, from -p and from ctl.
	# Called per-invocation from asyncexec(), so boundpaths always reflects
	# the current state — paths bound via the GUI after startup are captured.
	# Exec is special: it is raw shell authority, so a read-only grant is
	# exposed to it only where a server refuses the writes shell redirection
	# would make (execpaths). Explicit rw grants are staged by cowfs.
	allpaths: list of string;
	if(invokedtool == "exec")
		allpaths = execpaths();
	else
		for(bp2 := bound; bp2 != nil; bp2 = tl bp2)
			if(!strlist_contains(allpaths, (hd bp2).path))
				allpaths = (hd bp2).path :: allpaths;
	# /mnt/speech is not a path grant: nsconstruct derives it from the say
	# and hear tools, narrowed to their files (say, voices; ask).
	# Auto-grant /mnt/wallet when wallet or payfetch tool is registered.
	if(invokedtool == "wallet" || invokedtool == "payfetch")
		if(!strlist_contains(allpaths, "/mnt/wallet"))
			allpaths = "/mnt/wallet" :: allpaths;
	for(tn := toolnames; tn != nil; tn = tl tn)
		allpaths = addtoolpaths(allpaths, hd tn);
	# The install's audit sink, for the spawn tool to hand to each
	# subagent: the append file alone.  Seen from here it can be found;
	# from inside the call's name space it could not, so a subagent's
	# work was never recorded, required or not.
	if(invokedtool == "spawn" && sys->stat(Audit->LOGFILE).t0 >= 0)
		allpaths = addpath(allpaths, Audit->LOGFILE);
	writepaths := genwritepaths(bound);
	if(invokedtool == "exec")
		writepaths = execwritepaths();
	caps := ref NsConstruct->Capabilities(
		toolnames, allpaths, nil, nil, nil, nil, 0, hasxenith, activityid, writepaths
	, nil);
	err: string;
	{
		err = nsconstruct->restricttoolns(caps);
		if(err != nil)
			sys->fprint(stderr, "tools9p: restrictns failed: %s\n", err);
	} exception e {
	"*" =>
		sys->fprint(stderr, "tools9p: restrictns exception: %s\n", e);
		err = e;
	}
	# What it made, made or failed, for the call's reclaim.
	noteshadows(sys->pctl(0, nil), nsconstruct->shadows());
	return err;
}

noteshadows(pid: int, names: list of string)
{
	if(names == nil)
		return;
	shadowlock <-= 1;
	callshadows = (pid, names) :: callshadows;
	<-shadowlock;
}

# Take the shadows recorded for pid out of the table.
takeshadows(pid: int): list of string
{
	shadowlock <-= 1;
	names: list of string;
	rest: list of (int, list of string);
	for(l := callshadows; l != nil; l = tl l) {
		(p, n) := hd l;
		if(p == pid) {
			for(; n != nil; n = tl n)
				names = hd n :: names;
		} else
			rest = hd l :: rest;
	}
	callshadows = rest;
	<-shadowlock;
	return names;
}

addtoolpaths(paths: list of string, tool: string): list of string
{
	case tool {
	"launch" =>
		return addpath(paths, "/dis/wm");
	"charon" =>
		return addpath(paths, "/mnt/charon");
	"editor" =>
		return addpath(paths, "/mnt/editor");
	"shell" =>
		return addpath(paths, "/mnt/shell");
	"fractal" =>
		return addpath(paths, "/mnt/fractal");
	"man" =>
		return addpath(paths, "/mnt/man");
	"spawn" =>
		# Each child's own model session, opened (/mnt/llm/new) before
		# the child's namespace is narrowed; the child keeps only its
		# open files.  Without it no child had a model, and every spawn
		# failed "LLM returned empty response".
		return addpath(paths, "/mnt/llm");
	"limbo" =>
		# The model it asks, and the compiler and interfaces its compile
		# gate needs (without them the gate could not run).
		paths = addpath(paths, "/dis/limbo.dis");
		paths = addpath(paths, "/module");
		return addpath(paths, "/mnt/llm");
	}
	for(mg := manifestgrants; mg != nil; mg = tl mg) {
		(mn, mp) := hd mg;
		if(mn == tool)
			for(; mp != nil; mp = tl mp)
				paths = addpath(paths, hd mp);
	}
	return paths;
}

addpath(paths: list of string, path: string): list of string
{
	if(strlist_contains(paths, path))
		return paths;
	return path :: paths;
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, pidc: chan of int, navops: chan of ref Navop, mounted: chan of int)
{
	# stderr keeps its number: it is used by every proc of the server,
	# whichever descriptor table that proc has.  (Left out, its number
	# named whatever a call later opened there.)
	keep := 1::2::stderr.fd::srv.fd.fd::nil;
	if(up != nil)
		keep = up.fd :: keep;
	pidc <-= sys->pctl(Sys->NEWFD, keep);

	restricted := 0;

Serve:
	for(;;) {
		gm: ref Tmsg;
		alt {
		gm = <-tchan =>
			;
		w := <-evpostc =>
			if(len w > 6 && w[0:6] == "agent ")
				agentevent(srv, w);
			if(up != nil && blockedline(w))
				spawn treeup("event " + w);
			postevent(srv, w);
			continue;
		a := <-answerc =>
			# not if its caller flushed it
			if(callend(a.cr))
				srv.reply(a.r);
			continue;
		cerr := <-changedc =>
			endchange(srv, cerr);
			nextchange(srv);
			continue;
		}
		if(gm == nil)
			break;
		# Wait for mount completion before allowing tool invocations.
		# Restriction is applied per-invocation in asyncexec() so that
		# paths bound after startup are always captured at call time.
		if(!restricted) {
			alt {
			<-mounted =>
				restricted = 1;
			* =>
				;  # Mount not ready yet, continue serving
			}
		}

		pick m := gm {
		Readerror =>
			sys->fprint(stderr, "tools9p: fatal read error: %s\n", m.error);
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

			# Clear any previous result data
			c.data = nil;

			qid := Qid(c.path, 0, c.qtype);
			c.open(mode, qid);
			if(TYPE(c.path) == Qevent)
				evfids = ref Evfid(m.fid, nil, nil) :: evfids;
			if(TYPE(c.path) == Qview) {
				v := ref View(m.fid, chan[32] of array of byte, chan[1] of ref Tmsg.Read,
					chan[8] of int, chan[1] of int);
				views = v :: views;
				spawn viewproc(srv, v);
			}
			srv.reply(ref Rmsg.Open(m.tag, qid, srv.iounit()));

		Read =>
			(c, err) := srv.canread(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}

			if(c.qtype & Sys->QTDIR) {
				srv.read(m);  # navigator handles directory reads
				break;
			}

			qtype := TYPE(c.path);

			case qtype {
			Qtools =>
				# List all tool names
				data := array of byte gentoollist();
				srv.reply(styxservers->readbytes(m, data));

			Qgrantable =>
				srv.reply(styxservers->readbytes(m, array of byte gengrantablelist()));

			Qhelp =>
				# Return last help query result (stored globally so
				# separate write/read fids see the same data)
				if(helpresult == nil)
					helpresult = array of byte ("Write a tool name to get documentation.\nAvailable: " + gentoollist());
				srv.reply(styxservers->readbytes(m, helpresult));

			Qregistry =>
				# Return space-separated list of tool names
				# This is a synchronous read that doesn't go through 9P message queue,
				data := array of byte genregistrylist();
				srv.reply(styxservers->readbytes(m, data));

			Qctl =>
				srv.reply(styxservers->readbytes(m, array of byte ""));

			Qpaths =>
				srv.reply(styxservers->readbytes(m, array of byte genpathlist()));

			Qns =>
				# Built once per open, at its first read, so a reader
				# taking it in pieces sees one name space.  Building it
				# walks /tool, which this loop serves: off the loop.
				if(c.data == nil)
					spawn nsview(srv, m, c);
				else
					srv.reply(styxservers->readbytes(m, c.data));

			Qevent =>
				evread(srv, m);

			Qview =>
				if((v := findview(m.fid)) != nil)
					v.rc <-= m;
				else
					srv.reply(ref Rmsg.Error(m.tag, "view not open"));

			Qbudget =>
				srv.reply(styxservers->readbytes(m, array of byte genbudgetlist()));

			Qactivity =>
				srv.reply(styxservers->readbytes(m, array of byte string activityid));

			Qstore =>
				srv.reply(styxservers->readbytes(m, array of byte storekey(sessionkey(c.path))));

			Qsessnew =>
				# A session's view, numbered by this server: each
				# open of new is one, read as often as liked.
				if(c.data == nil)
					c.data = array of byte (string newsession() + "\n");
				srv.reply(styxservers->readbytes(m, c.data));

			Qprovision =>
				srv.reply(styxservers->readbytes(m, array of byte genprovisionstates()));

			Qagentnew =>
				if(c.data == nil)
					srv.reply(ref Rmsg.Error(m.tag, "no agent made on this fid: write a request first"));
				else
					srv.reply(styxservers->readbytes(m, c.data));

			Qagentctl =>
				srv.reply(styxservers->readbytes(m, array of byte genagents(sessionkey(c.path))));

			Qagentlimits =>
				srv.reply(styxservers->readbytes(m, array of byte (genlimits() + genhop(sessionkey(c.path)))));

			Qtree =>
				if((ta := findaccount(m.fid)) == nil || ta.ans == nil)
					srv.reply(ref Rmsg.Error(m.tag, "no answer on this fid: write a request first"));
				else
					srv.reply(styxservers->readbytes(m, ta.ans));

			Qmetarole =>
				srv.reply(styxservers->readbytes(m, array of byte (agentrole + "\n")));

			Qmetaxenith =>
				xv := "0";
				if(findtool("xenith") != nil)
					xv = "1";
				srv.reply(styxservers->readbytes(m, array of byte (xv + "\n")));

			Qmetaactid =>
				srv.reply(styxservers->readbytes(m, array of byte (string activityid + "\n")));

			Qmetanodevs =>
				srv.reply(styxservers->readbytes(m, array of byte (agentnodevs + "\n")));

			Qmetaaudit =>
				# Whether this install requires auditing (Audit->ONFILE,
				# a file of the host's), for the spawn tool, whose name
				# space has no /usr to look in.
				av := "off";
				if(sys->stat(Audit->ONFILE).t0 >= 0)
					av = "required";
				srv.reply(styxservers->readbytes(m, array of byte (av + "\n")));

			* =>
				# Tool directory/subfile reads
				if(qtype >= Qtoolbase) {
					suboff := toolqtype(qtype).t1;
					ti := findtoolbyqid(qtype);
					if(ti == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					case suboff {
					Qtool_dir =>
						srv.read(m);  # directory read via navigator
					Qtool_ctl or Qtool_run =>
						if((args := takeargs(c.fid)) != nil) {
							spawn asyncexec(callstart(m.tag, 0, m), ti, c, sessionkey(c.path), argstring(args));
						} else if(c.data != nil)
							srv.reply(styxservers->readbytes(m, c.data));
						else {
							if(ti.result == nil)
								ti.result = array of byte "error: no result (write arguments first)";
							srv.reply(styxservers->readbytes(m, ti.result));
						}
					Qtool_doc =>
						doc := gettooldoc(ti.name);
						srv.reply(styxservers->readbytes(m, array of byte doc));
					Qtool_schema =>
						sch := gettoolschema(ti.name);
						srv.reply(styxservers->readbytes(m, array of byte sch));
					* =>
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					}
				} else {
					srv.reply(ref Rmsg.Error(m.tag, Eperm));
				}
			}

		Write =>
			(c, merr) := srv.canwrite(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, merr));
				break;
			}

			qtype := TYPE(c.path);
			data := string m.data;

			# Strip trailing newline
			if(len data > 0 && data[len data - 1] == '\n')
				data = data[0:len data - 1];

			case qtype {
			Qview =>
				# 9P messages for the agent's name space: to its proc
				if((v := findview(m.fid)) != nil) {
					v.wc <-= m.data;
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				} else
					srv.reply(ref Rmsg.Error(m.tag, "view not open"));

			Qhelp =>
				# Write tool name, store documentation globally
				# (so a different fid's read sees it)
				doc := gettooldoc(data);
				helpresult = array of byte doc;
				srv.reply(ref Rmsg.Write(m.tag, len m.data));

			Qctl =>
				# Dynamic tool management: "add <name>" or "remove <name>"
				# Namespace path management: "bindpath <path>" or "unbindpath <path>"
				# WARNING: any process with write access to /tool/ctl can escalate
				# agent capabilities. Restrict ctl file permissions if needed.
				# A change of what the agent holds is recorded before it is
				# made (grant changes, below), and answered then.
				if(isgrantchange(data)) {
					changes = appendchange(changes, ref Change(data, c.uname,
						callstart(m.tag, len m.data, nil), nil, nil, nil, nil, nil));
					nextchange(srv);
				} else if(len data > 5 && data[0:5] == "lend ") {
					lend(c, m, srv, data[5:]);
				} else if(len data > 6 && data[0:6] == "limit ") {
					if((e := setlimit(data[6:])) != nil)
						srv.reply(ref Rmsg.Error(m.tag, e));
					else
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
				} else if(len data > 10 && data[0:10] == "provision ") {
					# "provision <id> [tools=<csv>] [paths=<csv>]"
					# Validate inline so a refused delegation fails THIS write
					# (INFR-405); only a fully-granted request is launched, and
					# it launches in the UNRESTRICTED parent namespace
					# (serveloop runs before any restrictns).
					(pid0, pmpt, prargs, perr0) := provisionparse(data[10:]);
					if(perr0 == nil)
						perr0 = provisionbusy(pid0);
					if(perr0 != nil) {
						sys->fprint(stderr, "tools9p: provision: %s\n", perr0);
						srv.reply(ref Rmsg.Error(m.tag, "provision refused: " + perr0));
					} else {
						setprovisionstate(pid0, "starting");
						# lucifer's loop writes this one: it is not kept
						# waiting; the activity's status says how it went
						spawn provisionbg(pid0, pmpt, prargs);
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					}
				} else if(len data > 7 && data[0:7] == "forget ") {
					# "forget <n>": session n's stores go (.s/n's,
					# /tool/store "A.n"); its harness has closed it
					(fid0, ferr) := parseactivityid(data[7:]);
					if(ferr == nil && len data[7:] > 9)
						ferr = "too long";
					if(ferr != nil) {
						srv.reply(ref Rmsg.Error(m.tag, "invalid session: " + ferr));
						break;
					}
					removestores(storekey(fid0+1));
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				} else {
					srv.reply(ref Rmsg.Error(m.tag, "usage: add|remove <tool> or bindpath|unbindpath <path> [ro|rw] or setperm <path> <ro|rw> or budget-add|budget-remove <tool> or limit <name> <n> or lend|unlend <path> or provision <id> or forget <session>"));
				}

			Qagentnew =>
				agentnew(srv, m, c, data);

			Qtree =>
				if((e := treewrite(srv, m.fid, data)) != nil)
					srv.reply(ref Rmsg.Error(m.tag, e));
				else
					srv.reply(ref Rmsg.Write(m.tag, len m.data));

			Qagentctl =>
				(nw, w) := sys->tokenize(data, " \t");
				if(nw == 2 && hd w == "open") {
					ag := findchild(limitnum(hd tl w), sessionkey(c.path));
					if(ag == nil)
						srv.reply(ref Rmsg.Error(m.tag, "no agent " + hd tl w + " of this agent"));
					else if(ag.at == nil || findconv(ag, sessionkey(c.path)) != nil)
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					else {
						spawn openconv(callstart(m.tag, len m.data, nil), ag, sessionkey(c.path));
					}
				} else if(nw == 2 && (hd w == "notify" || hd w == "late" || hd w == "quiet")) {
					id := limitnum(hd tl w);
					ag := findchild(id, sessionkey(c.path));
					if(ag == nil) {
						srv.reply(ref Rmsg.Error(m.tag, "no agent " + hd tl w + " of this agent"));
						break;
					}
					key := convkey(ag, sessionkey(c.path));
					if(key == 0) {
						srv.reply(ref Rmsg.Error(m.tag, "no conversation with agent " + hd tl w + ": open it"));
						break;
					}
					forget(key);
					if(hd w != "quiet")
						notify = key :: notify;
					if(hd w == "late")
						late = key :: late;
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				} else if(nw == 3 && hd w == "hop" && len hd tl tl w <= 48 && limitnum(hd tl w) >= 0) {
					sethop(sessionkey(c.path), limitnum(hd tl w), hd tl tl w);
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				} else if(nw == 1 && hd w == "cancel" || nw == 2 && hd w == "close" && hd tl w == "all") {
					agentsstop(sessionkey(c.path), nw == 2);
					if(nw == 2)
						sethop(sessionkey(c.path), 0, "");
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
					if(nw == 2)
						postevent(srv, "agents");
				} else if(len data > 6 && data[0:6] == "close ") {
					if((e := agentclose(data[6:], sessionkey(c.path))) != nil)
						srv.reply(ref Rmsg.Error(m.tag, e));
					else {
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
						postevent(srv, "agents");
					}
				} else
					srv.reply(ref Rmsg.Error(m.tag, "usage: open|close|notify|late|quiet <id> or cancel or close all"));

			Qprovision =>
				# Agent-visible provisioning is intentionally narrow: the child task
				# may only receive subsets of the current tool/path grants. A request
				# naming anything outside them is refused here, in the write, so the
				# caller cannot mistake a dropped grant for a provisioned child.
				if(len data > 7 && data[0:7] == "cancel ") {
					(cid, cerr) := parseactivityid(data[7:]);
					if(cerr != nil) {
						srv.reply(ref Rmsg.Error(m.tag, "invalid cancellation: " + cerr));
					} else if(getprovisionstate(cid) != "starting") {
						# Only a provisioning under way is cancelled: for
						# any other id this took a running task's tool
						# server away, or marked one never asked for.
						srv.reply(ref Rmsg.Error(m.tag, sys->sprint("activity %d is not being provisioned", cid)));
					} else {
						setprovisionstate(cid, "cancelled");
						provisionstatus(cid, "failed: provisioning cancelled");
						provisioncleanup("/tool." + string cid);
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
					}
				} else {
					(qid0, qmpt, qrargs, qerr) := provisionparse(data);
					if(qerr == nil)
						qerr = provisionbusy(qid0);
					if(qerr != nil) {
						sys->fprint(stderr, "tools9p: provision: %s\n", qerr);
						srv.reply(ref Rmsg.Error(m.tag, "provision refused: " + qerr));
					} else {
						setprovisionstate(qid0, "starting");
						spawn provisionrun(srv, m.tag, len m.data, qid0, qmpt, qrargs);
					}
				}

			* =>
				# Tool ctl writes - execute asynchronously to avoid blocking serveloop.
				# Long-running tools (e.g. spawn with multi-step LLM) can take
				# tens of seconds. Running them inline blocks ALL 9P traffic,
				# which starves Xenith's row.qlock and freezes the UI.
				# The Write reply is deferred until exec completes, so the
				# client still sees blocking semantics — but the serveloop
				# remains free to service other fids.
				if(qtype >= Qtoolbase) {
					suboff := toolqtype(qtype).t1;
					if(suboff != Qtool_ctl && suboff != Qtool_run) {
						srv.reply(ref Rmsg.Error(m.tag, Eperm));
						break;
					}
					ti := findtoolbyqid(qtype);
					if(ti == nil) {
						srv.reply(ref Rmsg.Error(m.tag, Enotfound));
						break;
					}
					args := catargs(takeargs(c.fid), m.data);
					if(len args > MAXARGS) {
						srv.reply(ref Rmsg.Error(m.tag, "tool arguments too large"));
						break;
					}
					if(len m.data >= srv.iounit()) {
						keepargs(c.fid, args);
						srv.reply(ref Rmsg.Write(m.tag, len m.data));
						break;
					}
					spawn asyncexec(callstart(m.tag, len m.data, nil), ti, c, sessionkey(c.path), argstring(args));
				} else {
					srv.reply(ref Rmsg.Error(m.tag, Eperm));
				}
			}

		Clunk =>
			if((args := takeargs(m.fid)) != nil) {
				f := srv.getfid(m.fid);
				if(f != nil && (ti := findtoolbyqid(TYPE(f.path))) != nil)
					spawn asyncexec(ref Callreply(m.tag, 0, nil, 1, 0, 0, 0), ti, nil, sessionkey(f.path), argstring(args));
			}
			evclunk(m.fid);
			viewclunk(m.fid);
			treeclunk(m.fid);
			srv.clunk(m);

		Remove =>
			# as a clunk, without the call: what the fid held (arguments
			# not yet run, an event queue, a view's proc and name space)
			# was kept for the server's life
			takeargs(m.fid);
			evclunk(m.fid);
			viewclunk(m.fid);
			treeclunk(m.fid);
			srv.remove(m);

		Flush =>
			# a flushed call's answer is not sent when it comes, and the
			# call is ended: nobody waits for it
			flushcall(m.oldtag);
			evflush(m.oldtag);
			for(vl := views; vl != nil; vl = tl vl)
				alt {
				(hd vl).fc <-= m.oldtag =>
					;
				* =>
					;
				}
			srv.default(gm);

		* =>
			srv.default(gm);
		}
	}
	serving = 0;
	navops <-= nil;  # shut down navigator
}

#
# Grant changes, from ctl: add and remove (tools), bindpath, unbindpath
# and setperm (paths), budget-add and budget-remove (tools a child may be
# given), and unlend (an agent; lend is recorded by lendproc, which may
# wait for another machine).  Each is one audit record, source tools9p,
# event grant, sealed before the change is in force, so that in the chain every call made
# under a grant comes after it:
#	tools=/tool activity=0 op=bindpath path=/n/x was=none now=ro
#		reachable=yes by=user
# was and now are the grant before and after (none, ro or rw, as
# /tool/paths gives it; off or on for a tool), and reachable is whether
# the path is in the name space a tool call gets once the change is made,
# found by making that name space (nsaudit's GRANT_NOT_EFFECTIVE asks the
# same of a live server).  Where the install requires auditing a change
# that cannot be recorded is refused; with no audit sink there is no
# record and nothing waits.
#
# One change at a time, in the order written: each is recorded in a proc
# of its own, while the server goes on answering, against grants that
# only the changes before it have changed.
#
Change: adt {
	data:	string;		# as written
	who:	string;
	cr:	ref Callreply;
	op:	string;
	what:	string;		# the path or tool
	ti:	ref ToolInfo;	# add
	bound:	list of ref BoundPath;	# the bound paths once it is made
	perm:	string;		# paths
};
changes: list of ref Change;	# waiting (serve loop only)
changing: ref Change;		# being recorded
changedc: chan of string;	# recorded, or why it is refused

CHECKMS: con 5000;	# a path on a machine that does not answer

isgrantchange(data: string): int
{
	ops := array[] of {"add ", "remove ", "bindpath ", "unbindpath ",
		"setperm ", "budget-add ", "budget-remove ", "unlend "};
	for(i := 0; i < len ops; i++)
		if(len data > len ops[i] && data[0:len ops[i]] == ops[i])
			return 1;
	return 0;
}

appendchange(l: list of ref Change, c: ref Change): list of ref Change
{
	if(l == nil)
		return c :: nil;
	return hd l :: appendchange(tl l, c);
}

nextchange(srv: ref Styxserver)
{
	while(changing == nil && changes != nil) {
		ch := hd changes;
		changes = tl changes;
		if((e := parsechange(ch)) != nil) {
			if(callend(ch.cr))
				srv.reply(ref Rmsg.Error(ch.cr.tag, e));
			continue;
		}
		changing = ch;
		required := sys->stat(Audit->ONFILE).t0 >= 0;
		if(sys->stat(Audit->LOGFILE).t0 >= 0)
			spawn recordchange(ch, required);
		else if(required)
			endchange(srv, unrecorded(sys->sprint("%r"), required));
		else
			endchange(srv, nil);
	}
}

# Check a change against the grants in force; nothing is changed.
parsechange(ch: ref Change): string
{
	for(i := 0; ch.data[i] != ' '; i++)
		;
	ch.op = ch.data[0:i];
	rest := ch.data[i+1:];
	case ch.op {
	"add" =>
		err: string;
		(ch.ti, err) = addable(rest);
		if(err != nil)
			return err;
		ch.what = ch.ti.name;
	"remove" or "budget-remove" =>
		# in lower case, as they are kept: "Exec" matched nothing, and
		# the revocation was reported done
		ch.what = str->tolower(rest);
	"budget-add" =>
		ch.what = str->tolower(rest);
		if(!toolavailable(ch.what))
			return "unknown budget tool: " + ch.what;
	"bindpath" or "unbindpath" or "setperm" =>
		# "bindpath <path> [ro|rw]" — default perm is "rw"
		ch.what = rest;
		if(ch.op != "unbindpath")
			(ch.what, ch.perm) = splitpathperm(rest);
		if((perr := validatepath(ch.what)) != nil)
			return "invalid path: " + perr;
		if(ch.op == "bindpath") {
			if(!bindpathallowed(ch.what))
				return "privileged path not bindable: " + ch.what;
			if(ch.what == "/tmp/veltro/scratch")
				return "activity scratch is an implicit cow capability";
		}
		if(ch.op == "setperm" && findboundpath(ch.what) == nil)
			return "path not bound: " + ch.what;
		ch.bound = changebound(ch.what, ch.perm);
	"unlend" =>
		ch.what = rest;
		if(lentid(rest) == 0)
			return "not lent: " + rest;
	}
	return nil;
}

# The bound paths with path's permission perm, or without it (nil).  A
# list of its own: the one in force is being read by calls.
changebound(path, perm: string): list of ref BoundPath
{
	nl: list of ref BoundPath;
	found := 0;
	for(l := boundpaths; l != nil; l = tl l)
		if((hd l).path != path)
			nl = hd l :: nl;
		else if(perm != nil) {
			nl = ref BoundPath(path, perm) :: nl;
			found = 1;
		}
	r: list of ref BoundPath;
	for(; nl != nil; nl = tl nl)
		r = hd nl :: r;
	if(perm != nil && !found)
		r = ref BoundPath(path, perm) :: r;
	return r;
}

# Make the change that has been recorded, or refuse it.
endchange(srv: ref Styxserver, err: string)
{
	ch := changing;
	changing = nil;
	if(err != nil) {
		if(callend(ch.cr))
			srv.reply(ref Rmsg.Error(ch.cr.tag, err));
		return;
	}
	list0 := "paths";
	case ch.op {
	"add" =>
		ctladd(ch.ti);
		list0 = "tools";
	"remove" =>
		ctlremove(ch.what);
		list0 = "tools";
	"budget-add" =>
		if(!strlist_contains(budget, ch.what))
			budget = ch.what :: budget;
		list0 = "budget";
	"budget-remove" =>
		nbl: list of string;
		for(bl := budget; bl != nil; bl = tl bl)
			if(hd bl != ch.what)
				nbl = hd bl :: nbl;
		budget = nbl;
		list0 = "budget";
	"unlend" =>
		unlend(ch.what);	# (if it went meanwhile, it is as asked)
		list0 = "agents";
	* =>
		boundpaths = ch.bound;
	}
	# made though its writer has gone: it is recorded
	if(callend(ch.cr))
		srv.reply(ref Rmsg.Write(ch.cr.tag, ch.cr.count));
	postevent(srv, list0);
}

recordchange(ch: ref Change, required: int)
{
	audit := load Audit Audit->PATH;
	if(audit == nil) {
		changedc <-= unrecorded(sys->sprint("cannot load %s: %r", Audit->PATH), required);
		return;
	}
	audit->init();
	msg: string;
	case ch.op {
	"add" or "remove" =>
		msg = sys->sprint("tool=%s was=%s now=%s", audit->value(ch.what),
			onoff(findtool(ch.what) != nil), onoff(ch.op == "add"));
	"budget-add" or "budget-remove" =>
		msg = sys->sprint("tool=%s was=%s now=%s", audit->value(ch.what),
			onoff(strlist_contains(budget, ch.what)), onoff(ch.op == "budget-add"));
	"unlend" =>
		msg = lendmsg(audit, ch.what, lentid(ch.what), 0);
	* =>
		msg = sys->sprint("path=%s was=%s now=%s reachable=%s", audit->value(ch.what),
			grantedas(ch.what, boundpaths), grantedas(ch.what, ch.bound), reachable(ch));
	}
	changedc <-= sealgrant(audit, ch.op, msg, ch.who, required);
}

sealgrant(audit: Audit, op, msg, who: string, required: int): string
{
	msg = sys->sprint("tools=%s activity=%d op=%s %s by=%s", audit->value(mountpt_g),
		activityid, op, msg, audit->value(who));
	if(audit->log("tools9p", "grant", msg) != 0)
		return unrecorded(sys->sprint("%r"), required);
	return nil;
}

unrecorded(why: string, required: int): string
{
	sys->fprint(stderr, "tools9p: grant change not recorded: %s\n", why);
	if(required)
		return "grant change refused: required audit record not written: " + why;
	return nil;
}

onoff(on: int): string
{
	if(on)
		return "on";
	return "off";
}

# A path's permission with these bound paths, as /tool/paths has it.
grantedas(path: string, bound: list of ref BoundPath): string
{
	for(; bound != nil; bound = tl bound)
		if((hd bound).path == path)
			return effectiveperm(path, (hd bound).perm);
	return "none";
}

# Whether the change's path is in the name space a call gets with it made:
# yes, no, or unknown when that cannot be found out in time.
reachable(ch: ref Change): string
{
	pidc := chan[1] of int;
	c := chan[2] of string;
	spawn checkpath(ch.what, ch.bound, pidc, c);
	pid := <-pidc;
	tpidc := chan of int;
	spawn checktimer(tpidc, c);
	tpid := <-tpidc;
	r := <-c;
	if(r == "unknown")
		killproc(pid, "killgrp");
	else
		killproc(tpid, "kill");
	cleanupchan <-= ref Reclaim(pid, 0, nil);
	return r;
}

checktimer(pidc: chan of int, c: chan of string)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(CHECKMS);
	c <-= "unknown";
}

checkpath(path: string, bound: list of ref BoundPath, pidc: chan of int, c: chan of string)
{
	pidc <-= sys->pctl(Sys->NEWPGRP, nil);
	<-manifestgate;
	manifestgate <-= 1;
	err: string;
	if(sys->pctl(Sys->FORKNS, nil) < 0)
		err = sys->sprint("cannot fork the name space: %r");
	if(err == nil)
		err = isolateenv();
	if(err == nil && sys->pctl(Sys->NODEVS, nil) < 0)
		err = sys->sprint("cannot disable device attachment: %r");
	if(err == nil && mountpt_g != "/tool" && sys->bind(mountpt_g, "/tool", Sys->MREPL) < 0)
		err = sys->sprint("cannot bind %s: %r", mountpt_g);
	if(err == nil)
		err = restrictwith(NSVIEWTOOL, bound);
	if(err != nil)		# no call would run
		sys->fprint(stderr, "tools9p: %s: %s\n", path, err);
	if(err == nil && sys->stat(path).t0 >= 0)
		c <-= "yes";
	else
		c <-= "no";
}

killproc(pid: int, how: string)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "%s", how);
}

#
# event: one word a line, 'tools', 'paths' or 'budget', when that list
# changes through ctl.  Each open fid has its own queue, so a reader
# misses nothing between its reads; a read with nothing queued waits.
#
Evfid: adt {
	fid:	int;
	q:	list of string;		# words not yet read, oldest first
	rd:	ref Tmsg.Read;		# the read waiting, if any
};
evfids: list of ref Evfid;

findevfid(fid: int): ref Evfid
{
	for(l := evfids; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	return nil;
}

evread(srv: ref Styxserver, m: ref Tmsg.Read)
{
	e := findevfid(m.fid);
	if(e == nil) {
		srv.reply(ref Rmsg.Error(m.tag, "event not open"));
		return;
	}
	if(e.q == nil) {
		e.rd = m;
		return;
	}
	evreply(srv, e, m);
}

evreply(srv: ref Styxserver, e: ref Evfid, m: ref Tmsg.Read)
{
	s := "";
	for(l := e.q; l != nil; l = tl l)
		s += hd l + "\n";
	e.q = nil;
	b := array of byte s;
	if(len b > m.count)
		b = b[0:m.count];
	srv.reply(ref Rmsg.Read(m.tag, b));
}

postevent(srv: ref Styxserver, w: string)
{
	for(l := evfids; l != nil; l = tl l) {
		e := hd l;
		if(!strlist_contains(e.q, w))
			e.q = appendstr(e.q, w);
		if(e.rd != nil) {
			m := e.rd;
			e.rd = nil;
			evreply(srv, e, m);
		}
	}
}

appendstr(l: list of string, s: string): list of string
{
	if(l == nil)
		return s :: nil;
	return hd l :: appendstr(tl l, s);
}

evclunk(fid: int)
{
	nl: list of ref Evfid;
	for(l := evfids; l != nil; l = tl l)
		if((hd l).fid != fid)
			nl = hd l :: nl;
	evfids = nl;
}

evflush(tag: int)
{
	for(l := evfids; l != nil; l = tl l)
		if((hd l).rd != nil && (hd l).rd.tag == tag)
			(hd l).rd = nil;
}

#
# ns: the name space a tool call gets, as ns(1) prints it.  It is made
# as a call's is (asyncexec), by applynsrestriction, for read: a tool
# that adds no paths of its own, so what is in it is the grants every
# call has.  (exec is not given services granted to be read; a few tools add their
# own, as charon adds /mnt/charon.)  The call then leaves the name space
# its view was made in for one holding the view alone, whose table is
# empty (nsconstruct's builtns): what is read is the one it was made
# in, kept by a proc that shares it.  The procs are gone after the read.
#
NSVIEWTOOL: con "read";

nsview(srv: ref Styxserver, m: ref Tmsg.Read, c: ref Fid)
{
	<-manifestgate;
	manifestgate <-= 1;
	# A fork that fails leaves this proc in the server's own name space:
	# nothing more is done in it (NODEVS and the restriction would have
	# been the server's from then on).
	mypid := sys->pctl(Sys->FORKNS, nil);
	if(mypid < 0) {
		srv.reply(ref Rmsg.Error(m.tag, sys->sprint("cannot fork the name space: %r")));
		return;
	}
	err := isolateenv();
	if(err == nil && sys->pctl(Sys->NODEVS, nil) < 0)
		err = sys->sprint("cannot disable device attachment: %r");
	if(err == nil && mountpt_g != "/tool" && sys->bind(mountpt_g, "/tool", Sys->MREPL) < 0)
		err = sys->sprint("cannot bind %s: %r", mountpt_g);
	keep := chan of int;
	spawn keepns(keep);
	nsfd := sys->open(sys->sprint("/prog/%d/ns", <-keep), Sys->OREAD);
	if(err == nil && nsfd == nil)
		err = sys->sprint("cannot open the name space: %r");
	if(err == nil)
		err = applynsrestriction(NSVIEWTOOL);
	ns := "";
	if(err == nil) {
		buf := array[Sys->ATOMICIO] of byte;
		part := 0;	# bytes of a character that a read's end cut
		n: int;
		while((n = sys->read(nsfd, buf[part:], len buf - part)) > 0) {
			whole := sys->utfbytes(buf, part + n);
			ns += string buf[0:whole];
			buf[0:] = buf[whole:part + n];
			part += n - whole;
		}
		if(n < 0)
			err = sys->sprint("cannot read the name space: %r");
	}
	nsfd = nil;
	keep <-= 1;
	if(err != nil)
		srv.reply(ref Rmsg.Error(m.tag, err));
	else {
		c.data = array of byte ns;
		srv.reply(styxservers->readbytes(m, c.data));
	}
	cleanupchan <-= ref Reclaim(mypid, 0, nil);
}

# Shares its spawner's name space until told to go.
keepns(c: chan of int)
{
	c <-= sys->pctl(0, nil);
	<-c;
}

#
# view: the name space a tool call gets, served.  Opening it makes that
# name space as nsview does, in a proc of its own, and exports its root
# over a pipe; what is written to the file is 9P to that export and what
# is read is its replies, so
#	mount /mnt/toolctl/view /n/agent
# shows the agent's world as it is.  It is read-only: a message that
# would change a file (create, remove, wstat, write, an open for
# writing) is answered here, with an error, and not passed on.  The
# proc, and the name space, go with the fid.
#
View: adt {
	fid:	int;
	wc:	chan of array of byte;	# 9P from the client
	rc:	chan of ref Tmsg.Read;	# the client's read for replies
	fc:	chan of int;		# a flushed tag
	done:	chan of int;		# the fid clunked
};
views: list of ref View;

findview(fid: int): ref View
{
	for(l := views; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	return nil;
}

viewclunk(fid: int)
{
	nl: list of ref View;
	for(l := views; l != nil; l = tl l)
		if((hd l).fid == fid)
			(hd l).done <-= 1;
		else
			nl = hd l :: nl;
	views = nl;
}

viewproc(srv: ref Styxserver, v: ref View)
{
	<-manifestgate;
	manifestgate <-= 1;
	sys->pctl(Sys->NEWPGRP, nil);
	mypid := sys->pctl(Sys->FORKNS, nil);
	err: string;
	if(mypid < 0)
		err = sys->sprint("cannot fork the name space: %r");
	if(err == nil)
		err = isolateenv();
	if(err == nil && sys->pctl(Sys->NODEVS, nil) < 0)
		err = sys->sprint("cannot disable device attachment: %r");
	if(err == nil && mountpt_g != "/tool" && sys->bind(mountpt_g, "/tool", Sys->MREPL) < 0)
		err = sys->sprint("cannot bind %s: %r", mountpt_g);
	if(err == nil)
		err = applynsrestriction(NSVIEWTOOL);
	fds := array[2] of ref Sys->FD;
	if(err == nil && sys->pipe(fds) < 0)
		err = sys->sprint("pipe: %r");
	if(err == nil && sys->export(fds[0], "/", Sys->EXPASYNC) < 0)
		err = sys->sprint("export: %r");
	inq := chan of array of byte;
	if(err == nil) {
		fds[0] = nil;
		spawn viewpipe(fds[1], inq);
	}

	out: array of byte;	# whole replies not yet read
	cin: array of byte;	# a message from the client not yet whole
	xin: array of byte;	# a reply from the export not yet whole
	rd: ref Tmsg.Read;
	removes: list of (int, string);	# refused removes the export is clunking: tag, refusal
	dead := err != nil;
Loop:
	for(;;) {
		alt {
		b := <-v.wc =>
			if(dead)
				break;
			# A message is at most DEFMSIZE bytes: more than that with
			# none whole in it is not 9P, and was kept without bound.
			if(len cin + len b > 2*Styx->DEFMSIZE) {
				dead = 1;
				cin = nil;
				if(err == nil)
					err = "view: not a 9P message";
				break;
			}
			cin = catbytes(cin, b);
			while(len cin > 0) {
				(n, t) := Tmsg.unpack(cin);
				if(n <= 0)
					break;
				if(t != nil && (e := viewrefuse(t)) != nil) {
					pick m := t {
					Remove =>
						# A remove clunks its fid even when it fails
						# (remove(5)), so the export must let the fid
						# go as well: refused here and never passed on,
						# the export kept it, and the client's next use
						# of that number was "fid in use". It is passed
						# on as a clunk, whose reply goes back as this
						# refusal.
						c := (ref Tmsg.Clunk(m.tag, m.fid)).pack();
						if(sys->write(fds[1], c, len c) != len c) {
							dead = 1;
							if(err == nil)
								err = sys->sprint("export: %r");
						} else
							removes = (m.tag, e) :: removes;
					* =>
						out = catbytes(out, (ref Rmsg.Error(t.tag, e)).pack());
					}
				} else if(sys->write(fds[1], cin[0:n], n) != n) {
					dead = 1;
					if(err == nil)
						err = sys->sprint("export: %r");
				}
				cin = cin[n:];
			}
		m := <-v.rc =>
			rd = m;
		b := <-inq =>
			if(b == nil)
				dead = 1;
			else {
				# only whole replies join out, so one made here
				# never lands inside one of the export's
				xin = catbytes(xin, b);
				while(len xin >= 4 && (n := msgsize(xin)) <= len xin) {
					if(n < 7) {	# not 9P: give up on it
						dead = 1;
						break;
					}
					reply := xin[0:n];
					if(removes != nil) {
						(nil, r) := Rmsg.unpack(reply);
						if(r != nil) {
							e: string;
							(removes, e) = takeremove(removes, r.tag);
							if(e != nil)
								reply = (ref Rmsg.Error(r.tag, e)).pack();
						}
					}
					out = catbytes(out, reply);
					xin = xin[n:];
				}
			}
		tag := <-v.fc =>
			if(rd != nil && rd.tag == tag)
				rd = nil;
		<-v.done =>
			break Loop;
		}
		if(rd != nil && len out > 0) {
			n := len out;
			if(n > rd.count)
				n = rd.count;
			srv.reply(ref Rmsg.Read(rd.tag, out[0:n]));
			out = out[n:];
			rd = nil;
		} else if(rd != nil && dead) {
			if(err != nil)
				srv.reply(ref Rmsg.Error(rd.tag, err));
			else
				srv.reply(ref Rmsg.Read(rd.tag, nil));
			rd = nil;
		}
	}
	if(mypid < 0)
		return;
	cleanupchan <-= ref Reclaim(mypid, 0, nil);
	# the pipe's reader and this proc: the export hangs up when they go
	fd := sys->open(sys->sprint("/prog/%d/ctl", mypid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

# The refusal a refused remove's reply carries, if tag is one, and the list without it.
takeremove(l: list of (int, string), tag: int): (list of (int, string), string)
{
	r: list of (int, string);
	e: string;
	for(; l != nil; l = tl l) {
		(t, s) := hd l;
		if(t == tag && e == nil)
			e = s;
		else
			r = hd l :: r;
	}
	return (r, e);
}

viewpipe(fd: ref Sys->FD, inq: chan of array of byte)
{
	buf := array[Styx->DEFMSIZE] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		inq <-= buf[0:n];
	inq <-= nil;
}

# Why a message for the read-only view is refused, or nil to pass it on.
viewrefuse(t: ref Tmsg): string
{
	ro := "the agent's name space is read-only here";
	pick m := t {
	Create =>
		return ro;
	Remove =>
		return ro;
	Wstat =>
		return ro;
	Write =>
		return ro;
	Open =>
		# OREAD, or 3 (exec); not OWRITE, ORDWR, OTRUNC or ORCLOSE
		if((m.mode & 3) == Sys->OWRITE || (m.mode & 3) == Sys->ORDWR || (m.mode & (Sys->OTRUNC|Sys->ORCLOSE)))
			return ro;
	}
	return nil;
}

# the size a 9P message says it is, from its first four bytes
msgsize(b: array of byte): int
{
	return int b[0] | int b[1]<<8 | int b[2]<<16 | int b[3]<<24;
}

catbytes(a, b: array of byte): array of byte
{
	if(len a == 0)
		return b;
	c := array[len a + len b] of byte;
	c[0:] = a;
	c[len a:] = b;
	return c;
}

dir(qid: Sys->Qid, name: string, length: big, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = qid;
	if(qid.qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.length = length;
	return d;
}

dirgen(p: big): (ref Sys->Dir, string)
{
	qtype := TYPE(p);

	case qtype {
	Qroot =>
		if(sessionkey(p) != 0)
			return (dir(Qid(p, vers, Sys->QTDIR), string (sessionkey(p)-1), big 0, 8r555), nil);
		return (dir(Qid(p, vers, Sys->QTDIR), "/", big 0, 8r755), nil);

	Qsessions =>
		return (dir(Qid(p, vers, Sys->QTDIR), ".s", big 0, 8r555), nil);

	Qstore =>
		return (dir(Qid(p, vers, Sys->QTFILE), "store", big 0, 8r444), nil);

	Qsessnew =>
		return (dir(Qid(p, vers, Sys->QTFILE), "new", big 0, 8r444), nil);

	Qtools =>
		return (dir(Qid(p, vers, Sys->QTFILE), "tools", big 0, 8r444), nil);

	Qgrantable =>
		return (dir(Qid(p, vers, Sys->QTFILE), "grantable", big 0, 8r444), nil);

	Qhelp =>
		return (dir(Qid(p, vers, Sys->QTFILE), "help", big 0, 8r644), nil);

	Qregistry =>
		return (dir(Qid(p, vers, Sys->QTFILE), "_registry", big 0, 8r444), nil);

	Qctl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);

	Qpaths =>
		return (dir(Qid(p, vers, Sys->QTFILE), "paths", big 0, 8r444), nil);

	Qbudget =>
		return (dir(Qid(p, vers, Sys->QTFILE), "budget", big 0, 8r444), nil);

	Qactivity =>
		return (dir(Qid(p, vers, Sys->QTFILE), "activity", big 0, 8r444), nil);

	Qprovision =>
		return (dir(Qid(p, vers, Sys->QTFILE), "provision", big 0, 8r644), nil);

	Qmeta =>
		return (dir(Qid(p, vers, Sys->QTDIR), "meta", big 0, 8r555), nil);
	Qmetarole =>
		return (dir(Qid(p, vers, Sys->QTFILE), "role", big 0, 8r444), nil);
	Qmetaxenith =>
		return (dir(Qid(p, vers, Sys->QTFILE), "xenith", big 0, 8r444), nil);
	Qmetaactid =>
		return (dir(Qid(p, vers, Sys->QTFILE), "actid", big 0, 8r444), nil);
	Qmetanodevs =>
		return (dir(Qid(p, vers, Sys->QTFILE), "nodevs", big 0, 8r444), nil);
	Qmetaaudit =>
		return (dir(Qid(p, vers, Sys->QTFILE), "audit", big 0, 8r444), nil);

	Qns =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ns", big 0, 8r444), nil);

	Qevent =>
		return (dir(Qid(p, vers, Sys->QTFILE), "event", big 0, 8r444), nil);

	Qview =>
		return (dir(Qid(p, vers, Sys->QTFILE), "view", big 0, 8r644), nil);

	Qagent =>
		return (dir(Qid(p, vers, Sys->QTDIR), "agents", big 0, 8r755), nil);
	Qagentnew =>
		return (dir(Qid(p, vers, Sys->QTFILE), "new", big 0, 8r644), nil);
	Qagentctl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);
	Qagentlimits =>
		return (dir(Qid(p, vers, Sys->QTFILE), "limits", big 0, 8r444), nil);
	Qtree =>
		return (dir(Qid(p, vers, Sys->QTFILE), "tree", big 0, 8r600), nil);
	Qagentk =>
		# the qid has the id's low 16 bits: the session's are above
		for(cl := mychildren(sessionkey(p)); cl != nil; cl = tl cl)
			if(((hd cl).id & 16rFFFF) == (int (p >> 16) & 16rFFFF))
				break;
		if(cl == nil)
			return (nil, Enotfound);
		return (dir(Qid(p, vers, Sys->QTDIR), string (hd cl).id, big 0, 8r755), nil);
	}

	# Check if it's a tool directory or subfile
	if(qtype >= Qtoolbase) {
		suboff := toolqtype(qtype).t1;
		ti := findtoolbyqid(qtype);
		if(ti != nil) {
			case suboff {
			Qtool_dir =>
				return (dir(Qid(p, vers, Sys->QTDIR), ti.name, big 0, 8r755), nil);
			Qtool_ctl =>
				return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);
			Qtool_doc =>
				return (dir(Qid(p, vers, Sys->QTFILE), "doc", big 0, 8r444), nil);
			Qtool_schema =>
				return (dir(Qid(p, vers, Sys->QTFILE), "schema", big 0, 8r444), nil);
			Qtool_run =>
				return (dir(Qid(p, vers, Sys->QTFILE), "run", big 0, 8r644), nil);
			}
		}
	}

	return (nil, Enotfound);
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);

		Walk =>
			qtype := TYPE(n.path);
			# A session's view (.s/N): the same tree with N in the
			# high bits of every qid path walked from it, which a call
			# made on it carries to its name space (sessionkey).
			key := n.path & ~big 16rFFFF;
			# an agent's directory has the agent below them (Qagentk)
			sess := n.path & ~big 16rFFFFFFFF;

			if(qtype == Qroot && key != big 0 &&
			   (n.name == "ctl" || n.name == "ns" || n.name == "event" || n.name == "view" || n.name == "tree")) {
				# the control tree's, not a session's
				n.reply <-= (nil, Enotfound);
			} else if(qtype == Qsessions) {
				if(n.name == "..") {
					n.path = big Qroot;
					n.reply <-= dirgen(n.path);
					continue;
				}
				if(n.name == "new") {
					n.path = big Qsessnew;
					n.reply <-= dirgen(n.path);
					continue;
				}
				(k, rest) := str->toint(n.name, 10);
				if(rest != "" || k < 0 || (n.name[0] == '0' && n.name != "0") || len n.name > 9) {
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.path = big Qroot | (big (k+1) << 32);
				n.reply <-= dirgen(n.path);
			} else if(qtype == Qroot) {
				case n.name {
				".." =>
					;  # stay at root
				"tools" =>
					n.path = big Qtools;
				"grantable" =>
					n.path = big Qgrantable;
				"help" =>
					n.path = big Qhelp;
				"_registry" =>
					n.path = big Qregistry;
				"ctl" =>
					n.path = big Qctl;
				"paths" =>
					n.path = big Qpaths;
				"budget" =>
					n.path = big Qbudget;
				"activity" =>
					n.path = big Qactivity;
				"store" =>
					n.path = big Qstore;
				".s" =>
					# one level: no session's view holds another's
					if(key != big 0) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = big Qsessions;
				"meta" =>
					n.path = big Qmeta;
				"ns" =>
					n.path = big Qns;
				"event" =>
					n.path = big Qevent;
				"view" =>
					n.path = big Qview;
				"agents" =>
					n.path = big Qagent;
				"tree" =>
					n.path = big Qtree;
				"provision" =>
					if(findtool("task") == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = big Qprovision;
				* =>
					# Check if it's a registered tool name
					ti := findtool(n.name);
					if(ti == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = big ti.qid;  # tool directory qid
				}
				n.reply <-= dirgen(n.path | key);
			} else if(qtype == Qmeta) {
				# Walk within the meta directory.
				case n.name {
				".." =>
					n.path = big Qroot;
				"role" =>
					n.path = big Qmetarole;
				"xenith" =>
					n.path = big Qmetaxenith;
				"actid" =>
					n.path = big Qmetaactid;
				"nodevs" =>
					n.path = big Qmetanodevs;
				"audit" =>
					n.path = big Qmetaaudit;
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path | sess);
			} else if(qtype == Qagent) {
				case n.name {
				".." =>
					n.path = big Qroot;
				"new" =>
					n.path = big Qagentnew;
				"ctl" =>
					n.path = big Qagentctl;
				"limits" =>
					n.path = big Qagentlimits;
				* =>
					id := limitnum(n.name);
					if(id <= 0 || findchild(id, sessionkey(sess)) == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = (big (id & 16rFFFF) << 16) | big Qagentk;
				}
				n.reply <-= dirgen(n.path | sess);
			} else if(qtype == Qagentk) {
				if(n.name != "..") {
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.path = big Qagent;
				n.reply <-= dirgen(n.path | sess);
			} else if(qtype >= Qtoolbase) {
				# Walk within a tool directory
				suboff := toolqtype(qtype).t1;
				if(suboff != Qtool_dir) {
					n.reply <-= (nil, "not a directory");
					continue;
				}
				case n.name {
				".." =>
					n.path = big Qroot;
				"ctl" =>
					n.path = big(qtype + Qtool_ctl);
				"doc" =>
					n.path = big(qtype + Qtool_doc);
				"schema" =>
					n.path = big(qtype + Qtool_schema);
				"run" =>
					n.path = big(qtype + Qtool_run);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path | key);
			} else {
				n.reply <-= (nil, "not a directory");
			}

		Readdir =>
			qtype := TYPE(m.path);

			case qtype {
			Qsessions =>
				# new; the views are walked by number, not listed
				if(n.offset == 0 && n.count > 0)
					n.reply <-= dirgen(big Qsessnew);
				n.reply <-= (nil, nil);

			Qroot =>
				# Root contains the audit/control scalars, optional provision,
				# and the active tool directories.
				i := n.offset;
				count := n.count;

				# Entry 0: tools
				if(i == 0 && count > 0) {
					n.reply <-= dirgen(big Qtools);
					count--;
					i++;
				}

				# Entry 1: help
				if(i <= 1 && count > 0) {
					n.reply <-= dirgen(big Qhelp);
					count--;
					i++;
				}

				# Entry 2: _registry
				if(i <= 2 && count > 0) {
					n.reply <-= dirgen(big Qregistry);
					count--;
					i++;
				}

				# Entry 3: ctl
				if(i <= 3 && count > 0) {
					if(sessionkey(m.path) == 0) {
						n.reply <-= dirgen(big Qctl);
						count--;
					}
					i++;
				}

				# Entry 4: paths
				if(i <= 4 && count > 0) {
					n.reply <-= dirgen(big Qpaths);
					count--;
					i++;
				}

				# Entry 5: budget
				if(i <= 5 && count > 0) {
					n.reply <-= dirgen(big Qbudget);
					count--;
					i++;
				}

				# Entry 6: activity
				if(i <= 6 && count > 0) {
					n.reply <-= dirgen(big Qactivity);
					count--;
					i++;
				}

				# Entry 7: meta (always present)
				if(i <= 7 && count > 0) {
					n.reply <-= dirgen(big Qmeta);
					count--;
					i++;
				}

				# Entry 8: grantable delegation catalogue
				if(i <= 8 && count > 0) {
					n.reply <-= dirgen(big Qgrantable);
					count--;
					i++;
				}

				# Entries 9 and 10: the name space a tool call gets, and
				# changes to the lists (#1020)
				if(i <= 9 && count > 0) {
					if(sessionkey(m.path) == 0) {
						n.reply <-= dirgen(big Qns);
						count--;
					}
					i++;
				}
				if(i <= 10 && count > 0) {
					if(sessionkey(m.path) == 0) {
						n.reply <-= dirgen(big Qevent);
						count--;
					}
					i++;
				}
				if(i <= 11 && count > 0) {
					if(sessionkey(m.path) == 0) {
						n.reply <-= dirgen(big Qview);
						count--;
					}
					i++;
				}

				if(i <= 12 && count > 0) {
					n.reply <-= dirgen(big Qstore);
					count--;
					i++;
				}

				if(i <= 13 && count > 0) {
					n.reply <-= dirgen(big Qagent);
					count--;
					i++;
				}
				if(i <= 14 && count > 0) {
					if(sessionkey(m.path) == 0) {
						n.reply <-= dirgen(big Qtree);
						count--;
					}
					i++;
				}
				if(findtool("task") != nil && i <= 15 && count > 0) {
					n.reply <-= dirgen(big Qprovision);
					count--;
					i++;
				}

				# Remaining entries: registered tool directories
				baseoff := 15;
				if(findtool("task") != nil)
					baseoff = 16;
				idx := 0;
				for(t := tools; t != nil && count > 0; t = tl t) {
					ti := hd t;
					if(i <= baseoff + idx) {
						n.reply <-= dirgen(big ti.qid);
						count--;
					}
					idx++;
				}

				n.reply <-= (nil, nil);

			Qagent =>
				# new, ctl, limits, then a directory for each child
				i := n.offset;
				count := n.count;
				fx := array[] of {Qagentnew, Qagentctl, Qagentlimits};
				for(k := 0; k < len fx && count > 0; k++)
					if(i <= k) {
						n.reply <-= dirgen(big fx[k]);
						count--;
						i++;
					}
				idx := len fx;
				for(cl := mychildren(sessionkey(m.path)); cl != nil && count > 0; cl = tl cl) {
					if(i <= idx) {
						n.reply <-= dirgen((big ((hd cl).id & 16rFFFF) << 16) | big Qagentk);
						count--;
						i++;
					}
					idx++;
				}
				n.reply <-= (nil, nil);

			Qagentk =>
				n.reply <-= (nil, nil);

			Qmeta =>
				# meta directory: role, xenith, actid, nodevs
				i := n.offset;
				count := n.count;
				if(i == 0 && count > 0) {
					n.reply <-= dirgen(big Qmetarole);
					count--;
					i++;
				}
				if(i <= 1 && count > 0) {
					n.reply <-= dirgen(big Qmetaxenith);
					count--;
					i++;
				}
				if(i <= 2 && count > 0) {
					n.reply <-= dirgen(big Qmetaactid);
					count--;
					i++;
				}
				if(i <= 3 && count > 0) {
					n.reply <-= dirgen(big Qmetanodevs);
					count--;
					i++;
				}
				if(i <= 4 && count > 0) {
					n.reply <-= dirgen(big Qmetaaudit);
					count--;
				}
				n.reply <-= (nil, nil);

			* =>
				if(qtype >= Qtoolbase) {
					suboff := toolqtype(qtype).t1;
					if(suboff != Qtool_dir) {
						n.reply <-= (nil, "not a directory");
					} else {
						# Tool directory: list ctl, doc, schema and run subfiles
						i := n.offset;
						count := n.count;
						if(i == 0 && count > 0) {
							n.reply <-= dirgen(big(qtype + Qtool_ctl));
							count--;
							i++;
						}
						if(i <= 1 && count > 0) {
							n.reply <-= dirgen(big(qtype + Qtool_doc));
							count--;
							i++;
						}
						if(i <= 2 && count > 0) {
							n.reply <-= dirgen(big(qtype + Qtool_schema));
							count--;
							i++;
						}
						if(i <= 3 && count > 0) {
							n.reply <-= dirgen(big(qtype + Qtool_run));
							count--;
						}
						n.reply <-= (nil, nil);
					}
				} else {
					n.reply <-= (nil, "not a directory");
				}
			}
		}
	}
}

# Extract type from path
TYPE(path: big): int
{
	return int path & 16rFFFF;
}

# The session a qid path was walked through (.s/N), as N+1, or 0 for
# the server's own root.
sessionkey(path: big): int
{
	return int (path >> 32);
}

# Session views are numbered here, for every harness on this server:
# each harness numbers its own sessions from 0, and two of them (a
# veltro command and Xenith's Agent window) would have shared a view.
# A number's stores are emptied as it is given (/tmp outlives a boot).
nextsession := 0;

newsession(): int
{
	n := nextsession++;
	removestores(storekey(n+1));
	return n;
}

# Whose state a call keeps (/tool/store): the activity's, or a session's
# of it.  The stores (todo/<key>, memory/<key>, plans/a<key>) are named
# by it; how each keeps its state is its own.
storekey(session: int): string
{
	if(session == 0)
		return string activityid;
	return sys->sprint("%d.%d", activityid, session-1);
}

# Decompose a tool-range qid into (tool_base_qid, subfile_offset)
# Returns (-1, -1) if qid is not in the tool range
toolqtype(qid: int): (int, int)
{
	if(qid < Qtoolbase)
		return (-1, -1);
	off := qid - Qtoolbase;
	return (Qtoolbase + (off / TOOL_STRIDE) * TOOL_STRIDE, off % TOOL_STRIDE);
}
