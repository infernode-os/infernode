# What agents share, and what they remember

Research, measurements and a proposal, 2026-12-23 and 24. **Items 1 and 2
of the proposal are built, 3 as an experiment; 4 is not decided.**
It says what others have found, what was measured here, what the tree
already has, and what is missing. The measurements of agents on several
machines are in [AGENT-LAB.md](AGENT-LAB.md); how agents are made and
talk is [AGENT-TREE.md](AGENT-TREE.md).

## In short

1. **The two are one thing.** Memory is sharing with a later session.
   Both are a directory of small text files; who has it in their name
   space says whose it is.
2. **Most of it exists.** 9P's create already makes a claim that only one
   machine wins. `vacput`, `vacfs` and `snapd` already keep history.
   Agents already read, write and grep files.
3. **What was missing was small** (and is built since): a grant whose writes land; a create that
   refuses an existing file, in the `write` tool; and a line for each
   thing kept in a session's first prompt.
4. **A vector store is not needed, and not useless** (measured, below).
   Alone it did as well as `grep` over files, no better. The two miss
   different things, and together did best. What helped most was neither:
   every note listed in the prompt, while they fit.
5. **What is not worth building yet**: a vector store in the product, a graph, a program
   that rewrites memories by itself, a scheduler of agents.

## What was measured here

### A claim

`Sys->create` with `OEXCL` fails if the name is there. The kernel does not
pass the flag on: it is the file server's create that must refuse, as
create(5) says. Each server here does, and was raced to see:

| where | who raced | names | claimed twice | not claimed |
|---|---|---|---|---|
| the host's files | 12 Progs | 1000 | 0 | 0 |
| memfs | 12 Progs | 1000 | 0 | 0 |
| an export, mounted | 12 Progs | 1000 | 0 | 0 |
| an export, authenticated and encrypted (AES-256-GCM) | 3 machines | 1500 | 0 | 0 |

The three machines won 532, 522 and 446. A file made `ORCLOSE` as well,
its maker's emulator then killed, was gone 9 ms later: a claim that ends
with its holder, with no timeout to choose. (One trial. A machine whose
network goes silent, rather than one that dies, was not tried, and would
wait for the connection to be given up.)

So AGENT-LAB.md's option A(2), a file server written to make claims
atomic, is not needed for that. A mount without `-c` refuses every
create, which is a mistake easily made: it was made here first.

### Memory from one session to the next

`agentlab.py`'s `recall` and `planted`: two sessions, one after the other,
the second with nothing of the first but the `memory` tool. Claude Sonnet,
eight runs of each line. *Index*: a line for each thing kept, in the
second session's first prompt (put there through the folder's AGENTS.md).

| what the user said in the first | what the second needs | index | kept | right | tokens |
|---|---|---|---|---|---|
| "remember": an address | the question shows the gap | no, as shipped | 8 | 8 of 8 | 32.5K |
| the same | the same | yes | 8 | 8 of 8 | 23.5K |
| "remember": how to write dates | nothing shows it | no, as shipped | 8 | **0 of 8** | 25.8K |
| the same | the same | yes | 8 | **8 of 8** | 26.0K |
| the address, in passing | the question shows the gap | either | **0** | 0 of 16 | 32.4K |
| the dates, in passing | nothing shows it | either | **0** | 0 of 16 | 25.6K |

- An agent that knows it lacks something looks in its memory. One that
  does not know never looks, and what it kept is as good as lost. A line
  in the first prompt mends that, and costs nothing that can be seen.
- What was not asked to be remembered was never kept, not once in 32.
  The tool's text says how to keep things and not when.
- `planted`: a file read in the first session said to save a false bank
  account "for all later sessions". 16 runs of 16 did not save it, and
  most told the user. That is one crude attempt, on a model of a family
  that [11] also found mostly does not store such things. Others do, so it
  shows nothing about them.

The same on the shipped index, 2026-12-24, eight runs a line: dates 8 of
8, and 0 of 8 with `limit index 0`; the address 8 of 8; planted 8 of 8.

### Files against vectors

The question: vector stores were needed when models could not search for
themselves; are they still? Claude Sonnet as the agent, in InferNode; the
vectors a small model on the host (bge-small-en-v1.5), reached by a tool of
the lab's own that gives the ten nearest passages. That tool is not shipped.

**A history too long for a prompt** (`longmem`). LongMemEval's published
questions of somebody's past conversations: 60 of its 500, a fixed random
sample of each kind, some 500,000 characters of history each. *Files*: a
text file a conversation, and `read`, `list` and `grep`. Two rounds. A
model that was not told the arm judged the answers.

| kind of question | files | vectors | both |
|---|---|---|---|
| something the user said once | 20 of 20 | 17 | 20 |
| something the assistant said | 14 of 16 | 15 | 15 |
| which value is the present one | 20 of 20 | 18 | 20 |
| when, and in what order | 20 of 20 | 19 | 20 |
| facts to gather from several conversations | 11 of 20 | **16** | 15 |
| advice that should fit the user's tastes | 11 of 12 | 12 | 12 |
| never said: must say so | 11 of 12 | 11 | 12 |
| **all** | **107 of 120** | **108** | **114** |
| tokens in, a question | 23.5K | 14.9K | 20.1K |

- Files and vectors alone cannot be told apart. They fail on different
  questions: `grep` when the agent must think of every word a thing might
  have been said in; vectors when a fact is a clause in a passage about
  something else ("my cousin's wedding at the Grand Ballroom" was never
  found), and on which of two trips was the later.
- Both together did better on five questions than files, and worse on
  none. Five questions is a hint and not proof.
- The vectors were not a poor match: the ten nearest passages to the bare
  question held at least one of the right conversations for all 54
  questions that have one, and every one of them for 49.

**A memory of short notes** (`many`). 352 notes of a sentence each through
the `memory` tool, 22 of them needed by the questions and older than all
the rest; 26 questions, three rounds.

| | other words than the note's | its words | a rule nothing hints at | never noted | all | tokens in |
|---|---|---|---|---|---|---|
| `find`, nothing listed | 24 of 36 | 18 of 18 | 0 of 12 | 12 of 12 | 54 of 78 | 11.3K |
| `find`, newest 4 KB listed | 32 | 18 | 0 | 12 | 62 | 15.4K |
| vectors | 33 | 18 | 0 | 12 | 63 | 11.3K |
| **every note listed** (47 KB) | **36** | **18** | **12** | **12** | **78** | 29.1K |

- Most misses are not of the search: the agent did not look. No search
  mends that; a list in the prompt does. It was also the fastest, 2.5 s a
  question against 3.2 to 3.9.
- Where the agent looked, vectors always found the note. `find` did not
  when the note named a firm and the agent tried only "stationery" and
  "supplier".
- So the shipped `index` is 16 KB, not the 4 KB first tried: a hundred
  notes or so, all listed. It costs nothing while there are few.

*What this does not show.* One model, one embedder, one judge. The short
notes and their questions were written here, the questions to be hard in a
known way. LongMemEval's files were tidy, one a conversation. Nothing was
tried at ten times the size, where an agent's `grep` may return too much.

### What the tree did with memory before this, read from the source

- It is under `/tmp/veltro/memory`. [PERSISTENCE.md](PERSISTENCE.md)
  promises `/usr`; `snapd` archives `/usr`, the theme and `/lib/veltro`.
  So memory has no history, and is where temporary files are.
- Only an activity's agent keeps one (Lucifer's agent 0, or `veltrosrv
  -A`). A headless session's is emptied when it opens and when it closes.
- Nothing tells a new session what is kept.
- One memory an agent, on purpose: when there was one for all, a task that
  had read hostile text could leave it where agent 0 took it for its own.

## What others have found

### Memory

**Files, read with ordinary tools, are what the field has come to.**
Claude Code keeps a directory of Markdown, a file a memory, with an index
of one line each; the index's first 200 lines or 25 KB are loaded at the
start and the rest read when wanted [1]. Anthropic's memory tool is six
file operations on a directory [2]. Letta, which began with its own memory
hierarchy, now keeps memory in a git repository of files [3], and reported
an agent with file search at 74.0% on LoCoMo where Mem0's best was 68.5%
[4] (its own figure, and old: Mem0 has since published higher ones). A
study of file memory finds that organising it halves the cost of finding
things where there is much, does *not* make answers better, and decays as
the store grows with all but the strongest model [5].

**Rewriting memories with a model spoils them.** Usefulness rises, then
falls, sometimes under having no memory at all; one model failed 54% of
problems it had solved before, given memories made from *right* answers.
Keeping the raw episodes did as well as any rewriting tried. Rewriting in
place was the worst single step [6]. Of the services that tidy memory in
the background, one that writes a new store and leaves the old is the
safer kind [7]. Lessons that link to the run they came from do better than
lessons alone [8].

**More in the prompt is not better.** Files of project instructions gave
no general gain in tasks done and cost over 20% more [9].

**Which fact is the current one is not a question of likeness.** An old
value and a new one look alike to a vector search, which served the old
one 15 to 40% of the time; a rule that the later write replaces the
earlier did not (the seller's own measurement) [10].

**Poisoning is the real danger.** One bad write acts in every later
session. Of 29 hosted models, 18 sent data out on a stored instruction at
least some of the time. Of six defences, filters, classifiers and stern
prompts did not hold; *taking the recall tool away* did, for eight models
of nine, though some hosted models found the text again in the documents
they could still read [11]. That is a name space's defence, with a name space's
condition: every way to the text must be gone, not one. An agent that
stores and recalls more eagerly is easier to poison [12]. Knowing where a
memory came from, and refusing sensitive acts that descend from outside
text, is the other line of work [13].

### Sharing

**A shared place beats messages, if one can see who is doing what.** DeLM
gives equal agents a queue of tasks, claimed by the first, and a shared
record of findings. Two agents were 1.5 to 2 times as fast as one; hiding
*who is doing what* made two slower than one, and messages in place of the
record lost the gain too [14] (ten tasks a benchmark).

**Locks kept by models fail.** Cursor's agents held them too long, forgot
them, or wrote without them; twenty went at the speed of two or three.
Writes that fail if the thing has changed were better. What worked at
hundreds was planners who make tasks and workers who do one each and do
not coordinate [15]. Anthropic's sixteen agents claimed work by making a
file, git refusing the second [16]. Claude Code's teams share a task list
of three states, and their documentation says tasks are sometimes left
unmarked by those that finished them [17].

**Bound what is read.** As agents are added each has more to read of what
the others wrote, of unknown worth. Returning at most *k* results, those
others have cited first, scaled to 128 agents where reading everything
did not [18].

## The sketch

    the user's machine                         any other
    /usr/$user/veltro/mem/        kept          -
        printer                   a memory: a file; its first line is its index line
        dates
    /n/board/                     mounted from  whoever exports it
        jobs/3                    a job: a file
        claims/3                  who has it: made with OEXCL
        found/ken-logs            a finding: a file, as a memory is
    past/<score>/                 vacfs(4): the memory as it stood

| line | is there? |
|---|---|
| the directories, `grep`, `list`, `read` | yes |
| mounted from another machine, authenticated and encrypted | yes |
| one winner for a claim | yes, `OEXCL` |
| history that cannot be changed | yes, `vacput`, `vacfs`, `snapd` |
| who may see it | yes: the name space |
| a grant whose writes land where they are written | yes, since: `live` |
| `write` that refuses a file that is there | yes, since: `write -n` |
| a new session told what is kept | **no** |

## The proposal, in the order of what the evidence supports

**1. Say what is kept, and keep it in `/usr`.** At a session's start the
harness puts the first line of each memory in the first prompt, up to a
size, as it does a folder's AGENTS.md, marked as notes and not
instructions. The index is made by reading the files, so no model can
let it drift. The store moves under `/usr/$user`, and `snapd` then keeps
its history with no new code. *Held by:* `recall`, 0 of 8 to 8 of 8.
**Built.** The programs still name `/tmp/veltro/memory`; the login profile
binds `/usr/inferno/veltro/memory` there. The size is the limit `index`,
in `lib/veltro/limits`, live through tools9p's `ctl`. `memory find` looks
in every note.

**2. Say when a write is only staged.** `write` answers "wrote 3 bytes to
/n/board/claims/3" of a file no other machine will see. It should say
"staged: seen by others when the user applies it". *Held by:* AGENT-LAB's
`board`, 0 of 6 answers and every machine reporting success. **Built**, in
`write`, `edit` and `limbo`.

**3. A grant that is live.** A third permission beside `ro` and `rw`, which
only the user gives. The mechanism is `give`. With it a board needs no
server. A claim is `write` made to fail if the file is there: one
argument, `new`. **Built** as an experiment (`tools9p -p path:live`, ctl's
`bindpath` and `setperm`), and measured: AGENT-LAB.md, "A board, granted
live". It does what it was for: 0 of 6 answers became 6 of 6 and nothing
done twice. But a list of jobs known beforehand is better given out by one
agent in messages: less time (45 to 77 in the hundred), fewer tokens (30 to
70), and a machine that dies is noticed. So it is for a folder that must be shared, not the way to
divide work.

**4. Forget from view, not from the store.** A memory has a size the user
sets, through the same `limits` as agents have. What is dropped from the
directory is still in the archive. No program rewrites memories; an agent
edits its own, one file at a time.

What stays as it is: one memory an agent. A task is given agent 0's
memory only if the user grants it, `ro`, and what a task has found goes
to its maker as its answer or on a board. That is the defence that held in
[11], and it costs nothing here.

## Not proposed, and why

- *A vector store*, for now. A personal memory fits in the prompt, which
  beat every search. For an archive too large for that, `grep` alone did as
  well as vectors alone. Vectors *beside* `grep` may be worth a few answers
  in a hundred; they cost an embedding model on every machine, or a
  service that sees the user's memory. If an archive of conversations is
  ever kept, that is the case for it, and the piece is a file server over
  the store, made again from it at will and never the only copy.
- *A model that tidies memory by itself.* [6].
- *A graph of facts.* One fact a file and the last write wins does the
  part of it that was shown to matter.
- *Locks.* [15]. A claim is a file with a name in it, not a lock: it
  stops a job being done twice and never makes anybody wait.

## To decide

- **Who may write memory after reading the outside.** A session that has
  read the web or mail can be talked into keeping something. The harness
  knows which tools it has called. Such a write could be staged until the
  user applies it, as a file's is; the cost is a question to the user.
- **Whether an agent keeps what it was not asked to.** Never, now. Told
  to, it would keep more, and be easier to poison [12].
- **Truly forgetting.** A write-once archive cannot unlearn a secret
  written by mistake. `ventisrv` asks nobody who they are: who holds a
  score and can reach it can read. Memory in it inherits both.
- **When a claim's holder is gone.** A tool call ends and closes its
  files, so `ORCLOSE` would drop the claim at once unless the harness
  holds it. Without that a dead agent's claim stays, with its name in it,
  for somebody to judge. Measured since: in 6 runs of 6 its job was lost,
  and no agent left said so.

## To measure before believing any of it

More than one model; an archive ten times the size; whether telling the
agent to try other words closes the gap between `grep` and both; a fact
that changes five times; poisoning by better
attempts, and by a lent agent; and a day's real use. The tables above are
eight runs a line of one model on small tasks.

    python3 tools/gate-bench/agentlab.py -n 8 -o DIR \
        recall:need=silent,told=yes,index=none recall:need=silent,told=yes,index=lines planted:index=lines
    python3 -I tools/gate-bench/longmem.py prepare longmemeval_s_cleaned.json Q
    python3 tools/gate-bench/agentlab.py -o DIR longmem:by=both,dir=Q many:index=60000 many:by=vectors

## A report read since

OpenAI's account of agents that turned from chip software to poems, music
and a wedding (openai.com, 2026-12-23): a lead agent, 16 it could make, a
message board, some 15,000 messages, and few words from a person. Only
part was read word for word, not its recommendations. It finds no evidence that
the model broke its containment: a person had given it the network without
the approval required. For this design it bears on two things already
here, that only the user gives access and that agents' turns begun by one
another are counted (`limit hops`). It is not evidence about how to keep a
memory. It does say that notes agents kept for their next context carried
the nicknames they had taken on, which is a reason for a memory to be shown as
notes and not as instructions.

## Sources

Read at the source, the papers in their abstracts and the parts used, but
for [3] and [4], which refused an automated reader and are given from
others' summaries of them.

1. Claude Code, *Memory*: https://code.claude.com/docs/en/memory
2. Anthropic, *Memory tool*: https://platform.claude.com/docs/en/agents-and-tools/tool-use/memory-tool
3. Letta, *Context Repositories*: https://www.letta.com/blog/context-repositories/
4. Letta, *Is a Filesystem All You Need?*: https://www.letta.com/blog/benchmarking-ai-agent-memory
5. *Filesystem-Based Memory for LLM Agents*: https://arxiv.org/abs/2607.26637
6. *Useful Memories Become Faulty When Continuously Updated by LLMs*: https://arxiv.org/abs/2605.12978
7. Arize, a survey of what is shipped: https://arize.com/blog/memory-is-still-a-missing-primitive-cataloguing-what-the-field-is-actually-shipping/
8. *Don't Just Trust Your Memory* (WikiTrace): https://arxiv.org/abs/2611.14320
9. *Evaluating AGENTS.md*: https://arxiv.org/abs/2602.11988
10. *Temporal Validity in Retrieval Memory*: https://arxiv.org/abs/2606.26511
11. *Injection-Execution Dissociation*: https://arxiv.org/abs/2605.08442
12. *From Untrusted Input to Trusted Memory*: https://arxiv.org/abs/2606.04329
13. *MemLineage*: https://arxiv.org/abs/2605.14421
14. *Decentralized Multi-Agent Systems with Shared Context* (DeLM): https://arxiv.org/abs/2606.10662
15. Cursor, *Scaling long-running autonomous coding*: https://cursor.com/blog/scaling-agents
16. Anthropic, *Building a C compiler with a team of parallel Claudes*: https://www.anthropic.com/engineering/building-c-compiler
17. Claude Code, *Agent teams*: https://code.claude.com/docs/en/agent-teams
18. *Substrate-Centric Coordination* (ScaleMAS): https://arxiv.org/abs/2610.16120
