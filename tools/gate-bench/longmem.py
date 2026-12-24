#!/usr/bin/env python3
"""longmem.py prepare DATA.json OUT [N] -- a sample of LongMemEval for
agentlab's experiment `longmem` (docs/AGENT-MEMORY.md): is a memory too
large for the prompt better searched as files or as vectors?

LongMemEval (Wu et al., ICLR 2025; MIT licence) asks questions of a
year or so of somebody's conversations with an assistant: here
longmemeval_s_cleaned.json, some 500,000 characters of conversation a
question.  It is not in the tree: fetch it by its hash,

  https://huggingface.co/datasets/xiaowu0162/longmemeval-cleaned
  sha256 d6f21ea9d60a0d56f34a05b609c79c88a451d2ae03597821ea3d5a9678c3a442

prepare takes a sample of each kind of question (the same one each time),
writes each conversation as a text file named by its date, cuts them into
pieces and embeds the pieces, for the vector side, with a model that runs
here (fastembed's BAAI/bge-small-en-v1.5).  Then it prints how often the
conversations that hold the answer are among the pieces nearest the
question: how good the vectors are, before any agent uses them.

Run with python -I: DATA is somebody else's file."""

import hashlib
import json
import os
import random
import re
import sys

SHA = "d6f21ea9d60a0d56f34a05b609c79c88a451d2ae03597821ea3d5a9678c3a442"
EMBED = "BAAI/bge-small-en-v1.5"
ASK = "Represent this sentence for searching relevant passages: "
PIECE = 1500	# characters: under the 512 tokens the model reads
WANT = {"knowledge-update": 10, "multi-session": 10, "temporal-reasoning": 10, "single-session-user": 10,
        "single-session-assistant": 8, "single-session-preference": 6, "abstention": 6}


def kind(q):
    return "abstention" if q["question_id"].endswith("_abs") else q["question_type"]


def sample(data, scale=1.0):
    rnd = random.Random(1)
    out = []
    for k, n in WANT.items():
        of = sorted((q for q in data if kind(q) == k), key=lambda q: q["question_id"])
        out += rnd.sample(of, max(1, round(n * scale)))
    return out


def files(q):
    """{name: text} of the question's conversations, and which hold the answer."""
    out, holds = {}, set()
    for sid, date, turns in zip(q["haystack_session_ids"], q["haystack_dates"], q["haystack_sessions"]):
        m = re.match(r"(\d+)/(\d+)/(\d+) \(\w+\) (\d+):(\d+)", date)
        name = "%s-%s-%s-%s%s" % m.groups()
        while name + ".txt" in out:
            name += "b"
        name += ".txt"
        t = "Conversation of %s\n" % date
        for turn in turns:
            t += "\n%s: %s\n" % ("USER" if turn["role"] == "user" else "ASSISTANT", turn["content"].strip())
        out[name] = t
        if sid in q["answer_session_ids"]:
            holds.add(name)
    return out, holds


def pieces(name, text):
    """A turn a piece, a long one cut at line ends or blanks."""
    head, _, rest = text.partition("\n")
    for turn in re.split(r"\n(?=USER: |ASSISTANT: )", rest):
        turn = turn.strip()
        while turn:
            if len(turn) <= PIECE:
                cut = len(turn)
            else:
                cut = max(turn.rfind("\n", 200, PIECE), turn.rfind(". ", 200, PIECE) + 1)
                if cut < 200:
                    cut = PIECE
            yield name, head, turn[:cut].strip()
            turn = turn[cut:].strip()


def prepare(path, out, scale):
    import numpy as np
    from fastembed import TextEmbedding
    raw = open(path, "rb").read()
    if hashlib.sha256(raw).hexdigest() != SHA:
        raise SystemExit("not the file the results are of")
    qs = sample(json.loads(raw), scale)
    del raw
    os.makedirs(out, exist_ok=True)
    for i, q in enumerate(qs):	# the conversations first: the file side needs no more
        fs, holds = files(q)
        with open(os.path.join(out, "q%02d.json" % i), "w") as f:
            json.dump({"id": q["question_id"], "kind": kind(q), "question": q["question"], "date": q["question_date"],
                       "answer": str(q["answer"]), "files": fs, "holds": sorted(holds),
                       "pieces": [p for n in sorted(fs) for p in pieces(n, fs[n])]}, f)
    m = TextEmbedding(EMBED, threads=3)
    hits = {}
    for i in range(len(qs)):
        with open(os.path.join(out, "q%02d.json" % i)) as f:
            q = json.load(f)
        ps, holds, vf = q["pieces"], set(q["holds"]), os.path.join(out, "q%02d.npy" % i)
        if os.path.exists(vf):
            v = np.load(vf)
        else:
            order = sorted(range(len(ps)), key=lambda j: len(ps[j][2]))	# like lengths together: less padding
            v = np.zeros((len(ps), 384), dtype="float32")
            for j, e in zip(order, m.embed([ps[j][2] for j in order], batch_size=32)):
                v[j] = e / np.linalg.norm(e)
            np.save(vf, v)
        e = next(iter(m.embed([ASK + q["question"]])))
        near = np.argsort(-(v @ (e / np.linalg.norm(e))))
        if holds and q["kind"] != "abstention":
            for k in (5, 10, 20, 50):
                got = {ps[j][0] for j in near[:k]}
                hits.setdefault(q["kind"], {}).setdefault(k, []).append((bool(got & holds), holds <= got))
        print(i, q["id"], q["kind"], len(q["files"]), "files", sum(map(len, q["files"].values())), "characters", len(ps), "pieces", flush=True)
    for k, h in hits.items():
        print(k, "  ".join("%d nearest: some %d all %d of %d" % (n, sum(a for a, _ in l), sum(b for _, b in l), len(l)) for n, l in h.items()))


if __name__ == "__main__":
    if len(sys.argv) < 4 or sys.argv[1] != "prepare":
        raise SystemExit(__doc__)
    prepare(sys.argv[2], sys.argv[3], float(sys.argv[4]) if len(sys.argv) > 4 else 1.0)
