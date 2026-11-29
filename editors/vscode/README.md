# Limbo for VS Code

Support for Limbo®, the programming language of the Inferno® operating
system and of [InferNode](https://infernode.io), its 64-bit distribution.

**Made by the InferNode project ([infernode.io](https://infernode.io)).**
Its source is in [`editors/vscode`](https://github.com/infernode-os/infernode/tree/master/editors/vscode)
of the InferNode repository. Report problems there.

## What it does

- **Highlighting** for `.b` sources and `.m` module interfaces, covering
  every keyword the native compiler knows, radix constants (`16rFF`),
  raw strings, and `\u`/`\U` escapes. Some languages share the `.m`
  suffix (Objective-C, MATLAB, Mathematica). A `.m` file is treated as
  Limbo only when its text is Limbo, i.e. it has `Name: module` or
  `implement Name;`.
- **Errors as you type.** The tree's own native `limbo` compiler checks
  the buffer, so errors show before you save. They land on the token or
  name they are about. An error in an included file shows up in that
  file and also at the `include` line that pulled it in. Checking never
  writes a `.dis` file where the runtime would load it.
- **Compile and install** (`Limbo: Compile and Install to Module Path`)
  runs `tools/compile-limbo.sh`. It compiles the file to the path its
  module's `PATH` constant names, so `emu` loads the new code. Errors go
  to Problems.
- **A `$limbo` problem matcher** for your own tasks (`mk install`, for
  example).
- **Snippets** for a command module, `load`, `alt`, `spawn`, a list
  loop, an exception handler, and a unit test in the `testing.m` style.

## What it needs

An InferNode (or Inferno) tree with its native tools built:

```sh
./makemk.sh
export ROOT=$PWD PATH=$PWD/$(uname -s | sed s/Darwin/MacOSX/)/$(uname -m | sed 's/x86_64/amd64/;s/aarch64/arm64/')/bin:$PATH
for d in lib9 libbio libmath libmp libsec limbo; do (cd $d && mk install); done
```

[QUICKSTART.md](https://github.com/infernode-os/infernode/blob/master/QUICKSTART.md)
covers the full build. The extension finds the tree as the nearest
directory above the file that holds `module/sys.m`, or through `$ROOT`
or `limbo.root`. It uses the compiler the tree built for this machine,
for example `MacOSX/arm64/bin/limbo` or `Linux/amd64/bin/limbo`.

## Settings

| Setting | Default | |
|---|---|---|
| `limbo.root` | | The Inferno root. Empty: `$ROOT`, then the nearest directory above the file with `module/sys.m`. |
| `limbo.compilerPath` | | The native compiler. Empty: the tree's own build for this host, then `limbo` on `PATH`. |
| `limbo.includePaths` | `[]` | More `include` directories. Searched after the file's own and before `module/`. |
| `limbo.check` | `onType` | `onType`, `onSave` or `off`. |
| `limbo.checkDelay` | `500` | Milliseconds after typing stops before a check. |
| `limbo.warnings` | `true` | Report warnings (`limbo -w`). |

## Coming next

Running and testing against a live `emu`, and debugging through
`/prog/n/dbgctl`, are planned. Follow
[infernode-os/infernode](https://github.com/infernode-os/infernode) for
progress.

## Notices

Inferno® Operating System, originally by Bell Labs (Lucent), then Vita
Nuova Holdings. InferNode is a fork of it by infernode-os.

Inferno and Limbo are registered trademarks of Vita Nuova Holdings
Limited in the USA and other countries. They are used here only to name
the language this extension supports. This extension is not made or
endorsed by Vita Nuova. InferNode™ and its logo are trademarks of Peter
Finn.

MIT licensed. See [LICENSE](LICENSE).
