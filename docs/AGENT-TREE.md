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

## How an agent is made (stage 2)

    parent's tool server (tools9p)            the agent's own name space
      /tool/agents/new  <- "tools=.. paths=.."    /tool        its tools9p
        checked as provision is (delegation)      /mnt/toolctl its control plane
        id reserved under the limits              /mnt/veltro  its harness, operator view
        a process with FORKNS:  ------------->    /mnt/agent   its harness, client view
                                                  posted: #sagent.<tree>.<id>/fs  (client)
                                                          #sagent.<tree>.<id>/ctl (operator)
      a call of the agent tool: each child's
      fs mounted at /tool/agents/<id> before
      NODEVS (no confined process can attach #s<spec>)

- **A name space of its own.** The agent's tool server is at `/tool`
  and its harness at `/mnt/veltro`, in a process that forked its
  parent's name space; nothing of it is in the parent's or the
  presenter's. Names do not collide between agents or trees, and no
  empty mount-point directory is left in the root.
- **Posted, not mounted.** The parent's calls and the presenter reach
  an agent through `#s`, which a process that has given up its devices
  cannot attach: an agent's tools cannot open another's operator view.
  The views pass through an export from the agent's process
  (`EXPASYNC`), as post(1) serves a directory.
- **The workspace is the root's.** An agent's tool server is given its
  root's activity id: it works in the root's scratch, its writes are
  staged in the root's overlays and promoted (or discarded) with the
  root's, and its windows and approvals belong to the root's tab. Its
  id is a name in the tree, not a key for state of its own; what is its
  own (its sessions, its tool server, its mounts) goes with its process.
- **Closing is killing the process tree.** Everything an agent is runs
  in processes descended from its own, its agents' included, so
  `killtree` ends the subtree; the tree's records of it are taken out
  first. The posts go with their processes.
- **A parent is told of a turn it did not wait for.** veltrosrv serves
  `event` (both views): `<session> working|blocked|done|closed`, a read
  waiting for the next. The agent's process follows its harness's and
  passes each line to its parent's tool server, which posts it on
  `/tool/event` as `agent <id> <session> <what>`. The agent tool's
  `send` writes `notify <id>` to `agents/ctl` first and `ask` and `wait`
  write `quiet <id>`: when a turn the parent did not wait for ends, a
  parent that is itself an agent gets a harness note in its sessions
  (its harness is `/mnt/veltro` in its name space by construction); a
  root's presenter reads `/tool/event` (stage 4).
- **The delegation tool is `agent`** (new, ask, send, wait, close,
  list), a thin client of `/tool/agents`; only its calls have that
  directory. Its tool directory is `/tool/agent`, so the agents'
  directory is `agents`.

## Recursion and its limits

Authority is bounded by construction: a child's budget is what it was
given, and its tools come through its own tool view. Quantity is not
authority, and a name space cannot bound it, so it is bounded by limits
the user sets:

- agents alive in one root's tree, in all;
- children alive under one parent.

**No limit is hardcoded.** tools9p serves them as values: read
`/mnt/toolctl/agents/limits` (an agent's delegation call reads its own
at `/tool/agents/limits`), set with `limit <name> <n>` written to
`/mnt/toolctl/ctl`, live (a change applies to the next agent made). A
root reads its first values from `lib/veltro/limits`; with none set, no
agent is made, and the refusal says how to set them. The values there
(16 in a tree, 4 under one agent) are a starting point, to be measured. No depth counter: depth is
who is given the delegation tool, and the total bounds the cost whatever
the tree's shape.

To do later: wm/settings gets a panel for these limits (and the other
agent settings), as a client of the same files. veltrosrv's call
timeouts are still constants (150 s a call, ten minutes for a tool that
waits on a model or an agent, `agent` among them); they become values of
its `ctl` in stage 6.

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
   subtrees, tells a parent of a child's end in its tool view: done,
   `tests/host/agent_tree_test.sh` (46 checks, three runs in a row).
   Found on the way: the harness kept a timer process per tool call and
   per model read for its whole timeout after the answer (150 s or ten
   minutes), which an agent waiting on children multiplies; a timer now
   ends within a second of its answer (the session cannot kill it: it
   runs where `/prog` is not).
   Then the count and limits moved out of a Limbo object every tools9p
   of the tree shared (which only one VM can share) into files: each
   agent's tools9p holds its parent's `tree` file open for its life,
   and its requests pass up to the root; what it reserved goes back
   when the descriptor goes.
3. One delegation tool: done. `spawn` and `subagent.b` are gone, with
   their tests (the guarantees they pinned, a budget tool refused and a
   child ended with its maker, are `agent_tree_test.sh`'s); `agent` is in
   the boot budget and the prompts, with a documentation file, an nsaudit
   manifest and rule (`AGENT_INHERITANCE`), and `type=<role>` for an
   agent's persona (veltrosrv `-P`). Left behind, by decision: spawn's
   `at=`/`every=` scheduling (a scheduler is something else that writes
   to an agent's `input`, made when it is wanted), its `model=`,
   `temperature=` and `thinking=` (the model is the server's), and
   `shellcmds=`. Each agent's harness writes its provenance records
   under `child=agent.<tree>.<id>`. `nsconstruct->restrictchildns` and
   its tests (`veltro_child_test.b`, part of
   `vision_capability_test.b`) now serve no tool: stage 6. The side
   files belong to `task` and provision, which stage 4 replaces.
4. lucibridge as presenter: one approver, promote as an operator write.
   First part done, `tests/host/lucibridge_treegate_test.sh`: a call
   waiting for approval anywhere in a tree is asked about in the root's
   tab. Until now nothing read a child's `approve` (its sessions are
   gated, as every session is), so its gated call, and its maker, waited
   for ever. A `blocked` event is passed up the `tree` files to the
   root's tools9p, which gives it on its `event` with the agent's posted
   name; lucibridge mounts that agent's operator view in its own name
   space, asks, and writes the answer. One dialogue at a time, the turn's
   and the tree's alike; between the root's turns the user's next words
   are the answer, as in a turn.
5. Remote: export, mount, grant; nsaudit's rule for agent grants.
6. Cleanup: nsconstruct's name lists and `restrictchildns`,
   schema-driven `toolargs`, the documents.
