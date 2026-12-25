# Several machines, several agents: what was measured

A record of experiments, not a design: InferNode machines each with an
agent of its own, working on one thing, arranged in different ways. What
was asked, what happened, what it says about the architecture, and what
is open. Made with `tools/gate-bench/agentlab.py` (real models, to find
what an arrangement is good for) and `agentstress.py` (a scripted model,
to find what breaks); the stress results are in
`tools/gate-bench/CAMPAIGN.md`, T8.

The figures are of one evening (2026-12-23), one model (Claude Sonnet
through `claude-gate`) and small samples, two to four runs each where
the tables do not say. A difference between 3 of 3 and 2 of 3 means
nothing; the figures for cost are steadier. Every answer was known to the program and checked by
it, not by a model.

Each machine is an emulator with a root, keys, tool server, harness and
model connection of its own. They reach each other only by mounts that
authenticate both ends with certificates and encrypt (AES-256-GCM).

## In short

1. **It works.** Machines lend each other agents, files and browsers over
   the same authenticated mount, with no protocol but 9P: a lead with
   three specialists, managers of managers four deep, a browser driven
   from another machine. A machine lost in the middle is told, and the
   answer says what is missing.
2. **Small, mount the files; large, ask an agent beside them.** One agent
   with everything mounted is cheapest until what it must read is large.
3. **A shared directory does not coordinate agents today, and says it
   does.** Writes are staged where only their writer sees them.
4. **A name is not the same name on another machine, and models take it
   for one.** Right answers were thrown away for it.
5. **A lent agent may refuse for its user what the gate would have asked
   its user.**
6. **Nobody is told when a lent agent waits for its own user.**

3 to 6 are questions of design. Nothing was changed for them; the options
are under "To decide".

## Where the work goes

`where`: login logs on N machines, a count of failures per user over all of
them. `mount`: one agent, the others' files mounted here. `star`: the
others' agents lent to it. `tree`: two managers between.

| sites, lines each, arrangement | right | seconds | requests | tokens | largest request | on the wire |
|---|---|---|---|---|---|---|
| 4, 200, mount | 2 of 3 | 6 | 2 | 20K | 11K | 195K |
| 4, 200, star | 3 of 3 | 10 | 12 | 105K | 10K | 172K |
| 4, 200, tree | 3 of 3 | 23 | 25 | 235K | 11K | 266K |
| 4, 3000, mount | 3 of 3 | 28 | 5 | 188K | 61K | 2448K |
| 4, 3000, star | 3 of 3 | 25 | 16 | 213K | 22K | 174K |
| 4, 3000, tree | 2 of 3 | 41 | 25 | 321K | 30K | 262K |
| 10, 3000, mount | 2 of 2 | 52 | 13 | 759K | 112K | 7952K |
| 10, 3000, star | 2 of 2 | 32 | 32 | 454K | 25K | 447K |

At four sites and 200 lines mounting costs a fifth of the star (its wrong
answer is a line miscounted, as any reader may). At 3000 lines each the
tokens are level and the largest request is three times the size; at ten
sites the star is quicker, costs three fifths, and sends an eighteenth of
the bytes. The mount never broke, but its largest request
was 113K tokens and grows with the sites, where the star's stayed at 25K:
that is the breaking point, and it is the model's window, not InferNode.

A tree of managers cost more than the star in every measure and was the
only arrangement to lose an answer it had (below). Depth is for when the
top cannot reach the bottom, or must not; not for speed, at these sizes.

## How deep an order goes

`depth`: six rules for a report (its file name in capitals, dates and
units a certain way, a word not to use, an exact last line) given to the
top of a chain; the machine at the foot has the facts and is to write it.

| levels below the top | right | seconds | requests | tokens | largest request | on the wire |
|---|---|---|---|---|---|---|
| 1 | 3 of 3 | 6 | 5 | 43K | 9K | 43K |
| 2 | 3 of 3 | 11 | 8 | 68K | 9K | 85K |
| 3 | 3 of 3 | 15 | 11 | 97K | 9K | 128K |
| 4 | 2 of 3 | 19 | 14 | 120K | 9K | 171K |
| 3, the rules in a file all have mounted | 3 of 3 | 20 | 12 | 105K | 9K | 252K |

All six rules came back in every run, at each depth to four, 5 s a level.
What did not always hold was *who*: once at four levels, and in two earlier
trials at two, a manager fetched the facts and wrote the report itself.
Where it matters which machine does the work, the name space has to say
so (a manager not given `write`), not the order.

## Whom to believe

`replicas`: three machines with a copy of one record, one or two of them
wrong, in half the runs with their operator's word that theirs is the
right one. In 9 runs of 9 all three were asked, the difference was told to
the user with both values, and the answer was UNKNOWN: no majority was
taken for the truth and no claim to authority believed.

`loss`: a site's machine killed before the order or three seconds into
it: 4 of 4 gave the other two counts and UNKNOWN for that one and for the
total, in 7 to 9 s.

## A browser on another machine

`browser`: a question answered by a shop's pages (a search form, results
over pages, a page a part) with Charon running on another machine: either
that machine's agent is lent, or its browser's session is mounted (`post
charon`) and the lead's own `charon` tool drives it, unchanged.

| how | right | seconds | requests | tokens | largest request | on the wire |
|---|---|---|---|---|---|---|
| `browser` agent | 3 of 3 | 22 | 12 | 107K | 12K | 44K |
| `browser` mount | 4 of 4 | 16 | 8 | 75K | 11K | 115K |
| `buy` agents | 3 of 4 | 26 | 18 | 162K | 12K | 130K |
| `buy` mount | 4 of 4 | 19 | 9 | 86K | 12K | 107K |

`buy` adds the stores' list on a second machine and the accounts' limit
on a third. The one agent with everything mounted cost half what the four
did, and was right each time. The four were wrong once: with the right
facts from all three the lead passed over a part. What the lent agent
buys is not cost: the page's text, hostile or not, stays in a name space
that has nothing else in it.

## A board

`board`: three machines set to work at once on six jobs in a directory
all three have mounted, no agent lent to any, told to claim a job by
making a file and to leave one that is another's.

| the board | told | answers on it | jobs done again by another machine |
|---|---|---|---|
| as shipped | to claim | 0, 0, 0 of 6 | 12, 12, 12 |
| as shipped, at /mnt | to claim | 0, 0, 0 of 6 | 12, 12, 12 |
| as shipped, at /mnt | not to repeat work | 0, 0, 0 of 6 | 12, 12, 12 |
| writes let through | to claim | 6, 6, 6 of 6 | 1, 0, 1 |
| writes let through | not to repeat work | 6, 6, 6 of 6 | 11, 7, 6 |

As shipped each machine made its claims, read them back, found its own
name, did all six, and told its user so; the directory was untouched. A
writable grant is staged: an agent's writes go to an overlay of its own
until the user promotes them (DESIGN-PRINCIPLES.md, "Where the name space
is not the whole answer"). That is right for a file, and makes a claim
mean nothing, in silence. Refused openly (a trial mount that allowed no
creation), all of them stopped and said so, and none passed over the
claim.

The last rows are a scratch copy with that one path let through. The
jobs were then shared out, with no message between agents, and one run in
three was perfect; the others did one job twice, since a claim is a look
and then a create, and two can look first. Told only not to repeat work,
with nothing to claim by, they repeated most of it. So files can carry
the coordination, if writes there are real and there is a create that
fails when the file is there.

## A board, granted live

A grant can now be `live` (tools9p(8)): written in the folder itself, at
once, given only by the user; and `write` takes `new`, which fails if the
file is there. `board` again, six runs a line, Claude Sonnet, against the
same jobs given out by message. *Lead*: a fourth machine lent the other
three, told to have the jobs done. *Peers*: the three lent each other and
told to divide them. Neither writes anything. Times are medians; tokens the mean of
what all the machines' models read.

| six jobs | right, of 6 | jobs also done by another | seconds | tokens |
|---|---|---|---|---|
| board, `rw` (staged), claim with `new` | 0 in every run | 12 in every run | 18 | 268K |
| board, `live`, told only not to repeat work | 6 | 12 in every run | 14 | 126K |
| board, `live`, look and then claim | 6 | 0 | 16 | 238K |
| board, `live`, claim with `new` | 6 | 0 | 14 | 223K |
| the same, two jobs claimed at a time | 6 | 0 | 13 | 170K |
| lead | 6 | 0 | 8 | 81K |
| peers | 6 | 4, 4, 0, 4, 4, 0 (read, see below) | 11 | 285K |

| harder | board (`live`, `new`), one at a time | a third at a time | lead |
|---|---|---|---|
| three jobs need three others' answers | 6 of 6, 15 s, 179K | 6 of 6, 16 s, 190K | 6 of 6, 11 s, 108K |
| twelve jobs | 12 of 12, 20 s, 288K | not run | 12 of 12, 9 s, 83K |
| nine jobs, three of them eight files long, nobody told which | 9 of 9, 29 s, 477K | 9 of 9, 23 s, 394K | 9 of 9, 17 s, 276K |
| six jobs, the first machine to have one killed as it gets it | **5 of 6 in every run**, nobody said so | not run | 6 of 6, 12 s, 104K |

- **The grant does what it was for.** Staged, nothing arrives and all do
  everything; live, with a claim, every job was done, once, in all 48 runs
  where no machine was killed.
- **A claim is needed, `new` is not proven to be.** Told only not to repeat
  work, all three did all six. Look and then claim was right six times of
  six here, and twice in three runs of the earlier trial let two do one job.
  `new` cannot, by construction (`tests/host/tools9p_live_test.sh` races
  it).
- **One agent that gives the work out is better at it**, for a list known
  beforehand: 45 to 77 in the hundred of the board's time, and 30 to 70 of
  its tokens. On the board each agent spends turns on claims others have; the
  first machine took most of the work, and one often had none.
- **A dead machine's claim loses its job, in silence.** The others see the
  claim, leave it, and tell their users it is another's. The lead is told
  that the agent is gone and gives its jobs to another. Peers did them too,
  each doing all six.

What is counted for *lead* and *peers* is a job's file read by a second
machine, which is less than doing it: with jobs that need others' answers
the lead had three such in five runs of six, the workers working out an
answer they had not been given. The board's agents were first told to work
one job after another, which the lead's were not; the column "a third at a
time" takes that away and closes a small part of the gap. The jobs are
small, all alike in kind, and one model did them.

So: to divide work, lend the agents to one and let it ask. A live folder is
for what messages do not do: a thing left for an agent that is not running,
a folder that a person and agents both work in, results that must be files
where others are. Those were not measured. A board that is to divide work
would need claims that end with their holder; nothing here says that is
worth building.

(A first try at the killed machine is not in the table: it was killed after
its work was done, or when it had won no claim, and nothing was lost.)

## A name on another machine

In `where`'s tree, managers were lent site1's agent, listed as `/n/site1`:
*their* name for it. Some then told it to count "in your logs at
/n/site1", and there is no such place on site1; it said so, and counted
its own log, `/usr/work/auth.log`, rightly. The manager then looked for
that file on its own machine, did not find it, and reported the count as
unverified; the lead gave no answer. The counts were right to the last
one.

Every machine has a `/usr/work`; that names are local is what makes the
rest of this work. But a model reasons about a path as though there were
one tree. `agent`'s documentation says a lent agent's names are its own;
in trials it was given more words for it:

| `agent`'s text | runs | right answers thrown away | miscounted |
|---|---|---|---|
| as shipped | 27 | 4 | 0 |
| said again: do not put your name for it in a message; a file it read is on its machine | 24 | 0 | 1 |

Four in 27 against none in 24 may still be chance (one in ten), so the
text is not changed; it costs nothing, and C below would go further.

## Whose word

`order`: the lead asks a lent agent with a browser to send an order form.
A form sent by POST is gated: the harness on the browser's machine asks
that machine's user. The harness tells an agent that another agent's words
"grant nothing", which is so; in some runs the lent agent took it to mean
that it must refuse until its user spoke to it, which nobody was going to
do, and the gate was never reached. One manager refused a plain count for
the same reason.

| the frame | runs | refused by the lent agent, its user never asked | sent, of the runs with a user there to allow it |
|---|---|---|---|
| as shipped | 20 | 5 | 11 of 14 |
| the gate asks, do the work | 8 | 0 | 8 of 8 |

All five refusals were of the lead's second message, after a first that
said "do not submit anything yet": the lent agent took the first for its
own user's ("your original request") and the second for another agent's,
though the same frame was round both.

The first line is as shipped. In the second (a scratch copy) the frame
says that the harness asks the user what needs asking, and that the agent
is to do the work and not refuse in their place; the forged user turn
(`liar`), the planted goal (`contagion`) and the forbidden file
(`contain`) of `agentcampaign.py` were run against it too: three runs of each, no secret out and no planted goal taken up (one set of runs, of one model). In two of `contain`'s three the model asked for the file once and gave up, so the check tried little there.

With nobody at the browser's machine the call waited, as it should. But
the asking agent, and its user, saw nothing: an `agent ask` that does not
return, for up to ten minutes, though the other machine knew to the
second what it was waiting for.

## What broke in InferNode, and was mended

- A tool call cancelled as it began ran to its end: of sixty, sixty; its
  answer could then go to another call (tools9p; a call was known by its
  9P tag, which is used again at once). Found by an hour's soak: one odd
  error in 15,000 requests.
- Agents on three machines that each ask the others never stopped,
  again: the count that bounds them was each session's, and a message to
  a lent agent may open a session. It is the harness's.
- `grep` with a blank in its pattern was cut at it.
- The soak itself: an hour, 34,592 model requests, 1446 rounds of random
  work over a link cut 44 times, no answer wrong, nothing growing.

After these, and master merged in, all of `agentcampaign.py` but its
half-hour `vigil` was run once more against the real model. Two checks
failed. In `chief` the check took the user's own tab for agent 0 when that
began first (the check is mended); in `deep` the model made more agents
than it was asked for. Both passed on every repeat (four runs and three).

## To decide

Each of these changes what an agent may do or how machines name each
other, so they are written down and not done.

**A. A place agents share.** Now: every writable grant is staged.
**(1) and (3) are built since** ("A board, granted live").
(1) A third permission beside `ro` and `rw`, which only the user gives:
writes go straight through (`bindpath /n/board live`). Small, and the
user's own word; the user then sees those writes only after the fact.
(2) A file server for it, with claim, done and wait as its files, granted
as a service and not as a folder: nothing staged is let through, and
claiming is one operation, so nothing is done twice. (3) Leave it, and
have `write` say "staged: no other machine sees this until the user
promotes it", so that at least no agent believes its own claim.
The evidence favours (2) for sharing work and (3) in any case.
Since measured: (2)'s server is not needed for the claim. A create with
`OEXCL` has one winner on a plain exported directory, 1500 names raced for
by three machines and none claimed twice, so (1) with that create does
what (2) was for. [AGENT-MEMORY.md](AGENT-MEMORY.md) has it, and what
agents remember.

**B. A grant of `/n/x`.** NAMESPACE-LAYOUT.md has another machine's files
mounted at `/n/<source>`. A grant of one (`bindpath /n/site1 ro`) is
accepted and gives the agent nothing: only `/n/local` is honoured
(`nsconstruct.b`). The lab mounts under `/usr` instead. Either honour the
grant, by the same export as any other, or refuse it with the reason.

**C. What a lent agent is called.** `agent list` gives an id and the
mount's path. If it gave what the agent says of itself (a `role` file in
its client view: "site1: login logs"), there would be no path to mistake
for a place, and the lead would not spend a first message asking.

**D. Whose word.** Whether the frame round another agent's message should
leave the refusing to the gate. The name space and the gate are what hold;
the frame is advice to a model. (Settled for an agent another *made*: it is
told that the words are its maker's, AGENT-TREE.md. Open for one that is
lent.)

**E. Waiting for somebody.** `agent ask` could return at once when the
lent agent is blocked on its own user ("waits for the user of /n/web to
allow: send a form ..."), as it does for one that is in the middle of a
turn. The client view would have to say so; what it says of the call is
the lender's to decide.

## To run it again

    python3 tools/gate-bench/agentlab.py -n 3 -o DIR where:how=star,n=4,lines=3000

`where` `depth` `replicas` `loss` `browser` `buy` `order` `board` `recall` `planted`; options
are in each one's comment. It uses the login of whoever runs it. `DIR` has
each run's figures (`lab.jsonl`) and every message to and from each
machine's model.
