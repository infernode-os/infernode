---
name: New Service / Tool Proposal
about: Propose a new 9P service, Veltro tool, or file interface — design review before code
title: 'proposal: '
labels: design
assignees: ''
---

<!--
The file interface IS the design. A sketch is reviewed in minutes;
code is not. See docs/DESIGN-PRINCIPLES.md ("Proposing a new service or
tool") for what good answers look like.

This form is for a file server, a new interface other programs will
load, anything left running, and anything an agent will reach. A
command (a filter), or one more module behind an interface that exists,
is not a service and needs no proposal: write its manual page and show
it. If that is what you have, do not fill in a tree below to make it
look like a service.
-->

## Composition tried

Before new software: which existing name spaces (mount, bind, export,
cpu), commands and pipelines, and Limbo modules (and the interfaces this
could be one more module of) you composed to do this,
what you measured it against, and where it fell short; or why no
composition can do it. See "Compose before you write" in
docs/DESIGN-PRINCIPLES.md. If the composition does the job, there is
nothing to propose.

## What it does

One paragraph: the capability this adds, and who consumes it (users,
other services, agents).

## Namespace sketch

The tree you intend to serve, each file's read/write behavior, and an
example shell session:

```
/mnt/example/
    ctl            # write: 'verb args...'
    status         # read: 'ok ...'
    ...

; cat /mnt/example/status
ok 3 items
; echo refresh > /mnt/example/ctl
```

## Why a server, and what stays running

What it holds that a command or a module could not: state between
calls, control, several readers at once, a late joiner, another machine.
If it is started at boot or left running: what it holds that a command
run when wanted, a file, or a server started by the mount that uses it
would not. See "Take the lowest level that does the job" and "A daemon
is a smell" in docs/DESIGN-PRINCIPLES.md.

## Pieces

The jobs the new software is cut into: which already exist, which are
commands (filters), modules or a server, and what stands between them
(a pipe, or files bound in). See "Write programs that compose" in
docs/DESIGN-PRINCIPLES.md.

## Placement

`/mnt/<app>` (we author the schema) or `/n/<source>` (foreign tree
imported intact) — and why. See docs/NAMESPACE-LAYOUT.md.

## Composition

- Which existing services it composes with (audit, factotum/secstore,
  venti, wallet, plumber, ...), and how.
- What it deliberately does NOT do (scope boundaries).

## Agent exposure

If agents will reach this service:

- Which files are grantable to an agent, and which are control-plane
  and must never be bound into an agent namespace.
- Does any grantable file pair a sensitive read with egress? (It must
  not — see the invariants in appl/veltro/SECURITY.md.)
- Effectful operations: where is the proposal/commit split?

## Where it runs, and dependencies

Limbo, a host service over 9P (local or remote), a builtin C module, or a
kernel/emulator device, and why not a safer rung ("Where the code runs").
Any third-party dependency: the alternatives tried, whether it ships, how
it is pinned, and why it is worth the risk ("Dependencies are a decision").

## Trade-offs for the maintainer

Each tension the rules do not settle (isolation vs portability, whether a
shortfall justifies new code, a dependency): the options and what each
costs.

## Data formats

Confirm reads/writes are text per docs/9p-data-conventions.md, or
state exactly where JSON crosses an external boundary and why.

## Test plan

- Limbo unit tests (logic)
- `tests/inferno/` sh test (namespace contract)
- `tests/host/` integration (only if the host boundary matters)
