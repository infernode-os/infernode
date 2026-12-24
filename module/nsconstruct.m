#
# nsconstruct.m - Namespace construction for Veltro agents (v3)
#
# Security Model (v3): a view built by bind-replace, then a name space of
# it alone, as user none
#   Fork parent namespace, then restrict directories via bind-replace (MREPL).
#   restrictdir() replaces a directory's contents with only allowed items.
#   This is an allowlist operation — anything not explicitly placed is invisible.
#   A view so made hides what is under it, and an unmount would show it,
#   so the caller is not left in it: the view's root is exported, and the
#   caller takes a new name space (NEWNS) whose root is that export and
#   whose mount table is empty.  That is what a confined process reaches.
#   What it may do to it is decided by who it is: restrictns and its kin
#   leave their caller as none, so the owner's files are read and no
#   more, and what is written is what a file server gives
#   (appl/veltro/SECURITY.md).
#
# Capability attenuation is natural: children start from an
# already-restricted view and can only narrow further.
#
# Bind shadows are physical directories and are reclaimed by the trusted
# tools9p cleanup loop.
#

NsConstruct: module {
	PATH: con "/dis/veltro/nsconstruct.dis";

	# LLM configuration for a child agent
	LLMConfig: adt {
		model:       string;   # Model name (e.g., "haiku", "sonnet", "opus")
		temperature: real;     # 0.0 - 2.0
		system:      string;   # System prompt (parent-controlled)
		thinking:    int;      # Thinking tokens: 0=off, -1=max, >0=budget
	};

	# MCP provider configuration (for mc9p integration)
	MCProvider: adt {
		name:     string;          # Provider name ("http", "fs", "search")
		# NOT ENFORCED: restrictns reads only whether mcproviders is
		# non-empty (and then grants all of /mnt/mcp).  Grant a path,
		# /mnt/mcp/<server>, to narrow to one provider.
		domains:  list of string;  # Domains to grant within provider
		netgrant: int;             # 1 = provider has /net access
	};

	# Capabilities to grant to an agent
	Capabilities: adt {
		tools:       list of string;       # Tool names to include ("read", "list")
		paths:       list of string;       # File paths to expose; prefix-routed:
		                                   #   /dis/wm  → expose /dis/wm/ to agent
		                                   #   /n/local/Users/pdfinn/tmp → expose that host path
		shellcmds:   list of string;       # Shell commands for exec — if non-nil, sh.dis + these are allowed
		llmconfig:   ref LLMConfig;        # Child's LLM settings
		fds:         list of int;          # Explicit FD keep-list
		mcproviders: list of ref MCProvider;  # mc9p providers to spawn
		memory:      int;                  # 1 = enable agent memory
		xenith:      int;                  # 1 = grant /chan (Xenith 9P) access
		actid:       int;                  # Lucifer activity ID (-1 = no cowfs)
		writepaths:  list of string;       # Granted paths that should get staged cowfs writes
		mcpdeny:     list of string;       # MCP tool basenames to drop from every granted
		                                   #   /mnt/mcp/<server>/tools listing (defense-in-depth,
		                                   #   INFR-258). The tool dir — and so its /call path —
		                                   #   becomes invisible to the child's mcpdiscover,
		                                   #   regardless of which servers `paths` granted. The
		                                   #   names are caller policy; nsconstruct never knows
		                                   #   what they mean.
		livepaths:   list of string;       # Granted directories whose writes land where they
		                                   #   are, unstaged: the user's word (tools9p's
		                                   #   bindpath PATH live), never an agent's to give
	};

	# Initialize the module
	init: fn();

	# Restrict a directory to only the allowed entries.
	# Creates a shadow dir of the allowed entries and binds it over
	# target; with writable=1 the binds have MCREATE, so names can be
	# made there.  It says nothing else about writing: an entry is as
	# writable as its owner's permissions or its server make it to the
	# caller's user.
	# Items not in allowed list become invisible after the bind-replace.
	# Returns nil on success, error string on failure.
	restrictdir: fn(target: string, allowed: list of string, writable: int): string;

	# Apply the full namespace policy, including /dis, /dev, /n, /mnt,
	# /lib, /env, /prog, /tool, activity scratch, /tmp, and root.
	# Returns nil on success, error string on failure.
	#
	# On success the calling process is none (it writes that to
	# /dev/user), for good, and so is every process it spawns after:
	# whatever the caller must do as the owner (write the owner's
	# files, start a server that is to be the owner's) it does before,
	# or in a process that does not call this.  A caller that cannot
	# become none is refused, unless it is none already.  And its name
	# space is a new one (NEWNS), holding the view and nothing under
	# it: what it binds or mounts after is in that, and a process that
	# shared the name space it called from keeps that one, the view as
	# built.  Its descriptors are kept.  The same holds for
	# restricttoolns and restrictchildns.
	restrictns: fn(caps: ref Capabilities): string;

	# Apply the model-facing tool policy. This is the same restriction as
	# restrictns, with trusted UI metadata hidden before /tmp is sealed so no
	# later shadow construction can recreate the private backing tree.
	restricttoolns: fn(caps: ref Capabilities): string;

	# Apply a spawned subagent's policy: restrictns for a child made
	# inside its parent's restricted name space.  A child holds no part
	# of its parent's tool server (its /tool is files of its own, saying
	# what it was given, with no tool to call), may not be granted the
	# model service, and writes nowhere but its scratch.  auditrequired
	# is the install's audit switch, which cannot be seen from there:
	# with it set, a child whose restriction cannot be recorded is
	# refused.
	restrictchildns: fn(caps: ref Capabilities, auditrequired: int): string;

	# The file descriptors, by number, that keep alive what the name
	# space this is called from was given (a vision session lasts while
	# one of its files is open); they are left open in the caller's
	# table.  A process that prunes its descriptors after its name space
	# is restricted keeps these.
	held: fn(): list of int;

	# What restrictchildns would refuse caps for by its names and paths
	# alone, with nothing restricted: nil if nothing.  For a caller to ask
	# before it starts anything on the child's behalf (spawn opens the
	# child's model session first, and a grant that would be refused was
	# reported as that session's failure where there was none to open).
	checkchildcaps: fn(caps: ref Capabilities): string;

	# True if a subagent may not hold the tool: its effect needs the
	# user's approval, which the coordinator asks for before its own
	# agent's call and which a subagent's calls, made as module calls,
	# never reach.  The coordinator's own rule: the tool's module
	# (/dis/veltro/tools/<name>.dis, as this name space has it) exports
	# effect.
	gatedtool: fn(name: string): int;

	# A tool's authority manifest, /lib/veltro/nsaudit/authorities/<name>
	# (ndb(6): tool=, authorities=, paths=, ...): (nil, authorities,
	# paths), or (why not, nil, nil) when there is none, it names another
	# tool, or name is no tool's.  paths are what a call of the tool reads
	# beyond what the agent was granted; tools9p checks each before
	# granting it.  A tool tools9p finds in /dis/veltro/tools rather than
	# in its own table is loaded only if it has one.
	toolmanifest: fn(name: string): (string, list of string, list of string);

	# Emit namespace manifest for the UI to display, one entry per line.
	# Called AFTER restrictns() from the restricted namespace, on a file
	# made by openmanifest BEFORE it: an agent granted /tmp has a /tmp of
	# its own, and a manifest made there is not where the UI reads it.
	openmanifest: fn(mpath: string): ref Sys->FD;
	emitmanifest: fn(caps: ref Capabilities, fd: ref Sys->FD);

	# Verify namespace matches expected security policy
	# Reads /prog/$pid/ns and checks for dangerous paths
	# expected: list of paths that should be accessible
	# Returns nil on success, violation description on failure
	verifyns: fn(expected: list of string): string;

	# Emit audit log of namespace restriction operations
	# Writes to the trusted backing tree under /tmp/.veltro-ns/audit.
	emitauditlog: fn(id: string, ops: list of string);

	# True if `path` names a per-account wallet control surface that
	# must never be granted to an agent (per-account `ctl`, and the
	# retired `sign` oracle). Exported so tools9p and nsconstruct
	# cannot drift apart on it: two copies of a security predicate
	# that disagree mean one of them re-opens what the other closed.
	walletcontrolpath: fn(path: string): int;

	# Shared caller-grant policy. Runtime construction, tools9p delegation,
	# and nsaudit must use one predicate so a newly protected endpoint cannot
	# remain grantable through a stale copy elsewhere.
	privilegedcontrolpath: fn(path: string, tools: list of string): int;

	# Roots whose descendants are derived from policy, not from a grant of the
	# root. A bare grant authorises only that root when delegating to a child.
	policyroot: fn(path: string): int;

	# The rules on names and paths, for tools9p and spawn to refuse a
	# grant by the same ones it would be refused by here.
	validatepath:	fn(p: string): string;	# nil, or why not
	validcapname:	fn(n: string): int;
	ambientauthoritypath:	fn(path: string): int;
	mailaccountancestor:	fn(path: string): int;
	pathwithin:	fn(grant, want: string): int;
	pathhascomponent:	fn(path, want: string): int;
	prefix:	fn(s, p: string): int;
	asciilower:	fn(s: string): string;

	# Clean up shadow directories for the current process: what is
	# bound on each placeholder is unmounted in the caller's name space
	# and the placeholders removed.  Nothing below a placeholder is
	# removed, so a call made where the binds are live takes the view
	# apart and leaves the files it showed.
	cleanup: fn();

	# Why path cannot be granted live, or nil.
	livepath: fn(path: string): string;
	# The shadow directories (under /tmp/.veltro-ns/shadow) this
	# instance of the module has made, by full name.  Their names hold
	# the making process's pid, and the pids of an emulator that boots
	# as another does are that one's: a sweep by pid removed another
	# emulator's live shadows where the two share /tmp.
	shadows: fn(): list of string;

	# An overlay (/tmp/veltro/cow/<actid>-<key>) made in an earlier start
	# of the emulator, with changes in it, renamed kept-<start>-<name>:
	# returns its new path, or "" when it is this start's or empty.
	setasidestale: fn(overlaydir: string): string;
};
