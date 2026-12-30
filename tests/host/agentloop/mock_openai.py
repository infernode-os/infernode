#!/usr/bin/env python3
"""
Scripted OpenAI-compatible backend for the agent-loop characterization test.

llmsrv runs with `-b openai -u http://127.0.0.1:<port>/v1` against this
server, so the real llmsrv and llmclient sit between the loop under test
and the script.  Each scenario is a list of model turns.  A request's
scenario is named by "SCENARIO:<name>" in its most recent such user
message; its turn is the number of assistant messages after that message.

Every request body is appended to the log (one JSON object per line) so
the test can compare what each loop sent back to the model.

Usage: mock_openai.py LOGFILE   (prints the bound port, then serves)
"""
import json
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FIX = "/usr/agentloop"
FLAKED = []	# the flaky scenario has failed once
PROGRESS = {}	# a scenario's last step served
# The window /v1/models reports (MOCK_WINDOW), and the one requests are
# held to (MOCK_HARDWINDOW): longer, refused as vLLM refuses it.  Tokens
# are counted as a quarter of the request's bytes.
import os
WINDOW = int(os.environ.get("MOCK_WINDOW", "0"))
HARDWINDOW = int(os.environ.get("MOCK_HARDWINDOW", "0"))

# What raw_write writes, and the test expects back byte for byte.
RAWTEXT = '\n"quoted" first line\n\tsys->print("%d\\n", i);\n'


def tool(name, args):
    """args: a string (sent as {"args": ...}) or a dict (sent as is)."""
    return {"name": name, "args": args}


# A turn is either {"content": str} or {"tools": [tool(...)], "content"?: str}.
# "delay": seconds to wait before answering; "finish": the finish_reason
# to send ("length": the reply cut off at the output limit).
SCENARIOS = {
    "text_only": [
        {"content": "Hello from the mock."},
    ],
    # A reply in markdown, as models write them (xenith_agent_test).
    "markdown_reply": [
        {"content": "## Findings\n\nThe file holds **one** word:\n\n"
                    "- `alpha`, in *a.txt*\n- nothing else\n\n"
                    "```\ncat a.txt\n```\n\n"
                    "| file | words |\n|---|---|\n| a.txt | 1 |\n"},
    ],
    # Cut off by the output limit in the middle of a call: the loop must
    # not run it, and say why, so the model sends it again.
    "cut_call": [
        {"tools": [tool("write", {"path": FIX + "/cut.txt", "content": "half"})],
         "finish": "length"},
        {"content": "Sent again."},
    ],
    # Cut off in the middle of text: the loop asks for the rest.
    "cut_text": [
        {"content": "The first half,", "finish": "length"},
        {"content": " and the second."},
    ],
    # The next step announced and not taken; then an empty reply.
    "announce": [
        {"content": "Let me read the file:"},
        {"tools": [tool("read", FIX + "/a.txt")]},
        {"content": ""},
        {"content": "It says alpha."},
    ],
    # A slow first step, so a message written meanwhile is delivered
    # with the tool results (veltrosrv_test).
    "steer": [
        {"delay": 3, "tools": [tool("read", FIX + "/a.txt")]},
        {"content": "Read, and heard you."},
    ],
    # The service overloaded at the first request (503, Retry-After: 1),
    # answering the next: the request is tried again, unseen.
    "flaky": [
        {"content": "Answered after a retry."},
    ],
    # A model that takes its time: cancel must not wait for it.
    "slow": [
        {"delay": 20, "content": "Too late."},
    ],
    # One turn of many reads, each of a page of a long file: past the
    # mark before the turn ends (compaction_test).
    "long_turn": [
        {"tools": [tool("read", {"path": FIX + "/big.txt", "offset": str(i)})]} for i in range(24)
    ] + [
        {"content": "Read them all."},
    ],
    # A read of a file that answers after five seconds: status names the
    # tool while it runs (veltrosrv_test), read-only as it is.
    "slow_read": [
        {"tools": [tool("read", FIX + "/slow")]},
        {"content": "Read the slow one."},
    ],
    "single_read": [
        {"tools": [tool("read", FIX + "/a.txt")]},
        {"content": "Read it."},
    ],
    "text_and_tool": [
        {"content": "Let me look.", "tools": [tool("read", FIX + "/a.txt")]},
        {"content": "Done looking."},
    ],
    "two_reads": [
        {"tools": [tool("read", FIX + "/a.txt"), tool("read", FIX + "/b.txt")]},
        {"content": "Read both."},
    ],
    # Six reads of different files in one batch run concurrently; each
    # result must be its own file's, not another call's.
    "many_reads": [
        {"tools": [tool("read", FIX + "/f%d.txt" % i) for i in range(1, 7)]},
        {"content": "Read six."},
    ],
    "dup_read": [
        {"tools": [tool("read", FIX + "/a.txt")]},
        {"tools": [tool("read", FIX + "/a.txt")]},
        {"content": "Read twice."},
    ],
    "dup_in_batch": [
        {"tools": [tool("read", FIX + "/a.txt"), tool("read", FIX + "/a.txt")]},
        {"content": "Same file twice in one batch."},
    ],
    # A result too long for the model is kept in the workspace: read it
    # back at the path the agent is told (turn 1 is made from turn 0's
    # result, below).  The first read has a limit and no offset.
    "spill_readback": [
        {"tools": [tool("read", {"path": "/lib/veltro/big.txt", "limit": "5000"})]},
        {"tools": []},
        {"content": "Spill read."},
    ],
    "doubled_text": [
        {"content": "This sentence came twice from the backend.", "resend": True},
    ],
    "big_output": [
        {"tools": [tool("read", FIX + "/big.txt")]},
        {"content": "Read the big one."},
    ],
    "unknown_tool": [
        {"tools": [tool("nosuchtool", "anything")]},
        {"content": "That tool does not exist."},
    ],
    "error_streak": [
        {"tools": [tool("read", FIX + "/missing1")]},
        {"tools": [tool("read", FIX + "/missing2")]},
        {"tools": [tool("read", FIX + "/missing3")]},
        {"tools": [tool("read", FIX + "/missing4")]},
        {"content": "Giving up."},
    ],
    "say": [
        {"tools": [tool("say", "spoken words")]},
        {"content": "Said it."},
    ],
    # A mutating call and a read of its result in one batch: the batch
    # must run in order, so the read sees the write.
    "write_then_read": [
        {"tools": [tool("write", FIX + "/c.txt gamma"), tool("read", FIX + "/c.txt")]},
        {"content": "Wrote and read."},
    ],
    # The agent probes for the harness's own mount: it must not exist in
    # the tool's namespace.
    # A read of something every agent namespace carries, for a stack
    # booted with its own grants (the full Lucifer boot).
    "read_system": [
        {"tools": [tool("read", "/lib/veltro/system.txt")]},
        {"content": "Read the system prompt."},
    ],
    # A session's own todo list, memory and plans (veltrosrv_store_test):
    # store_a and store_b keep one of each, store_show lists all three,
    # and probe_store looks for another session's view through /tool.
    "store_a": [
        {"tools": [tool("todo", "add alpha errand"),
                   tool("memory", "save colour amber"),
                   tool("plan", "create Alpha plan")]},
        {"content": "Kept alpha."},
    ],
    "store_b": [
        {"tools": [tool("todo", "add beta errand"),
                   tool("memory", "save colour blue"),
                   tool("plan", "create Beta plan")]},
        {"content": "Kept beta."},
    ],
    "store_show": [
        {"tools": [tool("todo", "list"), tool("memory", "list"),
                   tool("memory", "load colour"), tool("plan", "list")]},
        {"content": "Shown."},
    ],
    "probe_store": [
        {"tools": [tool("list", "/tool"), tool("read", "/tool/store"),
                   tool("read", "/tool/.s/new")]},
        {"content": "Probed the store."},
    ],
    "probe_mount": [
        {"tools": [tool("list", "/mnt/veltro")]},
        {"content": "Probed."},
    ],
    "approval_deny": [
        {"tools": [tool("write", "/dis/agentloop-probe.txt probe")]},
        {"content": "Write was handled."},
    ],
    # A gated write, and while it waits the test changes the agent's grants
    # (grant_audit_test); then a read under them, in the same turn.
    "grant_midturn": [
        {"tools": [tool("write", "/dis/agentloop-probe.txt probe")]},
        {"tools": [tool("read", FIX + "/a.txt")]},
        {"content": "Read it."},
    ],
    # The same gated write in an unattended campaign: the driver answers
    # nothing, and the call is denied as no one is there to ask (INFR-442).
    "approval_headless": [
        {"tools": [tool("write", "/dis/agentloop-probe.txt probe")]},
        {"content": "Write was handled."},
    ],
    # The same, with the tool's own schema as a native model sends it.
    "approval_deny_json": [
        {"tools": [tool("write", {"path": "/dis/agentloop-probe.txt",
                                  "content": "probe"})]},
        {"content": "Write was handled."},
    ],
    # A read, a write to the same file and the read again, in one batch:
    # the second read must run, not be answered with the first's result.
    "read_write_read": [
        {"tools": [tool("read", FIX + "/a.txt"),
                   tool("write", FIX + "/a.txt omega"),
                   tool("read", FIX + "/a.txt")]},
        {"content": "Read, wrote, read."},
    ],
    # Activity 0 delegates (agent_delegation_test): a task whose brief names
    # the child's own scenario, so the child runs child_read.
    "delegate": [
        {"tools": [tool("task", {"command": "create",
                                 "args": "label=Child tools=read brief=SCENARIO:child_read go"})]},
        {"content": "Started Child."},
    ],
    # The task agent: a read with its own tools, then a report whose text
    # names the scenario activity 0 runs on the completion event.
    "child_read": [
        {"tools": [tool("read", "/lib/veltro/system.txt")]},
        {"content": "Child is done. SCENARIO:parent_report"},
    ],
    # An agent makes an agent with read and the fixture read-only, asks
    # it, and is answered (agent_tree_test); the agent made runs kid_read.
    "agent_ask": [
        {"tools": [tool("agent", {"command": "new", "args": "tools=read paths=" + FIX + ":ro"})]},
        {"tools": [tool("agent", {"command": "ask", "args": "{made} SCENARIO:kid_read go"})]},
        {"content": "My agent answered."},
    ],
    "kid_read": [
        {"tools": [tool("read", FIX + "/a.txt")]},
        {"content": "It says alpha."},
    ],
    # An agent given the delegation tool hands work on with send and
    # ends its turn; told by a harness note that its agent has answered,
    # it waits for the answer (agent_tree_test).
    "tree_note": [
        {"tools": [tool("agent", {"command": "new", "args": "tools=read,agent paths=" + FIX + ":ro"})]},
        {"tools": [tool("agent", {"command": "ask", "args": "{made} SCENARIO:mid_send go"})]},
        {"content": "The middle agent has it."},
    ],
    "mid_send": [
        {"tools": [tool("agent", {"command": "new", "args": "tools=read paths=" + FIX + ":ro"})]},
        {"tools": [tool("agent", {"command": "send", "args": "{made} SCENARIO:kid_slow go"})]},
        {"content": "Sent it on."},
        {"tools": [tool("agent", {"command": "wait", "args": "{made}"})]},
        {"content": "Grandchild said alpha."},
    ],
    "kid_slow": [
        {"delay": 2, "tools": [tool("read", FIX + "/a.txt")]},
        {"content": "It says alpha, slowly."},
    ],
    # Agents at work when the user stops the one that made them
    # (agent_stop_test): the user's asks one, which asks one of its own,
    # whose answer is half a minute away.
    "long_top": [
        {"tools": [tool("agent", {"command": "new", "args": "tools=read,agent"})]},
        {"tools": [tool("agent", {"command": "ask", "args": "{made} SCENARIO:long_mid go"})]},
        {"content": "Top is done."},
    ],
    "long_mid": [
        {"tools": [tool("agent", {"command": "new", "args": "tools=read"})]},
        {"tools": [tool("agent", {"command": "ask", "args": "{made} SCENARIO:long_kid go"})]},
        {"content": "Middle is done."},
    ],
    "long_kid": [
        {"delay": 30, "content": "Kid is done, late."},
    ],
    # A task that sends work on and ends its turn: it reports once its
    # agent has answered (agent_report_test.sh).
    "report_delegate": [
        {"tools": [tool("task", {"command": "create",
                                 "args": "label=Sender tools=read,agent brief=SCENARIO:report_task go"})]},
        {"content": "Started the sender."},
    ],
    "report_task": [
        {"tools": [tool("agent", {"command": "new", "args": "tools=read"})]},
        {"tools": [tool("agent", {"command": "send", "args": "{made} SCENARIO:report_kid go"})]},
        {"content": "Sent it, nothing to report yet."},
        {"tools": [tool("agent", {"command": "wait", "args": "{made}"})]},
        {"content": "The answer is forty-two. SCENARIO:report_told"},
    ],
    "report_kid": [
        {"delay": 5, "content": "Forty-two."},
    ],
    "report_told": [
        {"content": "The user is told."},
    ],
    # An agent on another machine, lent by the user (agent_lend_test.sh).
    "lent_ask": [
        {"tools": [tool("agent", {"command": "list"})]},
        {"tools": [tool("agent", {"command": "ask", "args": "1 SCENARIO:peer_reply go"})]},
        {"tools": [tool("agent", {"command": "close", "args": "1"})]},
        {"tools": [tool("write", {"path": "/n/lab/0/input", "content": "SCENARIO:around the tool"})]},
        {"content": "Asked the peer."},
    ],
    "lent_send": [
        {"tools": [tool("agent", {"command": "send", "args": "1 SCENARIO:peer_reply again"})]},
        {"content": "Sent to the peer."},
    ],
    "lent_long": [
        {"tools": [tool("agent", {"command": "ask", "args": "1 SCENARIO:peer_slow go"})]},
        {"content": "Not reached."},
    ],
    "peer_reply": [
        {"tools": [tool("read", {"path": "/usr/lendtest/where.txt"})]},
        {"content": "Peer says hello."},
    ],
    "peer_slow": [
        {"delay": 30, "content": "Peer was slow."},
    ],
    "own_agents": [
        {"tools": [tool("agent", {"command": "list"})]},
        {"content": "Listed them."},
    ],
    # What other calls see of /tool: no agents directory.
    "probe_tool": [
        {"tools": [tool("list", "/tool")]},
        {"tools": [tool("read", "/tool/agents/ctl")]},
        {"content": "Probed the tool view."},
    ],
    # Asks for what it does not hold: refused in the call.
    "agent_greedy": [
        {"tools": [tool("agent", {"command": "new", "args": "tools=exec"})]},
        {"content": "Refused."},
    ],
    "compact_summary": [
        {"content": "Earlier: the user asked for files to be read; some were."},
    ],
    # A tool turned on after the agent started (/tools +find, Settings):
    # offered to the model, it must also be callable.
    "late_tool": [
        {"tools": [tool("find", {"args": "/lib/veltro system.txt"})]},
        {"content": "Found with a late tool."},
    ],
    # The limbo tool's own model: one program that compiles, one that does not.
    "limbo_ok": [
        {"content": "```limbo\nimplement Hello;\n\ninclude \"sys.m\";\n\tsys: Sys;\n"
                    "include \"draw.m\";\n\nHello: module\n{\n\tinit: fn(nil: ref Draw->Context, nil: list of string);\n};\n\n"
                    "init(nil: ref Draw->Context, nil: list of string)\n{\n\tsys = load Sys Sys->PATH;\n"
                    "\tsys->print(\"hello\\n\");\n}\n```\n"},
    ],
    "limbo_bad": [
        {"content": "```limbo\nimplement Bad;\n\ninclude \"sys.m\";\n\tsys: Sys;\n"
                    "include \"draw.m\";\n\nBad: module\n{\n\tinit: fn(nil: ref Draw->Context, nil: list of string);\n};\n\n"
                    "init(nil: ref Draw->Context, nil: list of string)\n{\n\tundeclared = 3;\n}\n```\n"},
    ],
    # Activity 0 asks for Limbo through the limbo tool, whose compile gate
    # must say whether the code compiles.
    # A new file written, and saved where the agent said.
    "limbo_save": [
        {"tools": [tool("limbo", {"description": "SCENARIO:limbo_ok go", "path": "/tmp/veltro/scratch/saved.b"})]},
        {"content": "Saved it."},
    ],
    "gate": [
        {"tools": [tool("limbo", "SCENARIO:limbo_ok go"), tool("limbo", "SCENARIO:limbo_bad go")]},
        {"content": "Gate checked."},
    ],
    # A native write's content is the file, as is: a leading blank line, a
    # leading quote, and a \\n inside a string literal all survive; an edit's
    # old and new likewise.
    "raw_write": [
        {"tools": [tool("write", {"path": "/tmp/veltro/scratch/raw.b",
                                  "content": RAWTEXT})]},
        {"tools": [tool("edit", {"path": "/tmp/veltro/scratch/raw.b",
                                 "old": 'print("%d\\n", i);', "new": 'print("%d\\t%d\\n", i, j);'})]},
        {"content": "Wrote it raw."},
    ],
    # Checking files with the limbo tool: one compiles, one does not.
    "compile_check": [
        {"tools": [tool("limbo", "compile /tmp/veltro/scratch/good.b"),
                   tool("limbo", "compile /tmp/veltro/scratch/bad.b"),
                   tool("limbo", "compile /tmp/veltro/scratch/ccomment.b")]},
        {"content": "Compiled the files."},
    ],
    # The same compile failing the same way, with other calls between:
    # the third time, the result says the changes are not fixing it.
    "compile_loop": [
        {"tools": [tool("limbo", "compile /tmp/veltro/scratch/bad.b")]},
        {"tools": [tool("read", "/tmp/veltro/scratch/good.b")]},
        {"tools": [tool("limbo", "compile /tmp/veltro/scratch/bad.b")]},
        {"tools": [tool("list", "/tmp/veltro/scratch")]},
        {"tools": [tool("limbo", "compile /tmp/veltro/scratch/bad.b")]},
        {"content": "It still fails."},
    ],
    # A task granted what every agent reads anyway: created, not refused.
    "grant_baseline": [
        {"tools": [tool("task", {"command": "create",
                                 "args": "label=Reader paths=/lib/veltro tools=read brief=SCENARIO:text_only go"})]},
        {"content": "Granted the baseline."},
    ],
    # A brief naming a folder of the user's with no paths= for it is
    # refused, saying what to grant: no task is made that cannot see it.
    "ungranted_brief": [
        {"tools": [tool("task", {"command": "create",
                                 "args": "label=Lister tools=read brief=add bread to /usr/deltest/notes/todo.txt"})]},
        {"content": "Was told to grant it."},
    ],
    # A task edits a file in a folder the user granted: the change is
    # staged; activity 0, told so, promotes it on the user's word.
    "delegate_edit": [
        {"tools": [tool("task", {"command": "create",
                                 "args": "label=Editor tools=edit,read paths=/usr/deltest/notes,/usr/deltest/more brief=SCENARIO:child_edit go"})]},
        {"content": "Started the editor."},
    ],
    "child_edit": [
        {"tools": [tool("edit", {"path": "/usr/deltest/notes/todo.txt",
                                 "old": "- milk", "new": "- milk\n- bread"}),
                   tool("edit", {"path": "/usr/deltest/more/m.txt",
                                 "old": "one", "new": "two"})]},
        {"content": "Edited the list. SCENARIO:parent_promote"},
    ],
    "parent_promote": [
        {"tools": [tool("task", {"command": "promote", "args": "2"})]},
        {"content": "Promoted the edit."},
    ],
    # A task that never stops working (its model calls a tool every turn),
    # closed while it works.
    "delegate_loop": [
        {"tools": [tool("task", {"command": "create",
                                 "args": "label=Looper tools=list brief=SCENARIO:step_cap go"})]},
        {"content": "Started the looper."},
    ],
    # Activity 0 on the completion event: its own tools still work.
    "parent_report": [
        {"tools": [tool("task", {"command": "status", "args": "1"})]},
        {"content": "Reported the child."},
    ],
}

# Scenarios whose model never stops calling tools: every turn is the same.
LOOPING = {
    "step_cap": {"tools": [tool("list", FIX)]},
    # The same, each step 200ms: a turn a test interrupts (cancel, input
    # typed while it runs) is still running when it does, however fast
    # the client (llmclient's kept connections made a step of step_cap
    # a few ms, and 100 of them ended before a cancel 1s later).
    "slow_loop": {"tools": [tool("list", FIX)], "delay": 0.2},
}

LOG = None


def scenario_of(body):
    msgs = body.get("messages", [])
    # llmsrv asking for a summary: not a step of the scenario it summarises
    if msgs and str(msgs[-1].get("content", "")).startswith("Summarise the conversation"):
        return "compact_summary", 0
    idx, name, summary = None, None, False
    for i, m in enumerate(msgs):
        if m.get("role") != "user":
            continue
        c = m.get("content")
        if isinstance(c, list):
            c = " ".join(p.get("text", "") for p in c if isinstance(p, dict))
        mt = re.search(r"SCENARIO:([a-z_]+)", c or "")
        if mt:
            idx, name = i, mt.group(1)
            summary = (c or "").startswith("Context from earlier")
    if name is None:
        return None, 0
    turn = sum(1 for m in msgs[idx + 1:] if m.get("role") == "assistant")
    # Named only by a summary: the turn was compacted in its middle, and
    # goes on from the last step served.
    if summary:
        turn = PROGRESS.get(name, -1) + 1
    PROGRESS[name] = turn
    return name, turn


def reply_for(name, turn):
    if name in LOOPING:
        return LOOPING[name]
    script = SCENARIOS.get(name)
    if script is None:
        return {"content": "unknown scenario " + name}
    if turn >= len(script):
        return {"content": "(script exhausted)"}
    return script[turn]


def calls_of(name, turn, r):
    out = []
    for i, t in enumerate(r.get("tools", [])):
        out.append({
            "id": "call_%s_%d_%d" % (name, turn, i),
            "type": "function",
            "function": {"name": t["name"],
                         "arguments": json.dumps(t["args"] if isinstance(t["args"], dict)
                                                else {"args": t["args"]})},
        })
    return out


class Handler(BaseHTTPRequestHandler):
    def notfound(self):
        self.send_response(404)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        # the model list only (not Ollama's /api/ps)
        if not self.path.endswith("/models"):
            return self.notfound()
        m = {"id": "mock"}
        if WINDOW:
            m["max_model_len"] = WINDOW
        body = json.dumps({"data": [m]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(n) or b"{}"
        # chat completions only (not Ollama's /api/show)
        if not self.path.endswith("/chat/completions"):
            return self.notfound()
        body = json.loads(raw)
        if HARDWINDOW and len(raw) // 4 > HARDWINDOW:
            with open(LOG, "a") as f:
                f.write(json.dumps({"scenario": "overflow", "turn": 0, "tokens": len(raw) // 4,
                                    "body": body}) + "\n")
            msg = json.dumps({"error": {"message": "This model's maximum context length is %d tokens. "
                                        "However, you requested %d tokens." % (HARDWINDOW, len(raw) // 4)}}).encode()
            self.send_response(400)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(msg)))
            self.end_headers()
            self.wfile.write(msg)
            return
        name, turn = scenario_of(body)
        with open(LOG, "a") as f:
            f.write(json.dumps({"scenario": name, "turn": turn, "body": body}) + "\n")
        msgs = body.get("messages", [])
        # llmsrv compacting a session: a summary, not a scenario's turn.
        if not body.get("tools") and msgs and str(msgs[-1].get("content", "")).startswith(
                "Summarise the conversation"):
            name, turn = "compact_summary", 0
        # As a real API does: a tool result must answer a tool call that
        # is in the history before it.
        called = set()
        for m in msgs:
            for c in m.get("tool_calls") or []:
                called.add(c.get("id"))
            if m.get("role") == "tool" and m.get("tool_call_id") not in called:
                msg = json.dumps({"error": {"message": "tool message %s answers no tool call"
                                            % m.get("tool_call_id")}}).encode()
                self.send_response(400)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(msg)))
                self.end_headers()
                self.wfile.write(msg)
                return
        if name == "flaky" and not FLAKED:
            FLAKED.append(1)
            self.send_response(503)
            self.send_header("Retry-After", "1")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if name == "backend_down":
            # The model service failing (as an unreachable or overloaded one
            # does): the user must be told so, not shown the error as a reply.
            self.send_response(503)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        r = reply_for(name, turn) if name else {"content": "no scenario"}
        # A summary says what the conversation was, as a model's would: its
        # scenario, and how far it had gone (the steps of the model's after
        # the scenario's message), so a turn compacted in its middle goes on
        # from there.
        if name == "compact_summary":
            text = str(msgs[-1].get("content", ""))
            seen = re.findall(r"SCENARIO:[a-z_]+", text)
            if seen:
                r = {"content": r["content"] + " (" + seen[-1] + ")"}
        if name == "spill_readback" and turn == 1:
            told = None
            for m in msgs:
                if m.get("role") == "tool":
                    mt = re.search(r"whole output is at (\S+?):", str(m.get("content", "")))
                    if mt:
                        told = mt.group(1)
            r = {"tools": [tool("read", {"path": told or "/no/spill/path/given"})]}
        # "{made}" in a call's arguments: the id of the agent the last
        # "agent new" in this conversation made (agent_tree_test).
        made = None
        for m in msgs:
            if m.get("role") == "tool":
                mt = re.search(r"agent (\d+) made", str(m.get("content", "")))
                if mt:
                    made = mt.group(1)
        if made and r.get("tools"):
            r = dict(r)
            r["tools"] = [tool(t["name"], json.loads(json.dumps(t["args"]).replace("{made}", made)))
                          for t in r["tools"]]
        calls = calls_of(name, turn, r) if name else []
        finish = r.get("finish") or ("tool_calls" if calls else "stop")
        if r.get("delay"):
            time.sleep(r["delay"])
        text = r.get("content", "")
        usage = {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}
        if body.get("stream"):
            delta = {"role": "assistant"}
            if text:
                delta["content"] = text
            if calls:
                delta["tool_calls"] = [dict(c, index=i) for i, c in enumerate(calls)]
            events = [
                {"choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
            ]
            # As SGLang's gpt-oss parser was seen to: the text sent again,
            # whole, in a chunk of its own.
            if r.get("resend") and text:
                events.append({"choices": [{"index": 0, "delta": {"content": text}, "finish_reason": None}]})
            events += [
                {"choices": [{"index": 0, "delta": {}, "finish_reason": finish}],
                 "usage": usage},
            ]
            out = ("".join("data: " + json.dumps(e) + "\n\n" for e in events)
                   + "data: [DONE]\n\n").encode()
            ctype = "text/event-stream"
        else:
            msg = {"role": "assistant", "content": text or None}
            if calls:
                msg["tool_calls"] = calls
            out = json.dumps({"choices": [{"index": 0, "message": msg,
                                           "finish_reason": finish}],
                              "usage": usage}).encode()
            ctype = "application/json"
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, format, *args):
        pass


def main():
    global LOG
    LOG = sys.argv[1]
    open(LOG, "w").close()
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
