#!/bin/bash
#
# compile-limbo.sh — compile a Limbo source file to the path declared
# in the module's PATH constant.  The whole point: eliminate the
# manual `-o <path>` choice that has repeatedly cost us debug sessions
# (latest: INFR-28 file-browser theme propagation, where every "fix"
# landed in dis/cmd/lucictx.dis while emu loaded /dis/lucictx.dis).
#
# Usage:
#   tools/compile-limbo.sh [-n] appl/cmd/lucictx.b [appl/cmd/another.b ...]
#
#   -n  dry run: print "WOULD <source> -> <output>" for each file and
#       compile nothing (no limbo compiler needed).
#
# For each input file:
#   1. Parse it to find `implement <Foo>;`
#   2. Find `<Foo>: module { ... PATH: con "/dis/...path..."; ... }`,
#      in the file itself or in the .m files it includes (transitively,
#      resolved as limbo resolves them: the source's directory, then
#      module/ and the other -I directories), e.g. acme.b's Acme, in
#      appl/acme/acme.m by way of common.m.  An interface that lists one
#      load path per implementation (Remap: PATH1, PATH24, ...) gives the
#      one named after the source file.
#   3. Run limbo with -o <ROOT>/dis/<...path...> and the include flags
#      the file needs (auto-derived from its `include` statements).
#   4. Print "OK <source> -> <output>" on success.
#
# If the source has no `implement` (a module-interface file) or no PATH
# constant, this prints a warning saying which and falls back to mk's
# behaviour (skip — let `mk` handle it).  A piece loaded from a
# directory by whatever name it has there (a TLS group, signature
# scheme or cipher suite: tlsgroup.m's DIR and the like) is one of
# those: its interface names the directory, not the file, and where
# the file goes is its mkfile's affair, /dis for the core's and
# bridge/<name>/dis for a bridge's (bridge(6)).  Nothing here can put
# a bridge's piece in dis/.
#
# Use this instead of `limbo -o ...` directly.  CLAUDE.md and the
# pre-commit hook both refer to this script as the canonical compile
# entry point.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIMBO_BIN=""

DRYRUN=0
if [[ "${1:-}" == "-n" ]]; then
	DRYRUN=1
	shift
fi

# Find a native limbo compiler.  Prefer the platform-appropriate one
# already shipped in MacOSX/<arch>/bin or Linux/<arch>/bin.
case "$(uname -s)-$(uname -m)" in
	Darwin-arm64)    LIMBO_BIN="$ROOT/MacOSX/arm64/bin/limbo" ;;
	Darwin-x86_64)   LIMBO_BIN="$ROOT/MacOSX/amd64/bin/limbo" ;;
	Linux-aarch64)   LIMBO_BIN="$ROOT/Linux/arm64/bin/limbo" ;;
	Linux-x86_64)    LIMBO_BIN="$ROOT/Linux/amd64/bin/limbo" ;;
	MINGW*-x86_64|MSYS*-x86_64|CYGWIN*-x86_64)
	                 LIMBO_BIN="$ROOT/Nt/amd64/bin/limbo.exe" ;;
esac

if [[ -z "$LIMBO_BIN" || ! -x "$LIMBO_BIN" ]]; then
	# Fallback: PATH lookup.
	LIMBO_BIN="$(command -v limbo 2>/dev/null || true)"
fi

if [[ -z "$LIMBO_BIN" && $DRYRUN -eq 0 ]]; then
	echo "compile-limbo: no limbo compiler found — build the native tools first" >&2
	exit 2
fi

scan_impl() {
	# Print the name of the module the file IMPLEMENTS.
	awk '
		/^implement[[:space:]]+[A-Za-z][A-Za-z0-9_]*[[:space:]]*;/ {
			match($0, /[A-Za-z][A-Za-z0-9_]*[[:space:]]*;/)
			impl = substr($0, RSTART, RLENGTH)
			sub(/[[:space:]]*;.*$/, "", impl)
			print impl
			exit
		}
	' "$1"
}

scan_path_in() {
	# If file $1 declares module $2, print its load-path constants, one
	# "NAME VALUE" per line, where VALUE is a "/dis/..." string or the
	# name of another constant (PATH: con SPATH;).  Print nothing if the
	# file does not declare the module.  Braces are counted (comments and
	# strings removed first), so an adt inside the module does not end it.
	awk -v impl="$2" '
		!in_mod && $0 ~ ("^[[:space:]]*" impl "[[:space:]]*:[[:space:]]*module([^A-Za-z0-9_]|$)") {
			in_mod = 1; depth = 0; found = 1
		}
		in_mod {
			rest = $0
			while(match(rest, /(^|[^A-Za-z0-9_])[A-Za-z][A-Za-z0-9_]*[[:space:]]*:[[:space:]]*con[[:space:]]*("\/dis\/[^"]+"|[A-Za-z][A-Za-z0-9_]*)[[:space:]]*;/)) {
				decl = substr(rest, RSTART, RLENGTH)
				rest = substr(rest, RSTART+RLENGTH)
				sub(/^[^A-Za-z]/, "", decl)
				name = decl; sub(/[[:space:]]*:.*/, "", name)
				val = decl; sub(/^[^:]*:[[:space:]]*con[[:space:]]*/, "", val); sub(/[[:space:]]*;$/, "", val)
				gsub(/"/, "", val)
				print name, val
			}
			line = $0
			gsub(/"([^"\\]|\\.)*"/, "", line)
			gsub(/\047([^\047\\]|\\.)*\047/, "", line)
			sub(/#.*/, "", line)
			n = split(line, ch, "")
			for(i = 1; i <= n; i++) {
				if(ch[i] == "{") depth++
				else if(ch[i] == "}" && --depth <= 0) { in_mod = 0; exit }
			}
		}
		END { if(found) print "MODULE", "found" }
	' "$1"
}

choose_path() {
	# Given scan_path_in's output on stdin and the source file $1, print
	# the load path: PATH (following one constant it names), unless the
	# module lists several /dis/ paths, as an interface with several
	# implementations does (Remap: PATH, PATH1, PATH24, ...); then the one
	# named after the source file, and nothing if none is.  With no PATH,
	# a /dis/ constant named after the source file (WRITEGIFPATH in
	# writegif.b's WImagefile).
	awk -v base="$(basename "$1" .b)" '
		$1 == "MODULE" { next }
		{ v[$1] = $2 }
		$2 ~ /^\/dis\// { if(!($2 in seen)) { seen[$2] = 1; ndis++ }
			b = $2; sub(/.*\//, "", b); sub(/\.dis$/, "", b)
			if(b == base) mine = $2 }
		END {
			p = v["PATH"]
			if(p != "" && p !~ /^\/dis\//) p = v[p]
			if(p !~ /^\/dis\//) p = ""
			if(ndis > 1 || p == "") p = mine
			if(p != "") print p
		}
	'
}

list_includes() {
	awk '/^[[:space:]]*include[[:space:]]+"/ {
		match($0, /"[^"]+"/)
		if(RSTART > 0) print substr($0, RSTART+1, RLENGTH-2)
	}' "$1"
}

scan_module_path() {
	# Print the PATH constant of the module the file IMPLEMENTS.
	# The module's own PATH constant decides where the .dis goes; never
	# pick an -o path by hand.
	#
	# The declaration is looked for in the .b itself, then in the files it
	# includes, transitively, each include name resolved as limbo resolves
	# it (limbo/lex.c includef): against the .b's directory, then each -I
	# directory (module/ and whatever derive_includes adds).  Absolute
	# names are taken under $ROOT.
	local src="$1" impl decl f inc dir srcdir
	impl="$(scan_impl "$src")"
	if [[ -z "$impl" ]]; then echo "!no implement statement"; return 0; fi
	decl="$(scan_path_in "$src" "$impl")"
	if [[ -n "$decl" ]]; then pick "$src" "$impl" "$src" "$decl"; return 0; fi

	srcdir="$(dirname "$src")"
	local -a dirs=("$srcdir")
	for f in $(derive_includes "$src"); do dirs+=("${f#-I}"); done

	local -a queue=("$src")
	local seen=$'\n'	# bash 3.2 (macOS's /bin/bash) has no associative arrays
	local qi=0
	while (( qi < ${#queue[@]} )); do
		f="${queue[qi]}"; qi=$((qi+1))
		while IFS= read -r inc; do
			local found=""
			if [[ "$inc" == /* ]]; then
				[[ -f "$ROOT$inc" ]] && found="$ROOT$inc"
			else
				for dir in "${dirs[@]}"; do
					if [[ -f "$dir/$inc" ]]; then found="$dir/$inc"; break; fi
				done
			fi
			[[ -n "$found" ]] || continue
			found="$(cd "$(dirname "$found")" && pwd)/$(basename "$found")"
			[[ "$seen" != *$'\n'"$found"$'\n'* ]] || continue
			seen="$seen$found"$'\n'
			decl="$(scan_path_in "$found" "$impl")"
			if [[ -n "$decl" ]]; then pick "$src" "$impl" "$src" "$decl"; return 0; fi
			queue+=("$found")
		done < <(list_includes "$f")
	done
	echo "!no declaration of module $impl in the file or its includes"
}

pick() {
	# Print the chosen path for source $1, module $2 declared in $3, or
	# "!reason" if the declaration gives none.
	local p
	p="$(choose_path "$1" <<<"$4")"
	if [[ -n "$p" ]]; then
		echo "$p"
	elif grep -q '^[^ ]* /dis/' <<<"$4"; then
		echo "!module $2 ($3) names paths under /dis, none of them this file's (no single PATH, none named after $(basename "$1"))"
	else
		echo "!module $2 ($3) has no PATH constant"
	fi
}

derive_includes() {
	# Build the -I flag set this file needs.  Default to module/.
	# Add appl/<subdir>/ for any include that resolves there.
	local src="$1"
	local includes="-I$ROOT/module"
	local extra=""
	while IFS= read -r inc; do
		# Search known module subdirs; add to -I if the include exists there.
		for sub in appl/veltro appl/xenith appl/charon; do
			if [[ -f "$ROOT/$sub/$inc" ]]; then
				case " $extra " in
					*" -I$ROOT/$sub "*) ;;
					*) extra="$extra -I$ROOT/$sub" ;;
				esac
				break
			fi
		done
	done < <(awk '/include[[:space:]]+"/ {
		match($0, /"[^"]+"/)
		if(RSTART > 0) print substr($0, RSTART+1, RLENGTH-2)
	}' "$src")
	echo "$includes$extra"
}

if [[ $# -lt 1 ]]; then
	echo "usage: $0 [-n] <source.b> [<source.b> ...]" >&2
	exit 2
fi

rc=0
for src in "$@"; do
	if [[ ! -f "$src" ]]; then
		echo "compile-limbo: $src: no such file" >&2
		rc=1
		continue
	fi

	disrel="$(scan_module_path "$src" || true)"
	if [[ -z "$disrel" || "$disrel" == !* ]]; then
		echo "compile-limbo: $src: ${disrel#!}; skipping" >&2
		echo "  (run mk install in $(dirname "$src"): its mkfile says where this file is installed)" >&2
		continue
	fi

	# Resolve /dis/... to a path inside the source tree.
	out="$ROOT/${disrel#/}"
	if [[ $DRYRUN -eq 1 ]]; then
		echo "WOULD $src -> $out"
		continue
	fi
	mkdir -p "$(dirname "$out")"

	flags="$(derive_includes "$src")"
	# shellcheck disable=SC2086
	if "$LIMBO_BIN" $flags -gw -o "$out" "$src"; then
		echo "OK $src -> $out"
	else
		echo "FAIL $src" >&2
		rc=1
	fi
done

exit $rc
