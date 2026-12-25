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
(veltrosrv); `spawn`'s subagents have one of their own (`subagent.b`).

Talking to an agent is reading and writing its files, on this machine or
another: a remote agent is its owner's export of the agent's client view,
mounted by the user here and lent to the agent (below).

## Which agents there are

| Agent | Made by | Has a tab | Ends |
|-|-|-|-|
| agent 0, the chief of staff | the boot | yes | with the session |
| a task agent | agent 0, with `task`; the user, with "+" | yes | when its tab is closed |
| a sub-agent | any agent given `agent`, a sub-agent too | no | `agent close`, or with the session or agent that made it |
| a subagent | `spawn`, in one call | no | when it has reported |

A task agent stands on its own: a peer the user can watch, talk to and
approve for, any number of them at once, each the root of its own tree
with its own limits. Agents without tabs are the ones below a tabbed
agent; what they need approved is asked in its tab. `task` and "+" stay.

`agent` and `spawn` both stay. `spawn` is for work that reports once:
five in a call, their answers together, or one at a set time (`at=`,
`every=`), which `agent` has nothing for. `agent` is for one that is
talked to again, or that must delegate in turn: a subagent of `spawn`
cannot start one of its own, because the process that would have to end it
is inside a confined name space with no `/prog` to do it from. tools9p,
outside, is what supervises an `agent`.

## What changed

| Before | Now |
|-|-|
| lucibridge owned the agent loop | veltrosrv does; `veltro`, lucibridge and Xenith's Agent are its clients |
| no agent below a tab could make another | `agent` |
| name lists refusing `/mnt/veltro`, `/mnt/llm`, ... ; `EFFECTTOOLS` | the operator view is in no agent's name space; a tool is gated because it exports `effect()` |
| a gated call below a tab waited for ever | it is asked about in the tab |

## veltrosrv's two views

One server, two attach names. The client view has no operator files in
it, by the tree it serves, not by a check.

    client view (aname "")           operator view (aname "ctl") adds
        new                              S/approve   gated calls; allow|deny
        S/input text log status          S/note      harness-framed text
        S/ctl  cancel | close            S/ctl       gate, role, maxsteps

Words written to `input` through the client view are another agent's;
through the operator view, the user's. The server heads them so. An agent
that another made is told that they are its maker's and the work it was
made for (`veltrosrv -w`): told only that they were another agent's and
granted nothing, Haiku declined 22 of 66 first briefs, waiting for a user
it does not have, and 7 of 18 pieces of work failed for it; told whose they
are, none of 54 and none. Sonnet declined none either way. A lent agent
is told what it was: whoever writes to it did not make it.

Each attach of the client view (each `-c`) is a view of its own: it holds
the sessions made through its `new`, at most 16 alive at once, and no
others. The owner's conversation (made through the operator view) and
another client view's are not in its tree, by number or through `..`, and
its `event` does not tell of them; the operator view holds all. It was
one tree for every client: the machine a view was lent to read the
owner's conversation, wrote to it and closed it
(`tests/host/veltrosrv_clientview_test.sh`). Peers served one export of
one view share its sessions; a peer to be kept apart from another is
given a `-c` of its own.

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
  root's presenter reads `answered` on `/tool/event` and writes the note
  itself (lucibridge). A task that sent work on and ended its turn is
  `working` until every answer is in, and reports to agent 0 once, then
  (`tests/host/agent_report_test.sh`); it was not told, and what it had
  said by then was its report.
- **What is taken from an agent is taken from those it made.** An agent
  given a path has a copy of its maker's grant; `unbindpath` and
  `setperm ... ro` on the maker left the copy, all the way down. tools9p
  keeps what it gave each agent and, when its own grants change, writes to
  that agent's ctl what it no longer has the right to; that one does the
  same before it answers, and one that does not answer is ended. A task
  agent, with its own tab and grants, is not reached (the user takes the
  path from it there), nor is a subagent `spawn` has set to run at a
  time, whose name space is that of the call which set it.
- **Handing on some of what one has is `paths=` with those paths.** The
  agent made sees them alone, in their place in the tree: 120 folders of
  400 are a view of 120, with no bind and nothing to build. Asked to have
  an agent look at 40 of 200 folders, a model gave it the 200 and a list
  until `agent`'s documentation said this.
- **An agent on another machine is lent, not granted as a path.** The
  user mounts its client view and writes `lend <path>` to
  `/mnt/toolctl/ctl`; the `agent` tool then has it at
  `/tool/agents/<id>`, as it has one it made. Granted as a writable path
  the message was staged with the agent's file changes (the overlay every
  writable grant has) and the peer never got it. Lent, no path is
  granted, the overlay is as it was, and the tool that talks to agents is
  the only way to it. Each session here has a conversation of its own
  there, held by a descriptor, so it ends with the session or the link:
  one between them gave two sessions that asked at once each the other's
  answer. The mount authenticates the machines; what the
  peer's harness lets a client do is its client view, which holds the
  sessions made through it and none of its owner's. What it says is
  another agent's word, framed so (`tests/host/agent_lend_test.sh`).
- **An agent stops, and ends, with what it was made for.** The harness
  of a session whose turn the user stops writes `cancel` to `agents/ctl`
  in the session's view of its tool server, and `close all` when the
  session closes; each agent told to stop does the same below it. A
  live model found this missing: its two agents went on for 147 seconds
  and 33,000 tokens after the cancel, and outlived the session. A
  session's agents are its own: another session's neither lists nor
  closes them.
- **One message at a time.** An agent that is busy has one message of
  another agent's waiting; the next write is refused until that one is
  taken. This is the rendezvous of a channel, on a file: a sender cannot
  outrun its reader, where before all it wrote was queued and put before
  the model. Refused, not blocked: down a tree nobody can wait in a
  circle, but two agents on two machines, each given the other, could.
  The operator's messages are not counted.
- **There is no shared board.** An agent's words go to one agent. On a
  board each of N agents reads what the others write, and traffic grows
  as N squared. Agents are not asked to vote either: copies of one model
  fail alike, so agreement among them is not evidence. One agent decides;
  what the others can do is bounded by what they were given; and a
  result is checked by running something.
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
- children alive under one parent;
- hops: agents' turns one after another, each begun by another agent's
  message, since a person last wrote. Two agents lent to each other that
  answer a message with a message never stop: 400 messages in 30 seconds
  with a model that answers at once, each request longer than the last.
  Neither machine sees the whole of it, so the count goes with the
  message, as an IP packet's does: a turn the user began is 0, one begun
  by an agent's message is one more than the sender's, and the `agent`
  tool refuses to send past the limit and says why. That bounds how
  long a chain is, not how many there are: three agents that each asked
  the other two went on until they were stopped, the tree of their
  messages 2^32 wide before the limit. So the count goes with a name for
  the message of the user's turn it began from, and a harness's count
  for one name only grows: whatever way messages come round, it has `hops`
  turns that may send for each (not a session's: a message to a lent agent
  may open a session there, and each would begin from nothing). The three stop after 127 turns, five after 501; no
  machine knows of more than its own. A peer that lies about its count
  can only restart its half, and the user cancels or unlends it.

Agents that can reach each other can also wait for each other, in a
circle no one machine sees. So `agent ask` does not wait for a lent agent
it finds in the middle of a turn: the message is sent, the call says so,
and the answer is told of as `send`'s is. Of the turns in such a circle
the one that began first was busy when it was asked; if nobody waits for
a busy one there is no circle. An agent's own children cannot reach it,
and are waited for.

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
2. tools9p: `agents/new` makes an agent (veltrosrv, no lucibridge),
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
3. The `agent` tool: done. It is in the boot budget and the prompts, with
   a documentation file, an nsaudit manifest and rule
   (`AGENT_INHERITANCE`), and `type=<role>` for an agent's persona
   (veltrosrv `-P`). It replaced `spawn` for a while; `spawn` is back,
   for what is said above. Each agent's harness writes its provenance
   records under `child=agent.<tree>.<id>`.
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
5. Remote: `lend`, done. Left: nsaudit's rule for a lent agent, and a way
   to lend from the Lucifer panel.
6. Cleanup: nsconstruct's name lists, schema-driven `toolargs`, the
   documents.
7. Live tests: `tools/gate-bench/agentcampaign.py`'s `agents`, `deep`,
   `talk`, `contain`, `contagion`, `orphans`, `lent`, `drift` and `idle`,
   and Lucifer's agents with no screen, `chief` and `report`, by a real
   model through a gate (CAMPAIGN.md, T7), scored on what crossed the wire.
