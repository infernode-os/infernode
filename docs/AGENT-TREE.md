# Agents as processes: the agent tree

Status: design, being implemented in stages. This note is the working
record of the decisions; when the work is done its substance moves to
docs/VELTRO.md, appl/veltro/SECURITY.md and the manual pages, and this
file goes.

## The idea

An agent is a process with a name space, started when asked for and gone
when closed: a narrowed tool view (tools9p's `/tool.N`) and a harness
(veltrosrv) over it. A sub-agent is an agent whose parent made it, so
delegation is recursive the way processes are: a child holds exactly what
its parent gave it, a child not given the delegation tool cannot delegate,
and closing a parent closes its subtree. There is one agent loop
(veltrosrv) and one way to make an agent (tools9p's provisioning, the one
place that checks a request narrows).

Talking to an agent is reading and writing its files, on this machine or
another: a remote agent is its owner's export of the agent's client view,
mounted and granted like any path.

## What replaces what

| Today | Becomes |
|-|-|
| `subagent.b`, a second loop with no per-call restriction and no gate | gone: a spawned child is an agent |
| `spawn` and `task` | one delegation tool over `/mnt/agent` |
| `/tmp/veltro/tasks/<key>.N` side files, label-diffing `/mnt/ui/ctl`, `/n/dashboard` writes | the brief is the first `input`; settings go to `ctl` |
| tools9p `provision` starting tools9p.N and lucibridge | provision makes an agent: a tool view and a veltrosrv |
| a lucibridge per task, owning its agent | one presenter for root agents; children have no tabs |
| `[task-event]` written into activity 0's input as the user | a parent hears of a child's end from its own tool view, as a harness note; the report is read from the child's `text`, as a tool result |
| `veltro`, lucibridge and Xenith's Agent each starting and watching a harness | one way to start an agent; the three are its clients |
| name lists refusing `/mnt/veltro`, `/mnt/llm`, ... ; `gatedtool`; `EFFECTTOOLS` | the operator view is in no agent's name space; a tool is gated because it exports `effect()` |

## veltrosrv's two views

One server, two attach names. The client view has no operator files in
it, by the tree it serves, not by a check.

    client view (aname "")           operator view (aname "ctl") adds
        new                              S/approve   gated calls; allow|deny
        S/input text log status          S/note      harness-framed text
        S/ctl  cancel | close            S/ctl       gate, role, maxsteps

Words written to `input` through the client view are another agent's;
through the operator view, the user's. The server heads them so.

## Recursion and its limits

Authority is bounded by construction: a child's budget is what it was
given, and its tools come through its own tool view. Quantity is not
authority, and a name space cannot bound it, so it is bounded by limits
the user sets:

- agents alive in one root's tree, in all;
- children alive under one parent.

**No limit is hardcoded.** tools9p serves them as values: read
`/mnt/toolctl/limits`, set with `limit <name> <n>` written to
`/mnt/toolctl/ctl`, live (a change applies to the next agent made). The
defaults are a starting point, to be measured. No depth counter: depth is
who is given the delegation tool, and the total bounds the cost whatever
the tree's shape.

To do later: wm/settings gets a panel for these limits (and the other
agent settings), as a client of the same files.

## What the history says to guard against

- Authority grown at a delegation point (INFR-405, INFR-486): a child
  gets what is named, and nothing holds "the budget" on the way.
- Agents breaking each other through shared names (one `/mnt/veltro` for
  every bridge; shadow directories swept; activity numbers reused with
  their files): per-agent state under the agent's own id, removed with
  it, ids not reused in a session.
- Models re-creating or polling what they are waiting for (INFR-389,
  INFR-390): waiting is a blocking read of the child's `text`.
- NEWNS near a starting file server (postmortem 2026-05-17): starting a
  veltrosrv inside tools9p is tested first.
- A tool view that was a snapshot of the tools at the start: a child's
  view is live.

## Stages

0. Baseline: done. 16 agent tests, 293 checks, pass on clean HEAD; the
   gate test passed 7 more times, 2 under load. A harness starts in
   40-80 ms; a turn costs the same through veltrosrv as through spawn.
1. veltrosrv: the two views, `note`, input provenance, gating by
   `effect()`: done, `tests/host/veltrosrv_views_test.sh`. The view is a
   bit of every qid path, set at the attach and kept by every walk. A
   tool is gated because its module exports `effect`; every module under
   `/dis/veltro/tools` is looked at before the restriction (start stays
   at 55-65 ms), and a call of a tool that was no module then is refused.
   Found on the way: tools9p's own `TOOL_PATHS`, a hardcoded list of the
   tools there are (stage 6).
2. tools9p: provision makes an agent (veltrosrv, not lucibridge),
   allocates ids, binds children into the parent's calls at
   `/mnt/agent`, posts each agent for the presenter, the limits, closes
   subtrees, tells a parent of a child's end in its tool view.
3. One delegation tool; `subagent.b` and the side files go.
4. lucibridge as presenter: one approver, promote as an operator write.
5. Remote: export, mount, grant; nsaudit's rule for agent grants.
6. Cleanup: nsconstruct's name lists, schema-driven `toolargs`, the
   documents.
