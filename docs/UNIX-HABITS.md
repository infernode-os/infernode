# Unix habits that do not carry over

The commands here have Unix names and are not the Unix commands: most
are Plan 9's or small rewrites of them, GNU's options are absent, and
the shell is rc's descendant, not POSIX's. This page lists, command by
command, what a Unix habit turns into. Every row was run in this
tree's hosted emulator unless it is marked *(source)*: read in
`appl/cmd/NAME.b`, not run.

The shell's dialect is in [INFERNO-SHELL.md](INFERNO-SHELL.md); the
last table here adds only what that page lacks. To find a command by
the job it does, see [PIECES.md](PIECES.md).


## Four rules that cover many rows

- **Options.** Only the options a row names exist. An unknown one is
  usually a usage error, but some commands take it for a file name
  (`cat -n`, `mkdir -m 700 d`, `mv -f a b`, `md5sum -c`, `strings -n`,
  `gunzip -c`) and `seq` ignores it without a word.
- **Regular expressions** (`grep`, `sed`, `awk`, sh-regex) are
  regexp(6): `( ) | + ?` are operators as they stand and `\(` is a
  literal parenthesis. There is no `\{n,m\}`, no `{n}`, no
  `[[:class:]]`, no `\d \w \s \b \<`, and no back-reference inside a
  pattern. A backslash makes the next character itself, so `\t` is
  `t` and `\d` is `d`: type the tab.
- **Exit status is a string**, empty for success, and a pipeline's is
  its stages' joined by `|`. Some commands fail with an empty status:
  `ls nosuch`, `tail` and `seq` given bad arguments, `xargs` with a
  command it cannot load, `awk` after `exit 1`.
- **`-` as standard input** is taken by `cat` and `comm`. `cmp`,
  `diff`, `cp` and the checksums read or write a file named `-`.


## Files

| Unix habit | Write here | What is different |
|---|---|---|
| `cat -n f`, `cat -A` | `awk '{print NR ": " $0}' f`; `xd -c f` | `cat` has no options |
| `cp -a`, `cp -p` | `cp -x src dst` | `-x` keeps the mtime and the full mode; plain `cp` gives a new time. `-g`, `-u`: group and owner *(source)* |
| `cp -r dir/ dst/` | `cp -r dir dst` | A trailing `/` on the source is an error. `dst` exists: `dst/dir`; absent: `dst` is the copy |
| `mv dir other/` | `cp -r dir other; rm -r dir` | `mv` only renames a directory where it is; files move anywhere. No `-f`, `-i`, `-n` |
| `rm -rf d` | `rm -rf d` | Same. `-f` also empties the status. No `-i` |
| `rmdir d` | `rm d` | No `rmdir`; `rm` removes an empty directory |
| `mkdir -p a/b` | `mkdir -p a/b` | `-p` must be the first argument *(source)* |
| `mkdir -m 700 d` | `mkdir d; chmod 700 d` | Makes directories named `-m` and `700` |
| `ls dir` | `ls dir`; bare names `ls -p dir` | Prints `dir/name`, one a line; dot files always shown |
| `ls -a`, `-1`, `-h`, `-R` | none needed, or see `find` | Usage error |
| `ls -C` | `lc dir` | Columns, through `mc` |
| `ls -r` | `ls -r` | Reverses the order; it is not recursive |
| `ls -S`, `ls -t` | `ls -s`, `ls -t` | `-s` sorts by size, smallest first, and prints no sizes; `-t` newest first |
| `ls -l \| awk '{print $5}'` | `ls -l \| awk '{print $6}'` | Columns: mode (11 characters), device letter, device number, owner, group, size, three of date, name (`$10`) |
| `ls x \|\| ...`, `if ls x` | `ftest -e x` | `ls` of a missing file prints an error and succeeds |
| `ls -d */` | `ls -F \| grep '/$'` | `-F` marks directories `/` and executables `*` |
| `du -sh d` | `du -s d` | Units of 1K, no `-h`; `-b n` sets the block size |
| `find d` | `du -an d` (files); `fs print d` (directories too) | No `find` |
| `find d -name '*.b'` | `fs print {select '*.b' d}`; `du -an d \| grep '\.b$'` | fs(1) |
| `find d -type f`, `-type d` | `fs print {select {mode -d} d}`, `{mode +d}` | |
| `find ... -exec cmd {} \;` | `du -an d \| getlines {cmd $line}`; ``cmd `{du -an d}`` | `fs exec` in fs(1) *(source)* |
| `ln a b`, `ln -s a b` | `bind a b` | No links. A bind is in this name space, not on disk, and goes with it |
| `chmod u+x,g-w f` | `chmod u+x f; chmod g-w f` | One clause; a number is octal (`600`, `8r600`) |
| `chmod -R 644 d` | ``chmod 644 `{du -an d}`` | No `-R` |
| `chown u f` | none | `chgrp -o owner f` *(source)*; the server usually refuses |
| `touch -d date f`, `-r` | `touch -t seconds f` | `-c` does not create |
| `stat f` | `ls -l f`; `ls -lu`, `-le`, `-q`; `du -nt f` | `du -nt` prints name, mtime in seconds, bytes, `0` |
| `mktemp` | `f = /tmp/x.${pid}` | None; `${pid}` is sh-std's |
| `tar cf a.tar d` | `puttar d > a.tar` | No `tar`. Archive on standard output only |
| `tar xf a.tar`, `tar tf` | `gettar < a.tar`, `lstar < a.tar` | Standard input only; `gettar -v name ...` picks files |
| `tar czf`, `tar xzf` | `puttar d \| gzip > a.tgz`; `gunzip < a.tgz \| gettar` | |
| look inside an archive | `tarfs a.tar /n/tar` | The archive as a tree |
| `gzip -c f`, `gzip -d`, `zcat` | `gzip < f`, `gunzip < f.gz` | `gzip f` makes `f.gz` and removes `f`, as on Unix; no `-c`, `-d`, `-k` |
| `diff -u a b` | `diff -u a b` | Works, though diff(1) does not list it. Status `some` when they differ |
| `diff -q a b` | `cmp -s a b` | Status `differ` |
| `cmd \| diff - f`, `diff <(a) <(b)` | write the output to a file first | `diff` reads a pipe as empty and reports every line |
| `cmd \| cmp - f` | `cmp <{cmd} f` | |
| `cksum f`, `sum f` | `sum f` | Its own CRC; needs a file argument, reads no standard input |
| `md5sum f`, `sha1sum f` | same | A tab between digest and name; from standard input the digest alone; no `-c` |
| `sha256sum` | none | |
| `od -c`, `hexdump -C`, `xxd` | `xd -c f`; `xd f` | Plain `xd` prints 4-byte big-endian hex words |
| `strings -n 4 f` | `strings f` | No options; six characters at least; each string after its offset |
| `dd if=a of=b bs=1k count=2` | `dd -if a -of b -bs 1k -count 2` | `if=a` is a shell syntax error, and quoted it is `bad arg` |
| `/dev/zero` | `zeros 1024 2 > f` | No `/dev/zero`. `/dev/null` and `/dev/random` exist |
| `head -c 100 f` | `read 100 < f`; `read -o 40 100 < f` | One read of at most that many bytes |
| `dirname p` | `basename -d p` | No `dirname`. `basename /a/b/` prints an empty line |
| `realpath p` | ``cleanname -d `{pwd} p`` | Lexical only |
| `[ -f x ]`, `test -f x` | `ftest -f x` | No `[`. `ftest` takes `-e -f -d -r -w -x -s`, and `-t fd` |
| `test $a -gt $b`, `test a = b` | `test $a -gt $b`, `test a '=' b` | `test` is here (no manual page) with `-a -o ! ( ) -nt`; quote the `=` |
| `test f1 -nt f2` | `newer f1 f2` | |


## Text

| Unix habit | Write here | What is different |
|---|---|---|
| `echo -e 'a\tb'` | `echo 'a	b'` (the tab typed) | Only `-n`; `-e` is printed |
| `printf '%5.2f\n' $x` | `awk 'BEGIN {printf "%5.2f\n", '$x'}'`; `echo -n` | No `printf` |
| `read line` | `getlines {... $line ...}` | `read` copies one read of bytes to its output; `read x` is a usage error |
| `while read l; do ...; done` | `cmd \| getlines {echo $line}` | `while {l = ...}` never ends: an assignment always succeeds |
| `head -n 10 f` | `sed 10q f` | No `head` |
| `cmd \| head -1`, in a test | save the output, then test it | A writer cut short leaves `write on closed pipe` in the status |
| `tail -n 3`, `-3`, `+18`, `-c 6`, `-f` | same | One file only |
| `tac f` | `tail -r f` | |
| `sed -i 's/a/b/' f` | `sed 's/a/b/' f > f.new; mv f.new f` | No `-i` |
| `sed -E`, `sed -r` | `sed` | Always extended; `-E` is a usage error |
| `sed 's/\(a*\)b/\1/'` | `sed 's/(a*)b/\1/'` | |
| `sed 's/x*/[&]/'` | `sed 's/x*/[\0]/'` | `&` is an ordinary character |
| `s/(a*)(.*)/` taking all the `a`s | make a group unable to match what follows it | A group takes the least when the next can take the rest: `(a*)(.*)` on `aaa bbb` gives `\1` empty; `([a-z]+) *(.*)` on `foo  bar` gives `f` |
| `s/(x)?y/\1/` | avoid | A group that matched nothing, used in the replacement, ends `sed` (`array bounds error`) |
| `s/x/y/2`, `s/x/y/I` | none | `leftover junk` |
| `sed '2,+3d'`, `'0~2d'`, `'1a text'` | line numbers, `$`, `/re/`; `a\` and the text on the next line | |
| `\t`, `\s` in a `sed` script | type the tab; `[ 	]` | `\n` in a replacement is a newline |
| `sed 's/x/y/g'` on every command | `sed -g ...` | `-g` makes every `s` global |
| `awk -v n=5`, `awk -F=` | `awk -v 'n=5'`, `awk -F'='` | A bare `=` is shell syntax |
| `awk -F'\t'` | `awk 'BEGIN {FS="\t"} ...'`, or the tab typed | `-F` takes no escapes |
| `print x > "f"` | `print x >> "f"` after `rm -f f`; or redirect `awk` itself | After an expression `>` is a comparison: it prints `1` or `0`. `>>` appends as expected |
| `print x \| "cmd"`, `system("cmd")` | do it in the shell, around `awk` | The pipe's text goes to standard output; `system` runs nothing and returns 0 |
| `"cmd" \| getline x`, `getline x` | `getline x < "file"` | Only the file form reads. `cmd \| getline` is an error or waits for ever |
| `$1 > 9`, `$1 >= 10` | `$1+0 > 9` | A field against a number compares as strings |
| `length > 72` | `length($0) > 72` | Bare `length` is 0 |
| `exit 1` for the shell to see | print a word and test the output | The status is empty |
| `/a{3}/`, `a[i,j]`, `2**3`, `printf(...)`, `RS=""`, `ENVIRON`, `ARGV` | `2^3`; `printf` unparenthesised | Not there. Nor gawk's `strftime`, `gensub`, `systime` |
| `grep -E 'a\|b'`, `egrep` | `grep 'a\|b'` | Always extended; `-E` is a usage error |
| `grep -q p f` | `grep -s p f` | Status `no matches` |
| `grep -c p f` | `grep p f \| wc -l` | |
| `grep -r p d` | ``grep p `{du -an d}`` | |
| `grep -F 'a.b'` | `grep 'a\.b'` | |
| `grep -o`, `-w`, `-A`, `-B`, `-e`, `-h` | `sed -n 's/.*(re).*/\1/p'`; `awk` | Options are `-l -L -n -v -i -s` |
| `grep p f1 f2 \| cut -d: -f1` | `grep -l p f1 f2`; `sed 's/: .*//'` | Lines come as `file: line` and `file:3: line`; one file with `-n`, `3:line` |
| `sort -k2`, `sort -t: -k3` | `awk '{print $2 "	" $0}' \| sort \| sed 's/^[^	]*	//'` | Whole lines only; one file |
| `sort -u` | `sort \| uniq` | |
| `sort -n` | `sort -n` | The line's leading integer: `2.5` and `2.25` are equal, text is 0 |
| `sort \| uniq -c` | `awk '{c[$0]++} END {for (k in c) print c[k], k}'` | `uniq` has `-u` and `-d`. The `awk` comes out in no order |
| `comm -12 a b` | same | `-` is standard input |
| `cut -d' ' -f2`, `-c1-3` | same | No `-b`, no `--complement`; a tab is the default delimiter |
| `tr '\n' ' '`, `tr '\t' ,` | `tr '\012' ' '`, `tr '\x09' ,` | Octal and `\x` hex only |
| `tr '[:lower:]' '[:upper:]'` | `tr a-z A-Z` | |
| `tr -s ' '` | `tr -s ' ' ' '` | `-s` needs both sets |
| `wc -c f` | `wc -b f` | `-c` counts characters, `-b` bytes; no `-m`, `-L` |
| `tee -a f` | same | No `-i` |
| `cmd \| xargs rm` | ``rm `{cmd}`` | |
| `xargs cmd`, `-n1`, `-I{}` | `getlines {cmd $line}` | `xargs` runs a `.dis` once for each line, takes no options, and stops after the first line if the command exits (`wc`, `sed`, `sh`) |
| `yes` | `awk 'BEGIN {for (i = 0; i < 100; i++) print "y"}'` | None. A `while` loop writing to a pipe does not stop when its reader does |
| `less f`, `more f` | `p f` | *(source)* |
| `column`, `nl`, `rev`, `paste`, `join`, `split` | `mc` for columns; `awk` | None |


## Numbers and time

| Unix habit | Write here | What is different |
|---|---|---|
| `seq 5 1` | `seq 5 -1 1` | Counting down needs the increment |
| `seq -1 3` | `seq -- -1 3` | A leading minus is read as an option |
| `seq -f '%03g' 1 5` | `seq -w 1 100`; `seq -f 3.0 1 5` | `-f` is `width.precision`, zero filled; without the point `seq` dies (`array bounds error`) |
| `seq -s, 1 3` | `seq 1 3 \| tr '\012' ,` | `-s` is ignored and `,` read as 0 |
| `seq 1000000 1000002` | `seq -f 7.0 1000000 1000002` | Seven digits print as `1e+06`; `seq 0 .1 .3` ends `.30000000000000004` |
| `$((a + b))`, `expr`, `let` | `load expr; echo ${expr $a $b +}` | Reverse Polish; quote `*`, `<`, `>`. `$((1+2))` gives an empty word and no error |
| `[ $a -lt $b ]` | `ntest ${expr $a $b '<'}` | `ntest` is sh-expr's |
| `bc`, `dc` | `calc 1+2`; `fc 1 2 +` | |
| `date +%s` | `date -n` | No formats. `/dev/time` is microseconds |
| `date -d @86400`, `date -u` | `date 86400`, `date -u` | No other `-d` |
| `sleep 0.5` | `sleep 1` | Whole seconds; a fraction is a usage error |
| `time cmd` | `time cmd` | Prints `0l 1.001r 1.001t` on standard error: load, run and total seconds. No user or system time |
| `time { a; b; }`, `time a \| b` | `time sh -c 'load std; a; b'` | `time` runs a `.dis`. The new `sh` has no `if` or `for` until it loads std |
| `ts` | `cmd \| timestamp tag` | Milliseconds since `timestamp` started before each line; the first line is `start` and the epoch time |


## Processes

| Unix habit | Write here | What is different |
|---|---|---|
| `ps aux`, `ps -ef` | `ps`; `cat /prog/$apid/status` | No options. Pid, group, user, time, state, size, module: `Sleep`, not the command line |
| `kill -9 pid` | `kill pid`; `echo kill > /prog/pid/ctl` | No signals. Status `nothing killed` |
| `pkill name` | `kill Sleep` | The module name as `ps` shows it; every process running it |
| `kill -- -pgid` | `kill -g pid` | The group may hold the script that says it |
| `cmd &` then `$!` | `cmd &` then `$apid` | |
| `wait` | `while {ftest -e /prog/$apid} {sleep 1}` | No `wait`, `jobs`, `fg` |
| `nohup cmd &` | `cmd &` | No `nohup`. A process left running keeps the emulator from exiting |
| `cron`, `at` | `{while {} {sleep 3600; cmd}} &` | A loop in a process of its own; localcron(8) reads `/cron/user/cron` *(source)* |
| `env`, `printenv X` | `env`; `cat /env/X`; `whatis X` | `env` takes no arguments |
| `X=1 cmd`, `env X=1 cmd` | `X = 1; cmd` | The first assigns the list `1 cmd` and runs nothing; the second is a syntax error |
| `export X` | nothing | Every variable is a file in `/env`, seen by what is started later. `export` here serves 9P |
| `unset X` | `X = ()` | |
| `which ls`, `type ls` | `whatis ls` | Prints the `.dis`, `builtin`, the function or the variable |
| `cd` | `cd $home` | Bare `cd` goes to `/usr/$user`, which a hosted session may not have |
| `cd -`, `cd ~`, `~/x` | `$home/x` | `~` is not expanded |
| `(cd d; cmd)` | `@{pctl forkns; cd d; cmd}`; `sh -c 'cd d; cmd'` | `( )` groups a list. `@{cd d}` alone moves the caller too |
| `true`, `:`, `false` | `{}`, `status false` | |
| `exit 3` | `raise 'fail:why'`; `status why` as the last command | `exit` takes no value |
| `whoami`, `hostname`, `uname -m` | `cat /dev/user`, `cat /dev/sysname`, `echo $cputype $emuhost` | |
| `df`, `free` | `cat /dev/memory` | The pools, a line each; no `df` |
| run a host program | `os cmd arg ...`; `os -d dir cmd` | os(1), hosted only |


## Network and other machines

| Unix habit | Write here | What is different |
|---|---|---|
| `wget url` | `webgrab -r url` | Saves under the last path element less its suffix (`page.html` as `page`) and says so. Without `-r` it fetches the page's images and frames too |
| `curl -s url` | `webgrab -r -o - url` | An HTML page gets a `<!-- Fetched ... -->` comment appended |
| `curl -o f url`, `curl -d body url` | `webgrab -r -o f url`, `webgrab -p body url` | `-p` *(source)*. No TLS in `webgrab` *(source)*: for `https` use webfs(4) (not run here) |
| `ssh host cmd` | `rcmd host cmd`; `cpu host cmd` | Not run here: the far end must serve rstyxd(8). To 9front, rcpu(1) |
| `scp`, `rsync`, `sshfs` | far: `listen -A addr {export dir} &`; here: `mount -A addr /n/far; cp /n/far/f .` | Mount the tree, then use `cp`. `-A` is no authentication; without it both ends need keys |
| `mount dev dir` | `mount addr dir`; `mount {cmd} dir`; `bind a b` | bind(1). `/n/name` appears when named; `/mnt/name` must be made first |
| a directory for other name spaces | `post name dir &`; `mount -A '#sname/fs' /n/x` | `post` does not return |
| `umount dir` | `unmount dir` | |
| `mount`, `df` to list | `ns` | Prints the binds and mounts that make this name space |
| `nc host port` | `dial`, `listen` | listen(1); not run here |
| `netstat`, `ip addr` | `netstat`; `ls /net` | |


## The shell

[INFERNO-SHELL.md](INFERNO-SHELL.md) has `for`, `if`, `run`, `raise`,
null-list concatenation and failed redirections. These are the rest.

| POSIX habit | Write here | What is different |
|---|---|---|
| `a && b`, `a \|\| b` | same, after `load std` | They stand for `and {a} {b}` and `or {a} {b}`, which are std's: without it, `and: file does not exist` |
| `sh -c '...'`, `sh script` | begin with `load std` | Only a login shell (`sh -l`) has std loaded, by the profile. `if`, `for`, `while`, `~`, `&&` are std's |
| `./script` | first line `#!/dis/sh`, and `chmod +x` | Without the line: `bad script header`. `sh script` needs neither |
| `"two words $x"` | `'two words '^$x` | `"` does not quote: a syntax error. Nothing is expanded inside `' '` |
| `'it'\''s'` | `'it''s'` | |
| `a\ b`, `\` at a line's end | `'a b'`; keep it on one line, or break inside `{ }` | A backslash is an ordinary character |
| `echo a#b` | `echo 'a#b'` | `#` starts a comment even inside a word |
| `$(cmd)`, `` `cmd` `` | `` `{cmd} `` | A list split at blanks and newlines. `"{cmd}` is one string, newline kept |
| `x=$(cmd) \|\| fail` | ``x = `{cmd}; if {no $x} {...}`` | An assignment's status is empty whatever `cmd` did |
| `$?` | `$status` | Every command sets it, `~` and `echo` too: copy it first (`s = $status`) |
| `2>/dev/null` | `>[2] /dev/null` | `2>f` passes `2` as an argument and redirects standard output |
| `2>&1`, `>&2`, `&> f` | `>[2=1]`, `>[1=2]`, `> f >[2=1]` | `2>&1` is a syntax error. `&> f` runs the command in the background |
| `a 2>&1 \| b`, `a \|& b` | `a >[2=1] \| b`; standard error alone, `a \|[2] b` | |
| `/dev/stderr`, `/dev/stdin` | `/fd/2`, `/fd/0` | |
| `cmd <<EOF` ... `EOF`, `<<<` | `{echo line1; echo line2} \| cmd` | No here documents |
| `<(cmd)`, `>(cmd)` | `<{cmd}`, `>{cmd}` | |
| `else`, `elif` | `if {c1} {a1} {c2} {a2} {otherwise}` | No keywords, and each `{` on the line of its `if`, `for` or `while` |
| `case $x in a*) ...;; esac` | `if {~ $x 'a*'} {...} {~ $x '*c'} {...} {...}` | `~ value pattern ...` is true if any pattern matches |
| `[ "$a" = "$b" ]`, `[ -z "$a" ]` | `~ $a $b`, `no $a` | `~ $#a 0` also tests for an empty list |
| `while true`, `break`, `continue` | `while {} {...}`, `raise break`, `raise continue` | |
| `f() { ...; }`, `function f` | `fn f {...}` | Arguments are `$1`, `$*`, `$#*` |
| `return 3`, `local x=1`, `shift` | `status why`, `x := 1`, `${tl $*}` | No `return` or `shift`. `subfn` defines `${f args}` |
| `x="a b"`, `x=a b` | `x = 'a b'`, `x = a b` | The second is a list of two |
| `${x}text`, `$x.c` | `$x^text`, `$x.c` | `${x}` calls a builtin named `x` |
| `${x:-def}`, `${x%.c}`, `${#x}` | `if {no $x} {x = def}`, `basename $x .c`, `${len $x}` (after `load string`) | `$#x` is the number of words |
| `${a[1]}`, `"${a[@]}"` | `${index 1 $a}`, `$a` | `$a(1)` is the whole list and then `1` |
| `{a,b}.c` | `(a b)^.c` | No brace expansion |
| `*` leaving dot files out | nothing to do | `*` matches them |
| `"$x"` to keep a value whole | `$x` | A variable is never split again or globbed |
| `eval "$cmd"` | `c = {echo hi}; $c` | A block is a value |
| `(x=1; ...)` to keep a change in | `{x := 1; ...}` | `@{x = 2}` changes the caller's `x`: `/env` is shared |
| `set -e`, `set -x` | `sh -e script`, `sh -x script` | |
| `trap '...' EXIT` | `rescue '*' {handler} {body}` | |
| `cmd --flag=x`, `echo a = b` | `cmd '--flag=x'`, `echo a '=' b` | Any bare `=` is assignment syntax, and a syntax error stops the script there |


## Here and not on Unix

Worth knowing before a pipeline is given up on:

- `read -o offset n < file`: so many bytes from an offset, one read.
- `getlines {cmd}` (sh-std): `cmd` for each line of input, in `$line`;
  `apply {cmd} a b c` for each argument, in `$1`.
- `` `{cmd} ``, `"{cmd}`, `<{cmd}`, `>{cmd}`, `|[2]`: output as a
  list, as a string, as a file to read, as a file to write, and
  standard error into a pipe.
- `${re s regexp replacement text}` and `match` (sh-regex),
  `${expr ...}` (sh-expr), `${split : $x}`, `${join , $x}`,
  `${index n $x}`, `${hd $x}`, `${tl $x}`, `${pid}` (sh-std):
  values without a process.
- fs(1): walk, filter, compare and copy trees (`fs print`,
  `fs size`, `fs write`).
- `du -an`, `du -nt`: every file's name, or name, time and size.
- `timestamp`: stamp each line with the milliseconds since it began.
- `stream [-b n] file`, `zeros bsize n`, `getline -n n file`: copy in
  reads of a set size; so many zero bytes; a file's first lines.
- `mc`, `lc`: columns; `freq`: a count of each byte; `tokenize string
  delims`; `unicode 41-43`; `calc`, `fc`: arithmetic.
- `tarfs`, `memfs`, `ramfile`: an archive, a scratch tree or one file,
  mounted.
- `pipefile -r cmd -w cmd file`: a filter in front of a file
  *(source)*.
- `post name dir &`: a tree other name spaces can mount.
- `ns`: what this name space is made of; `whatis name`: what a name
  means to the shell.
- `os cmd`: a host command, hosted only.
- `newer a b`, `ftest`, `ntest`, `no`, `~`: tests that are commands.
