implement Llmclient;

#
# llmclient - LLM API client library
#
# HTTP-based access to LLM APIs with streaming SSE support.
# Supports Anthropic Messages API and OpenAI-compatible Chat Completions API.
#
# No external dependencies beyond Inferno stdlib + json module.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "tls.m";
	tlsmod: TLS;
	Conn: import tlsmod;

include "json.m";
	json: JSON;
	JValue: import json;

include "wirefmt.m";
	wirefmt: WireFmt;

include "encoding.m";
	base64: Encoding;

include "llmclient.m";

# Standard error as it is when a message is printed: a copy taken at
# load is a descriptor number of its own, which a caller making a new
# descriptor group (llmsrv's serve loop) frees, and the next connection
# dialled then takes; messages went into the model service's connection.
stderr(): ref Sys->FD
{
	return sys->fildes(2);
}
debugseq := 0;

init()
{
	sys = load Sys Sys->PATH;

	str = load String String->PATH;
	if(str == nil)
		raise "fail:llmclient: cannot load String";

	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		raise "fail:llmclient: cannot load Bufio";

	json = load JSON JSON->PATH;
	if(json == nil)
		raise "fail:llmclient: cannot load JSON";
	json->init(bufio);

	wirefmt = load WireFmt WireFmt->PATH;
	if(wirefmt == nil)
		raise "fail:llmclient: cannot load WireFmt";
	wirefmt->init();

	if(idleconns == nil)
		idleconns = chan[MAXPOOL] of ref HConn;
}

# ==================== Anthropic Messages API ====================

# What a Claude model's request may carry, by generation.  A model the
# rules do not name is taken to be a current one.
#	CLAUDE_LEGACY	4.5 and before: temperature, prefill, and thinking
#			as a budget ("enabled", budget_tokens)
#	CLAUDE_46	4.6: temperature; thinking adaptive; no prefill
#	CLAUDE_MODERN	4.7, 4.8 and 5: no temperature, no prefill (a 400
#			each); thinking adaptive, its depth the effort

claudegen(model: string): int
{
	m := str->tolower(model);
	if(hasprefix(m, "claude-3") || hasprefix(m, "claude-2") || hasprefix(m, "claude-instant"))
		return CLAUDE_LEGACY;
	for(fams := "opus-" :: "sonnet-" :: "haiku-" :: nil; fams != nil; fams = tl fams) {
		(nil, rest) := str->splitstrl(m, hd fams);
		if(rest == nil)
			continue;
		rest = rest[len hd fams:];
		(major, r) := str->toint(rest, 10);
		if(r == rest)
			continue;
		if(major >= 5)
			return CLAUDE_MODERN;
		if(major < 4)
			return CLAUDE_LEGACY;
		# 4: the minor version, unless what follows is a date
		# (claude-sonnet-4-20250514 is 4.0)
		if(r == nil || r[0] != '-')
			return CLAUDE_LEGACY;
		(minor, r2) := str->toint(r[1:], 10);
		if(r2 == r[1:] || len r[1:] - len r2 > 2)
			return CLAUDE_LEGACY;
		if(minor >= 7)
			return CLAUDE_MODERN;
		if(minor == 6)
			return CLAUDE_46;
		return CLAUDE_LEGACY;
	}
	return CLAUDE_MODERN;
}

# Effort levels the API takes, as llmsrv's reasoning setting names them.
anthropiceffort(e: string): string
{
	case e {
	"low" or "medium" or "high" or "xhigh" or "max" =>
		return e;
	}
	return "";
}

# Requests that failed before any of the answer was seen are tried
# again: an overloaded or rate-limited API, a server error, a backend
# not yet listening.  A request whose answer had begun is not: what was
# shown cannot be taken back.
MAXRETRIES: con 4;
RETRYBASEMS: con 1000;
RETRYMAXMS: con 60000;

# How long to wait before trying err again, or -1 for an error that is
# not worth retrying.  A server's retry-after (passed on in err as
# "retry-after=<s>") is honoured.
retrydelay(err: string, attempt: int): int
{
	if(err == nil)
		return -1;
	retry := 0;
	(nil, st) := str->splitstrl(err, "HTTP error: HTTP/1.");
	if(st != nil) {
		(nil, w) := sys->tokenize(st[len "HTTP error: ":], " ");
		if(tl w != nil) {
			case hd tl w {
			"408" or "409" or "429" or "500" or "502" or "503" or "504" or "529" =>
				retry = 1;
			}
		}
	}
	# An error that is a status is tried again, or not, by its status
	# alone: the words after it are the server's, and a 400 whose body
	# said "overloaded" was sent again four times.
	if(st == nil && (contains(err, "overloaded") || contains(err, "cannot connect")))
		retry = 1;
	# A backend that went quiet before any of the answer, once: a gateway
	# that starts a model per conversation stalls now and then, and the
	# same request then answers; a hung one is not waited on again.
	if(contains(err, "no-progress timeout")) {
		if(attempt > 0)
			return -1;
		retry = 1;
	}
	if(!retry)
		return -1;
	ms := RETRYBASEMS << attempt;
	(nil, ra) := str->splitstrl(err, "retry-after=");
	if(ra != nil) {
		(secs, nil) := str->toint(ra[len "retry-after=":], 10);
		if(secs > RETRYMAXMS / 1000)
			ms = RETRYMAXMS;	# (not multiplied: 3000000 s came out negative, "not worth retrying")
		else if(secs > 0)
			ms = secs * 1000;
	}
	if(ms > RETRYMAXMS)
		ms = RETRYMAXMS;
	return ms;
}

contains(s, sub: string): int
{
	(nil, r) := str->splitstrl(s, sub);
	return r != nil;
}

# What is missing when a local model service refuses: the CLI gateways
# and Ollama are host daemons InferNode does not start, and a bare
# "connection refused" on a port number did not say which one.
localgatehint(host, port: string): string
{
	if(host != "127.0.0.1" && host != "localhost")
		return "";
	case port {
	"11435" =>	return "; claude-gate is not running: start it on the host with tools/claude-gate/serve-claude-gate.sh";
	"11436" =>	return "; codex-gate is not running: start it on the host with tools/codex-gate/serve-codex-gate.sh";
	"11434" =>	return "; Ollama is not running: start it on the host (ollama serve)";
	}
	return "";
}

askanthropic(apikey, apiurl: string, req: ref AskRequest): (ref AskResponse, string)
{
	if(apiurl == nil || apiurl == "")
		apiurl = "api.anthropic.com";

	body := buildanthropicrequest(req);
	debugdump(body);

	headers := "Content-Type: application/json\r\n" +
		"x-api-key: " + apikey + "\r\n" +
		"anthropic-version: 2023-06-01\r\n";
	if(req.streamch != nil)
		headers += "Accept: text/event-stream\r\n";

	for(attempt := 0; ; attempt++) {
		(resp, err, shown) := anthropiconce(apiurl, headers, body, req);
		if(err == nil || shown || attempt >= MAXRETRIES)
			return (resp, err);
		ms := retrydelay(err, attempt);
		if(ms < 0)
			return (resp, err);
		sys->fprint(stderr(), "llmclient: %s; trying again in %d ms\n", err, ms);
		sys->sleep(ms);
	}
}

# One request.  shown is set when some of the answer reached the
# stream before the error.
anthropiconce(apiurl, headers, body: string, req: ref AskRequest): (ref AskResponse, string, int)
{
	(host, port) := apihostport(apiurl);
	if(req.streamch == nil) {
		(respbody, err) := httpspost(host, port, "/v1/messages", headers, body);
		if(err != nil)
			return (nil, "anthropic: " + err, 0);
		(r, perr) := parseanthropicresponse(respbody, req);
		return (r, perr, 0);
	}

	# Streaming: read the events as they arrive, so the text reaches
	# the stream file while it is written, not once the reply is whole.
	if((terr := tlsinit()) != nil)
		return (nil, "anthropic: " + terr, 0);
	reqdata := "POST /v1/messages HTTP/1.1\r\n" +
		"Host: " + hostheader("https", host, port) + "\r\n" +
		"Content-Length: " + string len array of byte body + "\r\n" +
		headers +
		"\r\n" + body;
	(r, err) := roundtrip("https", host, port, array of byte reqdata);
	if(err != nil)
		return (nil, "anthropic: " + err, 0);
	ant := newantstate();
	(resp, rerr, shown) := _sseconsume(r, req, ant);
	if(rerr == nil && ant.err != nil)
		rerr = ant.err;
	if(rerr != nil)
		return (resp, "anthropic: " + rerr, shown);
	return (resp, nil, 0);
}

# The API's host and port, from an apiurl of host or host:port.
apihostport(apiurl: string): (string, string)
{
	if(hasprefix(apiurl, "https://"))
		apiurl = apiurl[len "https://":];
	(apiurl, nil) = str->splitl(apiurl, "/");
	if(apiurl == nil || apiurl[0] == '[')
		return (apiurl, "443");
	(h, p) := str->splitl(apiurl, ":");
	if(len p < 2)
		return (h, "443");
	return (h, p[1:]);
}

# The request body, written to /tmp/llm-req-<n>.json when /tmp/llm-debug
# exists.
debugdump(body: string)
{
	(ok, nil) := sys->stat("/tmp/llm-debug");
	if(ok < 0)
		return;
	dpath := sys->sprint("/tmp/llm-req-%d.json", debugseq++);
	debugfd := sys->create(dpath, Sys->OWRITE, 8r600);
	if(debugfd != nil) {
		b := array of byte body;
		sys->write(debugfd, b, len b);
	}
}

# Output caps when the session sets none: room for a long reply or a
# whole file written in one call.  Streamed, a long generation cannot
# time out the request; unstreamed, it is kept shorter.
ANTSTREAMMAX: con 32000;
ANTMAX: con 16000;
LEGACYTHINKBUDGET: con 16000;	# thinking=max on a model that takes a budget

buildanthropicrequest(req: ref AskRequest): string
{
	gen := claudegen(req.model);
	mt := req.maxtokens;
	if(mt <= 0) {
		mt = ANTMAX;
		if(req.streamch != nil)
			mt = ANTSTREAMMAX;
	}

	# Thinking.  A current model thinks by its own default when nothing
	# is said; asked to think, it is told adaptive, its depth the
	# effort.  A legacy model takes a budget, below max_tokens, and no
	# temperature with it.
	thinking := "";
	if(req.thinkingtokens != 0) {
		if(gen == CLAUDE_LEGACY) {
			budget := req.thinkingtokens;
			if(budget < 0)
				budget = LEGACYTHINKBUDGET;
			if(budget < 1024)
				budget = 1024;
			if(mt <= budget)
				mt = budget + 4096;
			thinking = sys->sprint("{\"type\":\"enabled\",\"budget_tokens\":%d}", budget);
		} else
			thinking = "{\"type\":\"adaptive\"}";
	}
	effort := "";
	if(gen != CLAUDE_LEGACY)
		effort = anthropiceffort(req.reasoningeffort);

	s := "{";
	s += "\"model\":" + jquote(req.model) + ",";
	s += sys->sprint("\"max_tokens\":%d", mt);
	if(gen != CLAUDE_MODERN && !(gen == CLAUDE_LEGACY && thinking != ""))
		s += sys->sprint(",\"temperature\":%.2f", req.temperature);
	if(thinking != "")
		s += ",\"thinking\":" + thinking;
	if(effort != "")
		s += ",\"output_config\":{\"effort\":" + jquote(effort) + "}";

	# System prompt — cache_control marks it for Anthropic prompt caching.
	# The cache hierarchy is tools → system → messages; caching the system
	# block (along with tools below) means the entire static prefix is
	# served from cache on turns 2+ at 0.1× input token cost.
	if(req.systemprompt != "")
		s += ",\"system\":[{\"type\":\"text\",\"text\":" + jquote(req.systemprompt) +
			",\"cache_control\":{\"type\":\"ephemeral\"}}]";

	# Stream flag
	if(req.streamch != nil)
		s += ",\"stream\":true";

	# Messages
	s += ",\"messages\":[";
	first := 1;
	mi := 0;
	for(ml := req.messages; ml != nil; ml = tl ml) {
		m := hd ml;
		if(m.role == "system")
			continue;
		if(!first)
			s += ",";
		first = 0;
		msg := buildanthropicmessage(m);
		sys->fprint(stderr(), "llmclient: msg[%d] role=%s sc=%d content=%d\n",
			mi, m.role, len m.sc, len m.content);
		s += msg;
		mi++;
	}

	# The new prompt or tool results.  Its last block carries the
	# conversation's cache breakpoint: each step of a turn finds the
	# history up to the step before it in the cache, and pays for the
	# new part only.
	if(req.toolresults != nil) {
		if(!first)
			s += ",";
		s += buildtoolresultsmessage(req.toolresults, 1);
		sys->fprint(stderr(), "llmclient: msg[%d] appended tool_results\n", mi);
	} else if(req.prompt != "") {
		if(!first)
			s += ",";
		s += "{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":" + jquote(req.prompt) +
			",\"cache_control\":{\"type\":\"ephemeral\"}}]}";
		sys->fprint(stderr(), "llmclient: msg[%d] appended prompt (%d bytes)\n", mi, len req.prompt);
	}

	# Prefill, where the model takes one (legacy, and no tools)
	if(req.prefill != "" && req.tooldefs == nil && gen == CLAUDE_LEGACY)
		s += ",{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":" + jquote(req.prefill) + "}]}";

	s += "]";

	# Tool definitions — mark the last tool with cache_control so the
	# entire tools array is included in the cached prefix.
	if(req.tooldefs != nil) {
		s += ",\"tools\":[";
		tfirst := 1;
		for(tl2 := req.tooldefs; tl2 != nil; tl2 = tl tl2) {
			td := hd tl2;
			if(!tfirst)
				s += ",";
			tfirst = 0;
			s += "{\"name\":" + jquote(td.name) +
				",\"description\":" + jquote(td.description) +
				",\"input_schema\":" + td.inputschema;
			if(tl tl2 == nil)
				s += ",\"cache_control\":{\"type\":\"ephemeral\"}";
			s += "}";
		}
		s += "],\"tool_choice\":{\"type\":\"auto\"}";
	}

	s += "}";
	return s;
}

buildanthropicmessage(m: ref LlmMessage): string
{
	role := m.role;

	# If structured content exists, use it directly — but only after
	# verifying it parses as JSON. A malformed m.sc spliced in raw would
	# corrupt the whole request body; the OpenAI path already parses sc via
	# readjsonstring, so this mirrors that guard for the Anthropic path. On
	# the happy path (valid sc) the emitted bytes are unchanged.
	if(m.sc != "") {
		(jv, jerr) := readjsonstring(m.sc);
		if(jv != nil && jerr == "")
			return "{\"role\":" + jquote(role) + ",\"content\":" + m.sc + "}";
		# Malformed sc: fall through to the plain-text representation rather
		# than emit an invalid request.
	}

	# Plain text message — guard against empty text blocks
	content := m.content;
	if(content == "")
		content = "...";

	return "{\"role\":" + jquote(role) + ",\"content\":[{\"type\":\"text\",\"text\":" + jquote(content) + "}]}";
}

# The user message carrying tool results; with mark, its last block is
# the cache breakpoint.
buildtoolresultsmessage(results: list of ref ToolResult, mark: int): string
{
	s := "{\"role\":\"user\",\"content\":[";
	first := 1;
	for(; results != nil; results = tl results) {
		r := hd results;
		if(!first)
			s += ",";
		first = 0;
		if(r.tooluseid == "")	# the user's text, after the results
			s += "{\"type\":\"text\",\"text\":" + jquote(r.content);
		else
			s += "{\"type\":\"tool_result\",\"tool_use_id\":" + jquote(r.tooluseid) +
				",\"content\":" + jquote(r.content);
		if(mark && tl results == nil)
			s += ",\"cache_control\":{\"type\":\"ephemeral\"}";
		s += "}";
	}
	s += "]}";
	return s;
}

# ---- A response, as content blocks ----
#
# Both the whole response and the event stream are read into the same
# blocks, in the order the model wrote them, and the answer is built from
# those.  Thinking blocks are kept whole, signature and all: in a tool
# exchange the API must be given them back unchanged.

AntBlock: adt {
	kind:	string;		# text | thinking | redacted_thinking | tool_use
	text:	string;		# text; thinking
	sig:	string;		# thinking: signature; redacted_thinking: data
	id:	string;		# tool_use
	name:	string;
	input:	string;		# tool_use: its arguments, JSON
};

AntState: adt {
	blocks:		array of ref AntBlock;
	nblocks:	int;
	stopreason:	string;
	intokens:	int;		# input, cache reads and writes included
	outtokens:	int;
	err:		string;		# an error event in the stream
	shown:		int;		# some of the answer reached the stream
};

newantstate(): ref AntState
{
	return ref AntState(array[4] of ref AntBlock, 0, "", 0, 0, nil, 0);
}

# The most content blocks, or tool calls, one answer has.  The number
# is the API's (a block's "index"), and blocks up to it were made as
# asked: an index of 5000000 in one event filled the heap, which every
# program shares.  An answer has a handful.
MAXBLOCKS: con 1024;

antblock(st: ref AntState, idx: int): ref AntBlock
{
	if(idx < 0)
		idx = 0;
	if(idx >= MAXBLOCKS)
		return ref AntBlock("", "", "", "", "", "");	# no block of the answer: what is said of it is dropped
	if(idx >= len st.blocks) {
		nb := array[2 * idx + 4] of ref AntBlock;
		nb[0:] = st.blocks[0:st.nblocks];
		st.blocks = nb;
	}
	if(idx >= st.nblocks) {
		for(i := st.nblocks; i <= idx; i++)
			st.blocks[i] = ref AntBlock("", "", "", "", "", "");
		st.nblocks = idx + 1;
	}
	return st.blocks[idx];
}

jstr(jv: ref JValue, key: string): string
{
	if(jv == nil)
		return "";
	v := jv.get(key);
	if(v == nil)
		return "";
	pick sv := v {
	String =>
		return sv.s;
	}
	return "";
}

jint(jv: ref JValue, key: string): int
{
	if(jv == nil)
		return 0;
	v := jv.get(key);
	if(v == nil)
		return 0;
	pick iv := v {
	Int =>
		return int iv.value;
	}
	return 0;
}

# A block as the response gives it whole.
antsetblock(b: ref AntBlock, jv: ref JValue)
{
	b.kind = jstr(jv, "type");
	case b.kind {
	"text" =>
		b.text = jstr(jv, "text");
	"thinking" =>
		b.text = jstr(jv, "thinking");
		b.sig = jstr(jv, "signature");
	"redacted_thinking" =>
		b.sig = jstr(jv, "data");
	"tool_use" =>
		b.id = jstr(jv, "id");
		b.name = jstr(jv, "name");
		iv := jv.get("input");
		if(iv != nil)
			b.input = iv.text();
	}
}

antusage(st: ref AntState, u: ref JValue)
{
	if(u == nil)
		return;
	intok := jint(u, "input_tokens") + jint(u, "cache_creation_input_tokens") +
		jint(u, "cache_read_input_tokens");
	if(intok > 0)
		st.intokens = intok;
	if((out := jint(u, "output_tokens")) > 0)
		st.outtokens = out;
}

# One event of the stream.  Returns 1 at the message's end.
antevent(jv: ref JValue, st: ref AntState, req: ref AskRequest): int
{
	case jstr(jv, "type") {
	"message_start" =>
		if((msg := jv.get("message")) != nil)
			antusage(st, msg.get("usage"));
	"content_block_start" =>
		b := antblock(st, jint(jv, "index"));
		cb := jv.get("content_block");
		if(cb != nil)
			antsetblock(b, cb);
		if(b.kind == "tool_use")
			b.input = "";	# the deltas carry it
	"content_block_delta" =>
		b := antblock(st, jint(jv, "index"));
		delta := jv.get("delta");
		case jstr(delta, "type") {
		"text_delta" =>
			t := jstr(delta, "text");
			b.text += t;
			if(t != "" && req.streamch != nil) {
				st.shown = 1;
				alt {
					req.streamch <-= t => ;
					* => ;	# the display feed; the answer is b.text
				}
			}
		"thinking_delta" =>
			b.text += jstr(delta, "thinking");
		"signature_delta" =>
			b.sig += jstr(delta, "signature");
		"input_json_delta" =>
			b.input += jstr(delta, "partial_json");
		}
	"message_delta" =>
		if((sr := jstr(jv.get("delta"), "stop_reason")) != "")
			st.stopreason = sr;
		antusage(st, jv.get("usage"));
	"message_stop" =>
		return 1;
	"error" =>
		e := jv.get("error");
		st.err = jstr(e, "type") + ": " + jstr(e, "message");
		return 1;
	}
	return 0;
}

# The STOP: line for a stop reason.  max_tokens is said as such: a reply
# cut short, and any tool call in it perhaps cut too, is not a finished
# turn.
stopline(reason: string): string
{
	case reason {
	"tool_use" or "tool_calls" =>
		return "STOP:tool_use\n";
	"max_tokens" or "length" =>
		return "STOP:max_tokens\n";
	"refusal" =>
		return "STOP:refusal\n";
	}
	return "STOP:end_turn\n";
}

antbuild(st: ref AntState, req: ref AskRequest): (ref AskResponse, string)
{
	tokens := st.intokens + st.outtokens;
	text := "";
	toollines: list of string;
	blocks: list of string;
	for(i := 0; i < st.nblocks; i++) {
		b := st.blocks[i];
		case b.kind {
		"text" =>
			if(b.text == "")
				continue;
			text += b.text;
			blocks = ("{\"type\":\"text\",\"text\":" + jquote(b.text) + "}") :: blocks;
		"thinking" =>
			blocks = ("{\"type\":\"thinking\",\"thinking\":" + jquote(b.text) +
				",\"signature\":" + jquote(b.sig) + "}") :: blocks;
		"redacted_thinking" =>
			blocks = ("{\"type\":\"redacted_thinking\",\"data\":" + jquote(b.sig) + "}") :: blocks;
		"tool_use" =>
			input := b.input;
			if(input == "")
				input = "{}";
			# Arguments cut off by max_tokens are not JSON; the
			# history must stay a valid request.
			(nil, jerr) := readjsonstring(input);
			if(jerr != nil)
				input = "{}";
			# Emit the model's JSON arguments verbatim; wirefmt->encodetool
			# escapes them safely (colons/backslashes/newlines). MCP tools
			# (mcp9p /call) consume JSON directly; the legacy /tool positional
			# projection happens at agentlib calltool — do NOT flatten here.
			toollines = wirefmt->encodetool(b.id, b.name, input) :: toollines;
			blocks = ("{\"type\":\"tool_use\",\"id\":" + jquote(b.id) +
				",\"name\":" + jquote(b.name) +
				",\"input\":" + input + "}") :: blocks;
		}
	}

	# No tools defined — plain text mode
	if(req.tooldefs == nil) {
		if(req.prefill != "" && claudegen(req.model) == CLAUDE_LEGACY && !hasprefix(text, req.prefill))
			text = req.prefill + text;
		return (ref AskResponse(text, "", tokens), nil);
	}

	structjson := "";
	if(blocks != nil)
		structjson = "[" + joinrev(blocks, ",") + "]";
	response := stopline(st.stopreason);
	response += joinrev(toollines, "\n");
	if(toollines != nil)
		response += "\n";
	response += textafter(text);
	return (ref AskResponse(response, structjson, tokens), nil);
}

# A tool call's arguments as they go into the stored turn: the JSON
# object they are, written out again, or {} if they are not one.  The
# model's text was put into the turn's JSON as it came, so arguments
# that were not JSON made the stored turn unreadable, and ones that
# closed the object early added blocks of their own to it.
objectjson(args: string): string
{
	if(args == "")
		return "{}";
	(jv, err) := readjsonstring(args);
	if(err != nil || jv == nil)
		return "{}";
	pick o := jv {
	Object =>
		return o.text();
	}
	return "{}";
}

# The answer's text, as it follows the STOP: line and the TOOL: lines.
# The tool calls are the TOOL: lines before the first line that is not
# one, so text that itself begins "TOOL:" (a model quoting what it
# read) was one more call to whoever parsed the answer.  It is put
# after an empty line, which ends the calls.
textafter(text: string): string
{
	if(hasprefix(text, "TOOL:"))
		return "\n" + text;
	return text;
}

parseanthropicresponse(body: string, req: ref AskRequest): (ref AskResponse, string)
{
	(jv, jerr) := readjsonstring(body);
	if(jerr != nil)
		return (nil, "anthropic: parse error: " + jerr);

	# Check for error response
	errv := jv.get("error");
	if(errv != nil) {
		emsg := errv.get("message");
		if(emsg != nil) {
			pick em := emsg {
			String => return (nil, em.s);
			}
		}
		return (nil, "anthropic: API error");
	}

	content := jv.get("content");
	if(content == nil)
		return (nil, "anthropic: no content in response");

	st := newantstate();
	st.stopreason = jstr(jv, "stop_reason");
	antusage(st, jv.get("usage"));
	pick ca := content {
	Array =>
		for(i := 0; i < len ca.a; i++)
			antsetblock(antblock(st, i), ca.a[i]);
	}
	return antbuild(st, req);
}

# The events of a whole streamed body, as the tests and a buffered
# reader have them.
parseanthropicsse(body: string, req: ref AskRequest): (ref AskResponse, string)
{
	st := newantstate();
	for(lines := splitlines(body); lines != nil; lines = tl lines) {
		line := stripnl(hd lines);
		if(!hasprefix(line, "data: "))
			continue;
		(jv, jerr) := readjsonstring(line[6:]);
		if(jerr != nil)
			continue;
		if(antevent(jv, st, req))
			break;
	}
	if(st.err != nil)
		return (nil, "anthropic: " + st.err);
	return antbuild(st, req);
}

# ==================== OpenAI-Compatible API ====================

# Streaming OpenAI dispatch — used when req.streamch != nil. Reads
# the HTTP response incrementally and forwards `delta.content` chunks
# to req.streamch as they arrive on the wire, instead of buffering
# the full body and replaying chunks in a burst.
#
# Failure-mode change vs. the buffered path: when the read stalls
# mid-response, the caller still gets back whatever content arrived
# before the stall (in fulltext) plus a non-nil error string. The
# old code would return (nil, err) and the user would see nothing.
askopenaistream(baseurl, apikey: string, req: ref AskRequest): (ref AskResponse, string, int)
{
	if(baseurl == nil || baseurl == "")
		baseurl = "http://localhost:11434/v1";

	body := buildopenairequestjson(req);

	(scheme, host, port, path, uerr) := parseurl(baseurl + "/chat/completions");
	if(uerr != nil)
		return (nil, "openai: " + uerr, 0);

	headers := "Content-Type: application/json\r\n";
	if(apikey != nil && apikey != "" && apikey != "not-needed")
		headers += "Authorization: Bearer " + apikey + "\r\n";

	contentlen := len array of byte body;
	reqdata := "POST " + path + " HTTP/1.1\r\n" +
		"Host: " + hostheader(scheme, host, port) + "\r\n" +
		"Content-Length: " + string contentlen + "\r\n" +
		headers +
		"\r\n" + body;

	if(scheme == "https" && (terr := tlsinit()) != nil)
		return (nil, "openai: " + terr, 0);
	(r, err) := roundtrip(scheme, host, port, array of byte reqdata);
	if(err != nil)
		return (nil, "openai: " + err, 0);
	(resp, rerr, shown) := _sseconsume(r, req, nil);
	if(rerr != nil)
		return (resp, "openai: " + rerr, shown);
	return (resp, nil, 0);
}

# Incremental SSE consumer.  Reads the body of a response whose
# header roundtrip has read, through:
#   1. Status line check
#   2. SSE event drain via _ssedrain_lines, which hands each complete
#      `data: ...` line to _ssehandle_event (OpenAI) or antevent
#      (Anthropic, when ant is given), forwarding text deltas to
#      req.streamch in real time
#   3. The rest of the body after the stream's last event (the
#      chunked terminator), so that the connection can be used again
#
# The connection goes back to the pool only once the body has been
# read to its end; a stream cut short, timed out or abandoned closes
# it.  A cancel (llmsrv's killgrp) kills this proc with the connection
# still taken: it is never put back.
#
# Per-read no-progress watchdog (HResp.next): HTTP_NO_PROGRESS_MS
# without any bytes triggers a hangup, but a successful read at any
# time resets the timer.
#
# On timeout, returns the partial response (fulltext + tool calls
# accumulated so far) plus an error string. Caller decides what to
# do with the partial.
#
# A status other than 200 is an error that says what the server said:
# its body (the API's own message) and its Retry-After, as
# "retry-after=<s>", for retrydelay.
ERRBODYMAX: con 4096;

_sseconsume(r: ref HResp, req: ref AskRequest, ant: ref AntState): (ref AskResponse, string, int)
{
	st := ref _SseState("", 0, "", nil, nil, nil, 0, "");
	bodybuf := array[0] of byte;
	status := r.status;
	httperr := "";
	# Whether the body is a plain chat.completion object rather than SSE:
	# -1 not yet known (nothing but whitespace so far), 0 SSE, 1 JSON.
	# Some OpenAI-shape backends (the local Devstral chat_server.py, vLLM
	# with streaming off) ignore "stream": true and send one JSON body;
	# its `data: ` lines would never come, and the reply would be lost.
	# See tests/llmclient_sse_fallback_test.b.
	plainjson := -1;
	if(status != "" && !hasprefix(status, "HTTP/1.1 200") &&
	   !hasprefix(status, "HTTP/1.0 200")) {
		httperr = "HTTP error: " + strip(status);
		if((ra := httpheader(r.hdrs, "retry-after")) != "")
			httperr += " retry-after=" + ra;
		plainjson = 2;	# the error's body, kept to say
	}
	ssedone := 0;
	for(;;) {
		(d, end, terr) := r.next();
		if(terr != nil) {
			r.done(0);
			if(ssedone)
				break;	# the answer is whole; only its end is missing
			if(httperr != "")
				return (nil, httperr, 0);
			# Build partial response from whatever arrived
			if(ant != nil) {
				(aresp, nil) := antbuild(ant, req);
				return (aresp, terr, ant.shown);
			}
			(presp, nil) := _ssebuild_response(st, req);
			return (presp, sys->sprint("%s (got %d bytes of content, %d tool deltas)",
				terr, len st.fulltext, listlen(st.tcids)), st.shown);
		}
		if(!ssedone && len d > 0) {
			old := bodybuf;
			bodybuf = array[len old + len d] of byte;
			bodybuf[0:] = old;
			bodybuf[len old:] = d;
			if(plainjson == 2) {
				if(len bodybuf >= ERRBODYMAX) {
					r.done(0);
					break;
				}
			} else {
				if(plainjson < 0)
					plainjson = _sniffjson(bodybuf);
				if(plainjson == 0) {
					(remaining, sd) := _ssedrain_lines(bodybuf, st, req, ant);
					bodybuf = remaining;
					if(sd) {
						# what follows the last event is the body's
						# end, and should come at once
						ssedone = 1;
						r.drain = DRAINMS;
					}
				}
			}
		}
		if(end)
			break;
	}
	r.done(1);
	if(httperr != "") {
		eb := bodybuf;
		if(len eb > ERRBODYMAX)
			eb = eb[0:ERRBODYMAX];
		if(len eb > 0)
			httperr += ": " + strip(string eb);
		return (nil, httperr, 0);
	}
	rr: ref AskResponse;
	e: string;
	if(ant != nil) {
		if(plainjson == 1)
			(rr, e) = parseanthropicresponse(string bodybuf, req);
		else
			(rr, e) = antbuild(ant, req);
		return (rr, e, ant.shown);
	}
	if(plainjson == 1)
		(rr, e) = parseopenairesponse(string bodybuf, req);
	else
		(rr, e) = _ssebuild_response(st, req);
	return (rr, e, st.shown);
}

# The value of a header in an HTTP header block, by its name in any case.
httpheader(hdrs, name: string): string
{
	name = str->tolower(name) + ":";
	for(l := splitlines(hdrs); l != nil; l = tl l) {
		line := stripnl(hd l);
		if(len line > len name && str->tolower(line[0:len name]) == name)
			return strip(line[len name:]);
	}
	return "";
}

# Whether a response body is a plain JSON object (1), SSE (0), or not yet
# known because it holds only whitespace so far (-1).
_sniffjson(b: array of byte): int
{
	for(i := 0; i < len b; i++) {
		case int b[i] {
		' ' or '\t' or '\r' or '\n' =>
			;
		'{' =>
			return 1;
		* =>
			return 0;
		}
	}
	return -1;
}

askopenai(baseurl, apikey: string, req: ref AskRequest): (ref AskResponse, string)
{
	for(attempt := 0; ; attempt++) {
		(resp, err, shown) := askopenaionce(baseurl, apikey, req);
		if(err == nil || shown || attempt >= MAXRETRIES)
			return (resp, err);
		ms := retrydelay(err, attempt);
		if(ms < 0)
			return (resp, err);
		sys->fprint(stderr(), "llmclient: %s; trying again in %d ms\n", err, ms);
		sys->sleep(ms);
	}
}

askopenaionce(baseurl, apikey: string, req: ref AskRequest): (ref AskResponse, string, int)
{
	debugdump(buildopenairequestjson(req));
	# Streaming path — true incremental SSE consumption.
	# Forwards delta.content to req.streamch as it arrives on the
	# wire, not after buffering. On mid-response stall, returns
	# whatever content arrived plus an error so the caller can
	# distinguish "no data" from "stalled at chunk N."
	if(req.streamch != nil)
		return askopenaistream(baseurl, apikey, req);

	if(baseurl == nil || baseurl == "")
		baseurl = "http://localhost:11434/v1";

	body := buildopenairequestjson(req);

	(scheme, host, port, path, uerr) := parseurl(baseurl + "/chat/completions");
	if(uerr != nil)
		return (nil, "openai: " + uerr, 0);

	headers := "Content-Type: application/json\r\n";
	if(apikey != nil && apikey != "" && apikey != "not-needed")
		headers += "Authorization: Bearer " + apikey + "\r\n";

	respbody: string;
	err: string;

	if(scheme == "https")
		(respbody, err) = httpspost(host, port, path, headers, body);
	else
		(respbody, err) = httppost(host, port, path, headers, body);

	if(err != nil)
		return (nil, "openai: " + err, 0);

	(r, perr) := parseopenairesponse(respbody, req);
	return (r, perr, 0);
}

buildopenairequestjson(req: ref AskRequest): string
{
	s := "{";
	s += "\"model\":" + jquote(req.model) + ",";
	# No cap set: the server's own, which for vLLM, SGLang and Ollama is
	# what is left of the context.  A cap chosen here was either too
	# small (a whole file written in one call, cut off) or too large for
	# a small context (a 400).
	if(req.maxtokens > 0)
		s += sys->sprint("\"max_tokens\":%d,", req.maxtokens);
	s += sys->sprint("\"temperature\":%.2f", req.temperature);

	# Stream
	if(req.streamch != nil)
		s += ",\"stream\":true,\"stream_options\":{\"include_usage\":true}";

	# Two thinking-related fields, BOTH gated on model capability (INFR-132):
	#
	#   1. reasoning_effort (OpenAI-standard top-level field). Set by
	#      serve-profile via `llmsrv -r low` to optimise gpt-oss latency.
	#      Ollama's mistral REJECTS this field with "does not support
	#      thinking" even though it's OpenAI-standard — the field itself
	#      is a thinking-enable signal regardless of who standardised it.
	#
	#   2. options.think / options.think_level (Ollama-specific sub-object).
	#      Same constraint: gpt-oss requires it set, mistral can't have it.
	#
	# thinkmode() returns "" for models that don't support thinking at
	# all; in that case we omit BOTH fields. For models that do, we emit
	# both reasoning_effort (top-level) and options.think (Ollama).
	#
	# A model the table does not know is asked to think only when the
	# session asks it to (thinking set), with reasoning_effort alone, the
	# field OpenAI, vLLM, SGLang and Ollama all take; one that cannot
	# think says so in its error.
	thinkopts := thinkmode(req.model, req.thinkingtokens);
	if(thinkopts != "") {
		if(req.reasoningeffort != "")
			s += sys->sprint(",\"reasoning_effort\":%s",
				jquote(req.reasoningeffort));
		s += ",\"options\":" + thinkopts;
	} else if(req.thinkingtokens != 0) {
		effort := req.reasoningeffort;
		if(effort == "")
			effort = thinklevel(req.thinkingtokens);
		s += sys->sprint(",\"reasoning_effort\":%s", jquote(effort));
	}

	# Messages
	s += ",\"messages\":[";
	first := 1;

	# System prompt
	if(req.systemprompt != "") {
		s += "{\"role\":\"system\",\"content\":" + jquote(req.systemprompt) + "}";
		first = 0;
	}

	# History (system messages merged into system prompt above)
	for(ml := req.messages; ml != nil; ml = tl ml) {
		m := hd ml;
		if(m.role == "system") {
			if(!first) s += ",";
			first = 0;
			s += "{\"role\":\"system\",\"content\":" + jquote(m.content) + "}";
			continue;
		}
		if(m.sc != "" && m.role == "assistant") {
			if(!first) s += ",";
			first = 0;
			s += buildopenaitoolmessage(m);
		} else if(m.sc != "" && m.role == "user") {
			s += buildopenaitoolresultmessages(m, first);
			first = 0;
		} else {
			if(!first) s += ",";
			first = 0;
			s += "{\"role\":" + jquote(m.role) + ",\"content\":" + jquote(m.content) + "}";
		}
	}

	# New prompt or tool results
	if(req.toolresults != nil) {
		for(trl := req.toolresults; trl != nil; trl = tl trl) {
			r := hd trl;
			if(!first) s += ",";
			first = 0;
			if(r.tooluseid == "")	# the user's text, after the results
				s += "{\"role\":\"user\",\"content\":" + jquote(r.content) + "}";
			else
				s += "{\"role\":\"tool\",\"content\":" + jquote(r.content) +
					",\"tool_call_id\":" + jquote(r.tooluseid) + "}";
		}
	} else if(req.prompt != "") {
		if(!first) s += ",";
		first = 0;
		s += "{\"role\":\"user\",\"content\":" + jquote(req.prompt) + "}";
	}

	s += "]";

	# Tool definitions
	if(req.tooldefs != nil) {
		s += ",\"tools\":[";
		tfirst := 1;
		for(tdl := req.tooldefs; tdl != nil; tdl = tl tdl) {
			td := hd tdl;
			if(!tfirst) s += ",";
			tfirst = 0;
			s += "{\"type\":\"function\",\"function\":{" +
				"\"name\":" + jquote(td.name) + "," +
				"\"description\":" + jquote(td.description) + "," +
				"\"parameters\":" + td.inputschema + "}}";
		}
		s += "],\"tool_choice\":\"auto\"";
	}

	s += "}";
	return s;
}

buildopenaitoolmessage(m: ref LlmMessage): string
{
	# Reconstruct assistant message with tool_calls from structured content
	(jv, jerr) := readjsonstring(m.sc);
	if(jerr != nil)
		return "{\"role\":\"assistant\",\"content\":" + jquote(m.content) + "}";

	content := "";
	toolcalls := "";
	tcfirst := 1;
	idx := 0;

	pick a := jv {
	Array =>
		for(i := 0; i < len a.a; i++) {
			block := a.a[i];
			typev := block.get("type");
			if(typev == nil) continue;
			typestr := "";
			pick tv := typev { String => typestr = tv.s; }

			case typestr {
			"text" =>
				textv := block.get("text");
				if(textv != nil) pick tv := textv { String => content += tv.s; }
			"tool_use" =>
				idv := block.get("id");
				namev := block.get("name");
				inputv := block.get("input");
				id := "";
				name := "";
				inputjson := "{}";
				if(idv != nil) pick iv := idv { String => id = iv.s; }
				if(namev != nil) pick nv := namev { String => name = nv.s; }
				if(inputv != nil) inputjson = inputv.text();

				if(!tcfirst) toolcalls += ",";
				tcfirst = 0;
				toolcalls += sys->sprint("{\"index\":%d,\"id\":%s,\"type\":\"function\",\"function\":{\"name\":%s,\"arguments\":%s}}",
					idx, jquote(id), jquote(name), jquote(inputjson));
				idx++;
			}
		}
	}

	s := "{\"role\":\"assistant\"";
	if(content != "")
		s += ",\"content\":" + jquote(content);
	else
		s += ",\"content\":\"\"";
	if(toolcalls != "")
		s += ",\"tool_calls\":[" + toolcalls + "]";
	s += "}";
	return s;
}

# Convert a user-role message with Anthropic tool_result structured content
# into OpenAI-format {"role":"tool"} messages.  Each tool_result block becomes
# a separate message with tool_call_id and content.
buildopenaitoolresultmessages(m: ref LlmMessage, first: int): string
{
	(jv, jerr) := readjsonstring(m.sc);
	if(jerr != nil) {
		# Fallback: emit as plain user message
		s := "";
		if(!first) s += ",";
		s += "{\"role\":\"user\",\"content\":" + jquote(m.content) + "}";
		return s;
	}

	s := "";
	pick a := jv {
	Array =>
		for(i := 0; i < len a.a; i++) {
			block := a.a[i];
			typev := block.get("type");
			if(typev == nil) continue;
			typestr := "";
			pick tv := typev { String => typestr = tv.s; }
			if(typestr != "tool_result")
				continue;

			idv := block.get("tool_use_id");
			contentv := block.get("content");
			id := "";
			content := "";
			if(idv != nil) pick iv := idv { String => id = iv.s; }
			if(contentv != nil) pick cv := contentv { String => content = cv.s; }

			if(!first || s != "") s += ",";
			s += "{\"role\":\"tool\",\"content\":" + jquote(content) +
				",\"tool_call_id\":" + jquote(id) + "}";
		}
		# The user's text sent with the results follows them.
		for(i = 0; i < len a.a; i++) {
			block := a.a[i];
			if(jstr(block, "type") != "text")
				continue;
			if(!first || s != "") s += ",";
			s += "{\"role\":\"user\",\"content\":" + jquote(jstr(block, "text")) + "}";
		}
	}

	if(s == "") {
		# No tool_result blocks found; emit as plain user message
		if(!first) s += ",";
		s += "{\"role\":\"user\",\"content\":" + jquote(m.content) + "}";
	}
	return s;
}

# The effort a thinking budget asks for: up to 10000 low, to 20000
# medium, more (or max, -1) high.
thinklevel(tokens: int): string
{
	if(tokens > 0 && tokens <= 10000)
		return "low";
	if(tokens > 0 && tokens <= 20000)
		return "medium";
	return "high";
}

thinkoptions(tokens: int): string
{
	# Retained for backward compatibility with any in-tree caller that
	# can't pass a model name. New code should call thinkmode(model,
	# tokens) instead — see INFR-132.
	if(tokens == 0)
		return "{\"think\":false}";
	level := "high";
	if(tokens > 0 && tokens <= 10000)
		level = "low";
	else if(tokens > 0 && tokens <= 20000)
		level = "medium";
	return "{\"think\":true,\"think_level\":\"" + level + "\"}";
}

# thinkmode emits the Ollama `options.think*` JSON object based on the
# *model's* capability, not just the requested budget. INFR-132.
#
# Operator-confirmed constraints (pdf, 2026-05):
#   - gpt-oss family REQUIRES think:true to function. Sending {think:false}
#     actively breaks it. Best default level is "low" — measured 15x faster
#     on tool-driven scenarios with no quality loss vs medium.
#   - Mistral family (via Ollama right now) does not support the
#     `reasoning_effort` / `options.think` fields. Sending either errors
#     the request with: `Error: "<model>" does not support thinking`.
#     Must be omitted entirely.
#
# Returns the JSON value for options.think (or the full options sub-object
# when needed) or "" to signal "do not emit the options key at all".
thinkmode(model: string, tokens: int): string
{
	if(hasprefix(model, "gpt-oss") || hasprefix(model, "deepseek-r1")) {
		# Thinking-required family. tokens==0 means "use the operator
		# default" — low — not "disable thinking".
		level := "low";
		if(tokens > 0 && tokens <= 10000)
			level = "low";
		else if(tokens > 0 && tokens <= 20000)
			level = "medium";
		else if(tokens > 20000)
			level = "high";
		return "{\"think\":true,\"think_level\":\"" + level + "\"}";
	}
	# Thinking-unsupported family: mistral, llama, plain qwen, etc.
	# Emitting nothing here causes the call site to drop the entire
	# options key from the request body. This is exactly what these
	# backends need.
	return "";
}

parseopenairesponse(body: string, req: ref AskRequest): (ref AskResponse, string)
{
	(jv, jerr) := readjsonstring(body);
	if(jerr != nil)
		return (nil, "openai: parse error: " + jerr);

	# Check for error
	errv := jv.get("error");
	if(errv != nil) {
		emsg := errv.get("message");
		if(emsg != nil) pick em := emsg { String => return (nil, em.s); }
		# Fall back to the error value's JSON text — gives the
		# operator something to grep for. Some backends (Ollama,
		# the Mac→Hephaestus path) return tiny non-standard error
		# bodies like {"error":"timeout"} where there is no
		# message field; "openai: API error" alone hid them.
		pick es := errv { String => return (nil, "openai: " + es.s); }
		return (nil, "openai: API error: " + errv.text());
	}

	# Extract tokens
	tokens := 0;
	usage := jv.get("usage");
	if(usage != nil) {
		tv := usage.get("total_tokens");
		if(tv != nil) pick t := tv { Int => tokens = int t.value; }
	}

	# Extract response
	choices := jv.get("choices");
	if(choices == nil)
		return (nil, "openai: no choices in response");

	responsetext := "";
	finishreason := "";
	toolcalls: list of (string, string, string);  # (id, name, args)

	pick ca := choices {
	Array =>
		if(len ca.a == 0)
			return (nil, "openai: empty choices");
		choice := ca.a[0];

		frv := choice.get("finish_reason");
		if(frv != nil) pick fr := frv { String => finishreason = fr.s; }

		msg := choice.get("message");
		if(msg != nil) {
			cv := msg.get("content");
			if(cv != nil) pick c := cv { String => responsetext = c.s; }

			tcv := msg.get("tool_calls");
			if(tcv != nil) {
				pick tca := tcv {
				Array =>
					for(i := 0; i < len tca.a; i++) {
						tc := tca.a[i];
						idv := tc.get("id");
						fnv := tc.get("function");
						id := "";
						name := "";
						args := "";
						if(idv != nil) pick iv := idv { String => id = iv.s; }
						if(fnv != nil) {
							nv := fnv.get("name");
							av := fnv.get("arguments");
							if(nv != nil) pick n := nv { String => name = n.s; }
							if(av != nil) pick a := av { String => args = a.s; }
						}
						toolcalls = (id, name, args) :: toolcalls;
					}
				}
			}
		}
	}

	if(tokens == 0)
		tokens = estimatetokens(responsetext);

	# Fallback: parse tool calls from text content if model didn't use structured API
	if(toolcalls == nil && responsetext != "" && req.tooldefs != nil) {
		(remaining, extracted) := extracttexttoolcalls(responsetext, req.tooldefs);
		if(extracted != nil) {
			toolcalls = extracted;
			responsetext = strip(remaining);
			finishreason = "tool_calls";
		}
	}

	# Plain text mode
	if(req.tooldefs == nil) {
		if(req.prefill != "" && !hasprefix(responsetext, req.prefill))
			responsetext = req.prefill + responsetext;
		return (ref AskResponse(responsetext, "", tokens), nil);
	}

	# Tool mode — build STOP: response
	textparts: list of string;
	toolentries: list of string;
	structblocks: list of string;

	if(responsetext != "") {
		textparts = responsetext :: nil;
		structblocks = ("{\"type\":\"text\",\"text\":" + jquote(responsetext) + "}") :: structblocks;
	}

	# Reverse toolcalls to restore original order
	revtc: list of (string, string, string);
	for(; toolcalls != nil; toolcalls = tl toolcalls)
		revtc = hd toolcalls :: revtc;

	for(; revtc != nil; revtc = tl revtc) {
		(id, name, rawargs) := hd revtc;
		# JSON verbatim; wirefmt escapes; flatten for legacy /tool is in calltool.
		toolentries = wirefmt->encodetool(id, name, rawargs) :: toolentries;
		inputjson := objectjson(rawargs);
		structblocks = ("{\"type\":\"tool_use\",\"id\":" + jquote(id) +
			",\"name\":" + jquote(name) +
			",\"input\":" + inputjson + "}") :: structblocks;
	}

	structjson := "";
	if(structblocks != nil)
		structjson = "[" + joinrev(structblocks, ",") + "]";

	response := stopline(finishreason);
	response += joinrev(toolentries, "\n");
	if(toolentries != nil)
		response += "\n";
	response += textafter(joinrev(textparts, ""));

	return (ref AskResponse(response, structjson, tokens), nil);
}

# Streaming SSE state — accumulated across multiple `data: {...}` events.
# Lives inside _ssehandle_event (called per-event) and in the new
# askopenaistream / parseopenaisseresponse drivers. ref adt so callers
# can mutate via the helper without passing 6 separate by-ref params.
_SseState: adt {
	fulltext:     string;
	tokens:       int;
	finishreason: string;
	# Tool-call delta accumulation. Parallel lists as maps
	# (index → id, name, args). Each new SSE event may extend
	# any of these.
	tcids:    list of string;
	tcnames:  list of string;
	tcargs:   list of string;
	shown:    int;	# some of the answer reached the stream
	err:      string;	# an error event in the stream: the answer is that
};

# Process one parsed SSE event JSON value into the running state.
# Mutates `st` in place (it's a ref adt — list reassignments survive
# because the adt itself is shared).
_ssehandle_event(jv: ref JValue, st: ref _SseState, req: ref AskRequest)
{
	# An error in the stream ({"error": {...}} in place of a chunk), as
	# OpenAI sends one that comes after the 200 and as the CLI gates send
	# a refused login or a spent quota: the answer is the error.  Taken
	# for a chunk with no choices, it was an empty reply, which the agent
	# was nudged to answer twice, and the user never told why.
	if((errv := jv.get("error")) != nil) {
		st.err = errtext(errv);
		return;
	}
	# Usage
	usagev := jv.get("usage");
	if(usagev != nil) {
		tv := usagev.get("total_tokens");
		if(tv != nil) pick t := tv { Int => st.tokens = int t.value; }
	}

	# Choices
	choices := jv.get("choices");
	if(choices == nil)
		return;
	pick ca := choices {
	Array =>
		if(len ca.a == 0)
			return;
		choice := ca.a[0];

		# Finish reason
		frv := choice.get("finish_reason");
		if(frv != nil) pick fr := frv { String => if(fr.s != "") st.finishreason = fr.s; }

		delta := choice.get("delta");
		if(delta == nil)
			return;

		# Text delta — append to fulltext AND forward to streamch
		# (non-blocking; drops on full because streamch is the live
		# display feed, not the authoritative response — fulltext is).
		cv := delta.get("content");
		if(cv != nil) {
			pick c := cv {
			String =>
				# The whole text so far, sent again in a chunk of its own:
				# SGLang (gpt-oss, with its tool-call parser) was seen to,
				# and the reply was shown and kept twice over.  No reply
				# repeats all of itself in one chunk; it is dropped.
				if(c.s != "" && len c.s >= 32 && c.s == st.fulltext)
					;
				else if(c.s != "") {
					st.fulltext += c.s;
					if(req.streamch != nil) {
						st.shown = 1;
						alt {
							req.streamch <-= c.s => ;
							* => ;
						}
					}
				}
			}
		}

		# Tool-call deltas
		tcv := delta.get("tool_calls");
		if(tcv != nil) {
			pick tca := tcv {
			Array =>
				for(i := 0; i < len tca.a; i++) {
					tc := tca.a[i];
					idxv := tc.get("index");
					idx := 0;
					if(idxv != nil) pick iv := idxv { Int => idx = int iv.value; }
					if(idx < 0 || idx >= MAXBLOCKS)
						continue;	# (see MAXBLOCKS)
					while(listlen(st.tcids) <= idx) {
						st.tcids = append(st.tcids, "");
						st.tcnames = append(st.tcnames, "");
						st.tcargs = append(st.tcargs, "");
					}
					idv := tc.get("id");
					if(idv != nil) pick iv := idv { String => if(iv.s != "") st.tcids = listset(st.tcids, idx, iv.s); }
					fnv := tc.get("function");
					if(fnv != nil) {
						nv := fnv.get("name");
						if(nv != nil) pick n := nv { String => if(n.s != "") st.tcnames = listset(st.tcnames, idx, listget(st.tcnames, idx) + n.s); }
						av := fnv.get("arguments");
						if(av != nil) pick a := av { String => st.tcargs = listset(st.tcargs, idx, listget(st.tcargs, idx) + a.s); }
					}
				}
			}
		}
	}
}

# Build the final AskResponse from the accumulated SSE state.
# Shared between the streaming driver (askopenaistream) and the
# buffered fallback (parseopenaisseresponse).
# An error value's words: its message, else its type, else its JSON.
errtext(errv: ref JValue): string
{
	pick es := errv { String => return es.s; }
	m := jstr(errv, "message");
	t := jstr(errv, "type");
	if(m != "" && t != "")
		return t + ": " + m;
	if(m != "")
		return m;
	if(t != "")
		return t;
	return "API error: " + errv.text();
}

_ssebuild_response(st: ref _SseState, req: ref AskRequest): (ref AskResponse, string)
{
	if(st.err != "")
		return (nil, st.err);
	if(st.tokens == 0)
		st.tokens = estimatetokens(st.fulltext);

	# Text tool-call fallback for models that emit tools as plain text
	if(st.tcids == nil && st.fulltext != "" && req.tooldefs != nil) {
		(remaining, extracted) := extracttexttoolcalls(st.fulltext, req.tooldefs);
		if(extracted != nil) {
			for(el := extracted; el != nil; el = tl el) {
				(eid, ename, eargs) := hd el;
				st.tcids = append(st.tcids, eid);
				st.tcnames = append(st.tcnames, ename);
				st.tcargs = append(st.tcargs, eargs);
			}
			st.fulltext = strip(remaining);
			st.finishreason = "tool_calls";
		}
	}

	# Plain text mode
	if(req.tooldefs == nil) {
		if(req.prefill != "" && !hasprefix(st.fulltext, req.prefill))
			st.fulltext = req.prefill + st.fulltext;
		return (ref AskResponse(st.fulltext, "", st.tokens), nil);
	}

	# Tool mode
	textparts: list of string;
	toolentries: list of string;
	structblocks: list of string;

	if(st.fulltext != "") {
		textparts = st.fulltext :: nil;
		structblocks = ("{\"type\":\"text\",\"text\":" + jquote(st.fulltext) + "}") :: nil;
	}

	n := listlen(st.tcids);
	for(i := 0; i < n; i++) {
		id := listget(st.tcids, i);
		name := listget(st.tcnames, i);
		rawargs := listget(st.tcargs, i);
		# JSON verbatim; wirefmt escapes; flatten for legacy /tool is in calltool.
		toolentries = wirefmt->encodetool(id, name, rawargs) :: toolentries;
		inputjson := objectjson(rawargs);
		structblocks = ("{\"type\":\"tool_use\",\"id\":" + jquote(id) +
			",\"name\":" + jquote(name) +
			",\"input\":" + inputjson + "}") :: structblocks;
	}

	structjson := "";
	if(structblocks != nil)
		structjson = "[" + joinrev(structblocks, ",") + "]";

	response := stopline(st.finishreason);
	response += joinrev(toolentries, "\n");
	if(toolentries != nil)
		response += "\n";
	response += textafter(joinrev(textparts, ""));

	return (ref AskResponse(response, structjson, st.tokens), nil);
}

# Drain whole `data: {...}` lines out of `buf`, calling
# _ssehandle_event for each. Returns (remaining_partial_line, done_flag).
# `done_flag` = 1 iff `data: [DONE]` was seen.
# Also tolerates Transfer-Encoding chunked size lines (`42\r\n`) that
# show up inline — they don't start with "data: " so they're skipped.
_ssedrain_lines(buf: array of byte, st: ref _SseState, req: ref AskRequest, ant: ref AntState): (array of byte, int)
{
	start := 0;
	done := 0;
	for(i := 0; i < len buf; i++) {
		if(buf[i] != byte '\n')
			continue;
		# Extract line buf[start:i], strip trailing \r
		end := i;
		if(end > start && buf[end-1] == byte '\r')
			end--;
		line := string buf[start:end];
		start = i + 1;
		if(line == "")
			continue;
		if(!hasprefix(line, "data: "))
			continue;
		data := line[6:];
		if(data == "[DONE]") {
			done = 1;
			break;
		}
		(jv, jerr) := readjsonstring(data);
		if(jerr != nil)
			continue;
		if(ant != nil) {
			if(antevent(jv, ant, req)) {
				done = 1;
				break;
			}
			continue;
		}
		_ssehandle_event(jv, st, req);
		if(st.err != "") {
			done = 1;
			break;
		}
	}
	# Anything from `start` onwards is the trailing partial line —
	# return it so the caller carries it forward to the next read.
	if(start < len buf)
		return (buf[start:], done);
	return (array[0] of byte, done);
}

parseopenaisseresponse(body: string, req: ref AskRequest): (ref AskResponse, string)
{
	# Backward-compat: if the server ignored `stream: true` and returned a
	# complete chat.completion object instead of SSE, fall back to the
	# non-streaming parser. Detected by a leading '{' after any whitespace.
	# Some OpenAI-shape backends (e.g. the local Devstral chat_server.py)
	# don't implement streaming and silently return a single JSON body.
	# See tests/llmclient_sse_fallback_test.b.
	stripped := body;
	wsi := 0;
	for(; wsi < len stripped; wsi++)
		if(stripped[wsi] != ' ' && stripped[wsi] != '\t' && stripped[wsi] != '\r' && stripped[wsi] != '\n')
			break;
	if(wsi > 0 && wsi < len stripped)
		stripped = stripped[wsi:];
	if(len stripped > 0 && stripped[0] == '{')
		return parseopenairesponse(body, req);

	# Buffered-body SSE parse — used when the whole response was read
	# in one go (askopenaistream's non-streaming peer, error fallback,
	# or the existing fallback tests). For true incremental streaming,
	# askopenaistream uses _ssehandle_event + _ssebuild_response directly.
	st := ref _SseState("", 0, "", nil, nil, nil, 0, "");
	lines := splitlines(body);
	for(; lines != nil; lines = tl lines) {
		line := hd lines;
		line = stripnl(line);
		if(line == "")
			continue;
		if(!hasprefix(line, "data: "))
			continue;
		data := line[6:];
		if(data == "[DONE]")
			break;
		(jv, jerr) := readjsonstring(data);
		if(jerr != nil)
			continue;
		_ssehandle_event(jv, st, req);
		if(st.err != "")
			break;
	}
	return _ssebuild_response(st, req);
}

# ==================== Fallback Text Tool Call Parser ====================

# extracttexttoolcalls scans content text for tool calls embedded as text
# when models (e.g. Ollama/Qwen) don't use the structured tool_calls API.
# Supported formats:
#   1. <function=name>\n<parameter=args>\nvalue\n</parameter>\n</function>
#   2. <tool_call>\n{"name": "...", "arguments": {...}}\n</tool_call>
#   3. <|tool_call|>\n{"name": "...", "arguments": {...}}\n<|/tool_call|>
# Returns (remaining_text, list of (id, name, args) tuples).
extracttexttoolcalls(content: string, tooldefs: list of ref ToolDef): (string, list of (string, string, string))
{
	calls: list of (string, string, string);
	remaining := "";
	nextid := 0;

	i := 0;
	while(i < len content) {
		# Try [TOOL_CALLS]/<SPECIAL_66> array (Mistral chat-template
		# leakage when Ollama doesn't translate the special token).
		(matched0, end0, multi) := trytoolcallsarray(content, i);
		if(matched0) {
			for(; multi != nil; multi = tl multi) {
				(mname, margs) := hd multi;
				if(validtoolname(mname, tooldefs)) {
					id := sys->sprint("fallback_%d", nextid++);
					calls = (id, mname, margs) :: calls;
				}
			}
			i = end0;
			continue;
		}

		# Try <function=name> format
		(matched, end, name, args) := tryfunctiontag(content, i);
		if(matched) {
			if(validtoolname(name, tooldefs)) {
				id := sys->sprint("fallback_%d", nextid++);
				calls = (id, name, args) :: calls;
			}
			i = end;
			continue;
		}

		# Try <tool_call> format
		(matched2, end2, name2, args2) := trytoolcalltag(content, i, "<tool_call>", "</tool_call>");
		if(matched2) {
			if(validtoolname(name2, tooldefs)) {
				id := sys->sprint("fallback_%d", nextid++);
				calls = (id, name2, args2) :: calls;
			}
			i = end2;
			continue;
		}

		# Try <|tool_call|> format
		(matched3, end3, name3, args3) := trytoolcalltag(content, i, "<|tool_call|>", "<|/tool_call|>");
		if(matched3) {
			if(validtoolname(name3, tooldefs)) {
				id := sys->sprint("fallback_%d", nextid++);
				calls = (id, name3, args3) :: calls;
			}
			i = end3;
			continue;
		}

		# Not a tool call tag — accumulate as remaining text
		remaining[len remaining] = content[i];
		i++;
	}

	if(calls == nil)
		return (content, nil);

	count := 0;
	for(cl := calls; cl != nil; cl = tl cl)
		count++;
	sys->fprint(stderr(), "llmclient: fallback tool parser: extracted %d tool calls from text\n", count);

	# Reverse calls to preserve original order
	rev: list of (string, string, string);
	for(; calls != nil; calls = tl calls)
		rev = hd calls :: rev;

	return (remaining, rev);
}

# tryfunctiontag attempts to parse <function=name>...<parameter=...>...</parameter>...</function>
# starting at position pos in s.
# Returns (matched, end_pos, name, args_json).
tryfunctiontag(s: string, pos: int): (int, int, string, string)
{
	tag := "<function=";
	if(pos + len tag >= len s || s[pos:pos+len tag] != tag)
		return (0, 0, "", "");

	# Find the closing > of <function=name>
	namestart := pos + len tag;
	nameend := namestart;
	while(nameend < len s && s[nameend] != '>')
		nameend++;
	if(nameend >= len s)
		return (0, 0, "", "");
	name := s[namestart:nameend];
	i := nameend + 1;

	# Skip whitespace/newlines
	while(i < len s && (s[i] == '\n' || s[i] == '\r' || s[i] == ' ' || s[i] == '\t'))
		i++;

	# Collect argument value — look for <parameter=...>value</parameter> blocks
	argsobj := "{";
	argfirst := 1;
	while(i < len s) {
		ptag := "<parameter=";
		if(i + len ptag < len s && s[i:i+len ptag] == ptag) {
			# Parse parameter name
			pnamestart := i + len ptag;
			pnameend := pnamestart;
			while(pnameend < len s && s[pnameend] != '>')
				pnameend++;
			if(pnameend >= len s)
				break;
			pname := s[pnamestart:pnameend];
			j := pnameend + 1;

			# Skip leading newline
			if(j < len s && s[j] == '\n')
				j++;

			# Collect value until </parameter>
			endptag := "</parameter>";
			pval := "";
			while(j + len endptag <= len s && s[j:j+len endptag] != endptag) {
				pval[len pval] = s[j];
				j++;
			}
			if(j + len endptag <= len s)
				j += len endptag;

			# Strip trailing newline from value
			while(len pval > 0 && (pval[len pval-1] == '\n' || pval[len pval-1] == '\r'))
				pval = pval[:len pval-1];

			if(!argfirst)
				argsobj += ",";
			argfirst = 0;
			argsobj += jquote(pname) + ":" + jquote(pval);
			i = j;
		} else {
			# Check for </function>
			endtag := "</function>";
			if(i + len endtag <= len s && s[i:i+len endtag] == endtag) {
				i += len endtag;
				break;
			}
			# Skip whitespace between parameters
			i++;
		}
	}
	argsobj += "}";

	return (1, i, name, argsobj);
}

# trytoolcalltag attempts to parse <tool_call>...</tool_call> or <|tool_call|>...</|tool_call|>
# JSON content, starting at position pos in s.
# Returns (matched, end_pos, name, args_json).
trytoolcalltag(s: string, pos: int, opentag, closetag: string): (int, int, string, string)
{
	if(pos + len opentag > len s || s[pos:pos+len opentag] != opentag)
		return (0, 0, "", "");

	# Find the close tag
	j := pos + len opentag;
	bodystart := j;
	while(j + len closetag <= len s && s[j:j+len closetag] != closetag)
		j++;
	if(j + len closetag > len s)
		return (0, 0, "", "");

	body := strip(s[bodystart:j]);
	endpos := j + len closetag;

	# Parse JSON body: {"name": "...", "arguments": {...}}
	(jv, jerr) := readjsonstring(body);
	if(jerr != nil)
		return (0, 0, "", "");

	namev := jv.get("name");
	name := "";
	if(namev != nil) pick nv := namev { String => name = nv.s; }
	if(name == "")
		return (0, 0, "", "");

	argsv := jv.get("arguments");
	args := "{}";
	if(argsv != nil)
		args = argsv.text();

	return (1, endpos, name, args);
}

# trytoolcallsarray: Mistral [TOOL_CALLS]/<SPECIAL_66> marker followed by
# a JSON array of {name, arguments} objects. Used when the chat-template
# special token leaks into chat content — observed with Ollama serving
# Devstral fine-tunes that emit a text preamble before the tool call,
# breaking Ollama's "tool_calls must be the first thing in the assistant
# turn" parser. Returns (matched, end_pos, list of (name, args_json)).
trytoolcallsarray(s: string, pos: int): (int, int, list of (string, string))
{
	# Match either canonical name or special-token text form
	m1 := "[TOOL_CALLS]";
	m2 := "<SPECIAL_66>";
	j := pos;
	if(pos + len m1 <= len s && s[pos:pos+len m1] == m1)
		j = pos + len m1;
	else if(pos + len m2 <= len s && s[pos:pos+len m2] == m2)
		j = pos + len m2;
	else
		return (0, 0, nil);

	# Skip whitespace before the array opener
	while(j < len s && (s[j] == ' ' || s[j] == '\t' || s[j] == '\n' || s[j] == '\r'))
		j++;

	if(j >= len s || s[j] != '[')
		return (0, 0, nil);

	# Find matching ']' with depth + string tracking so args containing
	# brackets in quoted strings don't fool us.
	start := j;
	depth := 0;
	inq := 0;
	esc := 0;
	while(j < len s) {
		c := s[j];
		if(esc) {
			esc = 0;
		} else if(inq) {
			if(c == '\\')
				esc = 1;
			else if(c == '"')
				inq = 0;
		} else {
			if(c == '"')
				inq = 1;
			else if(c == '[')
				depth++;
			else if(c == ']') {
				depth--;
				if(depth == 0) {
					j++;
					break;
				}
			}
		}
		j++;
	}
	if(depth != 0)
		return (0, 0, nil);

	body := s[start:j];
	(jv, jerr) := readjsonstring(body);
	if(jerr != nil)
		return (0, 0, nil);

	calls: list of (string, string);
	pick av := jv {
	Array =>
		for(k := 0; k < len av.a; k++) {
			entry := av.a[k];
			if(entry == nil)
				continue;
			namev := entry.get("name");
			name := "";
			if(namev != nil) pick nv := namev { String => name = nv.s; }
			if(name == "")
				continue;
			argsv := entry.get("arguments");
			args := "{}";
			if(argsv != nil)
				args = argsv.text();
			calls = (name, args) :: calls;
		}
	* =>
		return (0, 0, nil);
	}

	# Reverse to preserve original order
	rev: list of (string, string);
	for(; calls != nil; calls = tl calls)
		rev = hd calls :: rev;

	return (1, j, rev);
}

# validtoolname checks whether name matches one of the provided tool definitions.
validtoolname(name: string, tooldefs: list of ref ToolDef): int
{
	for(tl2 := tooldefs; tl2 != nil; tl2 = tl tl2) {
		if((hd tl2).name == name)
			return 1;
	}
	return 0;
}

# ==================== Public Utilities ====================

parsetoolresults(text: string): (list of ref ToolResult, string)
{
	lines := splitlines(text);
	if(lines == nil || hd lines != "TOOL_RESULTS")
		return (nil, "missing TOOL_RESULTS header");

	lines = tl lines;  # skip header
	results: list of ref ToolResult;

	while(lines != nil) {
		# Skip blank lines
		if(hd lines == "" || hd lines == "\r") {
			lines = tl lines;
			continue;
		}

		# Next non-empty line is tool_use_id ("-": the user's text)
		tooluseid := strip(hd lines);
		if(tooluseid == "-")
			tooluseid = "";
		lines = tl lines;

		# Collect content lines until "---" or end; a line of more
		# dashes was a line of content one dash shorter.
		contentlines: list of string;
		while(lines != nil && stripnl(hd lines) != "---") {
			line := hd lines;
			if(len stripnl(line) > 3 && alldashes(stripnl(line)))
				line = line[1:];
			contentlines = line :: contentlines;
			lines = tl lines;
		}
		# Skip "---" separator
		if(lines != nil && stripnl(hd lines) == "---")
			lines = tl lines;

		content := joinrev(contentlines, "\n");
		# Trim trailing newlines
		while(len content > 0 && content[len content - 1] == '\n')
			content = content[:len content - 1];

		results = ref ToolResult(tooluseid, content) :: results;
	}

	if(results == nil)
		return (nil, "TOOL_RESULTS contained no results");

	# Reverse to preserve order
	rev: list of ref ToolResult;
	for(; results != nil; results = tl results)
		rev = hd results :: rev;

	return (rev, nil);
}

alldashes(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] != '-')
			return 0;
	return 1;
}

extracttextcontent(response: string): string
{
	if(!hasprefix(response, "STOP:"))
		return response;

	# The STOP: line, the TOOL: lines after it, and then the text, all
	# of it.  (Every line beginning STOP: or TOOL: was left out, so the
	# answer's own lines that began so were lost from it.)
	lines := tl splitlines(response);
	while(lines != nil && hasprefix(hd lines, "TOOL:"))
		lines = tl lines;
	if(lines != nil && hd lines == "" && tl lines != nil && hasprefix(hd tl lines, "TOOL:"))
		lines = tl lines;	# textafter's empty line
	textlines: list of string;
	for(; lines != nil; lines = tl lines)
		textlines = hd lines :: textlines;
	return joinrev(textlines, "\n");
}

messagesjson(msgs: list of ref LlmMessage): string
{
	s := "[";
	first := 1;
	for(; msgs != nil; msgs = tl msgs) {
		m := hd msgs;
		if(!first)
			s += ",";
		first = 0;
		s += "{\"role\":" + jquote(m.role) +
			",\"content\":" + jquote(m.content);
		if(m.sc != "")
			s += ",\"sc\":" + jquote(m.sc);
		s += "}";
	}
	s += "]";
	return s;
}

jsonescapestr(s: string): string
{
	result := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		case c {
		'\\' => result += "\\\\";
		'"' =>  result += "\\\"";
		'\n' => result += "\\n";
		'\r' => result += "\\r";
		'\t' => result += "\\t";
		'\b' => result += "\\b";
		16rc  => result += "\\f";
		* =>
			if(c < 16r20)
				result += sys->sprint("\\u%04x", c);
			else
				result[len result] = c;
		}
	}
	return result;
}

# ==================== HTTP Client ====================
#
# Read loop with no-progress watchdog. Two tunables:
#   HTTP_POLL_MS        — how often main wakes to check the watchdog
#                          channel + progress timer
#   HTTP_NO_PROGRESS_MS — kill the connection if no bytes arrive within
#                          this window
#
# The watchdog is *per quiet period*, not per call: every successful
# read resets the timer. So a 5-minute Ollama call that delivers a
# chunk every few seconds will not trip it; a hung connection that
# stops delivering bytes for >NO_PROGRESS_MS will.
#
# 120s default reflects worst-case cold-prefill on CPU-only Ollama
# with a ~15KB system prompt + tool definitions + history. Measured
# end-to-end (gpt-oss:20b on a mid-2020s x86): cold first-content at
# ~75s, warm at ~3s. Sub-60s would kill legitimate cold turns; >120s
# wastes budget on a real hang. Override via env LLMCLIENT_NO_PROGRESS_MS
# (reserved — currently const for build-time simplicity; if/when an
# env knob is needed, swap to a runtime-resolved global in init()).
#
# On trip, we write "hangup" to the TCP ctl file (devip.c:896 — Inferno
# IP stack closes the socket at the kernel level), which forces the
# in-flight sys->read to fail. The reader thread then deposits its
# final (n, buf) tuple onto a buffered channel and exits. We don't wait
# for it.
#
# Before the first byte the wait is longer, HTTP_FIRST_BYTE_MS.  A server
# that serves one request at a time (Ollama's default) sends nothing to a
# request queued behind another until that one is done, and an agent with a
# task running asks while the task does: mistral-small3.2 on a Jetson took
# more than 120s that way, and the turn was lost as "model unavailable".
# Once bytes come, a quiet of HTTP_NO_PROGRESS_MS is still a hang.
HTTP_POLL_MS:        con 200;
HTTP_NO_PROGRESS_MS: con 120000;
HTTP_FIRST_BYTE_MS:  con 300000;

# How long a connection may be quiet, given whether anything has come yet.
quietlimit(got: int): int
{
	if(got > 0)
		return HTTP_NO_PROGRESS_MS;
	return HTTP_FIRST_BYTE_MS;
}

# ==================== Connections ====================
#
# A connection is kept for the next request to the same place: an
# agent's turn is many model calls, and a new connection for each
# costs a TCP round trip and a TLS one (more through a proxy) before
# the request is sent.  Requests are HTTP/1.1, persistent (RFC 9112
# §9.3); a connection goes back to the pool only once its response
# has been read to its end (Content-Length, or the chunked
# terminator), never mid-stream, after an error or a timeout, or when
# the server says it will close.  One request at a time on each: a
# connection is taken out of the pool for its request and put back
# after, so two requests in flight never share one.
#
# A place is the scheme, host and port, and for TLS the proxy and the
# credentials it was dialled with: a connection through a proxy is
# not used for a host dialled directly, nor one direct for a proxied
# host.
#
# A kept connection the server has since closed (its idle timeout, a
# restart) answers nothing: a request on it that gets not one byte of
# response is sent again, once, on a new connection.  Nothing is sent
# again once any of the response has come: a model's request is not
# idempotent once it has started.
#
# The pool is shared by every proc that uses this instance of the
# module.  It is a buffered channel of the idle connections, not a list
# under a lock: a cancel kills a Prog wherever it is (one preempted
# while holding a lock is freed with it held, and every request after
# would wait on it), and a channel's send or receive is whole or not
# at all.  A connection is in the channel once or not at all, so two
# takers never get the same one; a Prog killed while it holds some it
# took out to look through only loses them (closed when collected).

HConn: adt {
	key:	string;
	conn:	Sys->Connection;	# dfd the socket or the proxy's tunnel, cfd to hang it up
	tls:	ref Conn;		# nil for plain HTTP
	idle:	int;			# sys->millisec() when it was put back
	reused:	int;			# taken from the pool
	hung:	int;

	read:	fn(c: self ref HConn, buf: array of byte): int;
	write:	fn(c: self ref HConn, a: array of byte): int;
	hangup:	fn(c: self ref HConn);
	close:	fn(c: self ref HConn);
};

MAXIDLE: con 4;		# kept for each place
MAXPOOL: con 16;	# kept at all
IDLEMS: con 20*1000;	# not reused after: below the idle timeouts of the APIs' servers
DRAINMS: con 5000;	# wait for a body's end after the stream's last event

idleconns: chan of ref HConn;	# made by init, room for MAXPOOL

HConn.read(c: self ref HConn, buf: array of byte): int
{
	if(c.tls != nil)
		return c.tls.read(buf, len buf);
	return sys->read(c.conn.dfd, buf, len buf);
}

HConn.write(c: self ref HConn, a: array of byte): int
{
	if(c.tls != nil)
		return c.tls.write(a, len a);
	return sys->write(c.conn.dfd, a, len a);
}

# Hang up the socket: a read outstanding on it fails.
HConn.hangup(c: self ref HConn)
{
	if(!c.hung && c.conn.cfd != nil)
		sys->fprint(c.conn.cfd, "hangup");
	c.hung = 1;
}

# Close it: a TLS close_notify if it is still up (and the TLS module's
# state for it freed either way), then the socket.
HConn.close(c: self ref HConn)
{
	if(c.tls != nil)
		c.tls.close();
	c.tls = nil;
	c.hangup();
	c.conn.dfd = nil;
	c.conn.cfd = nil;
}

# Every idle connection, taken out of the pool; those idle too long
# closed and left out.
drainconns(): list of ref HConn
{
	now := sys->millisec();
	l: list of ref HConn;
	for(;;) alt {
	c := <-idleconns =>
		if(now - c.idle > IDLEMS)
			c.close();
		else
			l = c :: l;
	* =>
		return l;
	}
}

# Put c back, or close it if the pool is full.
keepconn(c: ref HConn)
{
	alt {
	idleconns <-= c =>
		;
	* =>
		c.close();
	}
}

# A kept connection to key, or nil.
takeconn(key: string): ref HConn
{
	c: ref HConn;
	for(l := drainconns(); l != nil; l = tl l)
		if(c == nil && (hd l).key == key)
			c = hd l;
		else
			keepconn(hd l);
	if(c != nil)
		c.reused = 1;
	return c;
}

# Close every kept connection to key: one of them was found dead, and
# those kept beside it are likely to be too (a server restarted).
flushconns(key: string)
{
	for(l := drainconns(); l != nil; l = tl l)
		if((hd l).key == key)
			(hd l).close();
		else
			keepconn(hd l);
}

putconn(c: ref HConn)
{
	c.idle = sys->millisec();
	n := 0;
	for(l := drainconns(); l != nil; l = tl l) {
		if((hd l).key == c.key && ++n >= MAXIDLE)
			(hd l).close();	# room for c: MAXIDLE to a place
		else
			keepconn(hd l);
	}
	keepconn(c);
}

tlsinit(): string
{
	if(tlsmod != nil)
		return nil;
	t := load TLS TLS->PATH;
	if(t == nil)
		return "cannot load TLS module";
	if((terr := t->init()) != nil)
		return "TLS init: " + terr;
	tlsmod = t;
	return nil;
}

# A connection to scheme://host:port: a kept one, or a new one when
# fresh is set or none is kept.
getconn(scheme, host, port: string, fresh: int): (ref HConn, string)
{
	paddr, cred: string;
	if(scheme == "https") {
		perr: string;
		(paddr, cred, perr) = proxyfor(host);
		if(perr != nil)
			return (nil, perr);
	}
	key := scheme + "!" + host + "!" + port + "!" + paddr + "!" + cred;
	if(fresh)
		flushconns(key);
	else if((c := takeconn(key)) != nil)
		return (c, nil);

	if(scheme != "https") {
		addr := "tcp!" + host + "!" + port;
		(ok, conn) := sys->dial(addr, nil);
		if(ok < 0)
			return (nil, sys->sprint("cannot connect to %s: %r", addr) + localgatehint(host, port));
		return (ref HConn(key, conn, nil, 0, 0, 0), nil);
	}
	if((terr := tlsinit()) != nil)
		return (nil, terr);
	(conn, derr) := tlsdialvia(host, port, paddr, cred);
	if(derr != nil)
		return (nil, derr);
	config := tlsmod->defaultconfig();
	config.servername = host;
	(tc, cerr) := tlsmod->client(conn.dfd, config);
	if(cerr != nil) {
		if(conn.cfd != nil)
			sys->fprint(conn.cfd, "hangup");
		return (nil, "TLS: " + cerr);
	}
	return (ref HConn(key, conn, tc, 0, 0, 0), nil);
}

# The Host header: the port only when it is not the scheme's own.
hostheader(scheme, host, port: string): string
{
	(nil, colon) := str->splitl(host, ":");
	if(colon != nil)
		host = "[" + host + "]";
	if((scheme == "https" && port == "443") || (scheme == "http" && port == "80"))
		return host;
	return host + ":" + port;
}

# ==================== Responses ====================
#
# A response is read by a reader proc, one read at a time when asked
# (so that it never reads past the response into the connection's next
# use), while a ticker proc keeps the watchdog's time.  Its body is
# decoded as its header frames it: Content-Length, chunked, or (with
# neither) to the end of the connection, which is then not kept.

BLEN, BCHUNK, BEOF: con iota;		# Body.mode
CSIZE, CDATA, CCRLF, CTRAIL: con iota;	# Body.cst

Body: adt {
	mode:	int;
	left:	big;	# bytes left of the body (BLEN) or of the chunk (CDATA)
	cst:	int;
	line:	string;	# a chunk-size or trailer line so far
	bad:	int;	# not HTTP: the connection is not kept

	feed:	fn(b: self ref Body, a: array of byte): (array of byte, int, int);
};

# What a holds of the body, whether the body ended in it, and how many
# bytes came after its end.
Body.feed(b: self ref Body, a: array of byte): (array of byte, int, int)
{
	case b.mode {
	BEOF =>
		return (a, 0, 0);
	BLEN =>
		if(big len a >= b.left) {
			n := int b.left;
			b.left = big 0;
			return (a[0:n], 1, len a - n);
		}
		b.left -= big len a;
		return (a, 0, 0);
	}
	out := array[len a] of byte;
	o := 0;
	i := 0;
	while(i < len a) {
		if(b.cst == CDATA) {
			n := len a - i;
			if(big n > b.left)
				n = int b.left;
			out[o:] = a[i:i+n];
			o += n;
			i += n;
			b.left -= big n;
			if(b.left == big 0)
				b.cst = CCRLF;
			continue;
		}
		c := int a[i++];
		if(c != '\n') {
			if(len b.line >= 1024) {
				b.bad = 1;
				return (out[0:o], 1, len a - i);
			}
			if(c != '\r')
				b.line[len b.line] = c;
			continue;
		}
		l := b.line;
		b.line = "";
		case b.cst {
		CCRLF =>
			if(l != "") {
				b.bad = 1;
				return (out[0:o], 1, len a - i);
			}
			b.cst = CSIZE;
		CTRAIL =>
			if(l == "")
				return (out[0:o], 1, len a - i);
		CSIZE =>
			(l, nil) = str->splitl(l, "; \t");
			(v, rest) := str->tobig(l, 16);
			if(l == nil || rest != nil || v < big 0) {
				b.bad = 1;
				return (out[0:o], 1, len a - i);
			}
			if(v == big 0)
				b.cst = CTRAIL;
			else {
				b.left = v;
				b.cst = CDATA;
			}
		}
	}
	return (out[0:o], 0, 0);
}

HResp: adt {
	c:	ref HConn;
	want:	chan of int;	# to the reader: 1 read once, 0 stop
	rch:	chan of (int, array of byte);
	tick:	chan of int;
	stop:	chan of int;
	reading:	int;	# a read is outstanding
	got:	int;		# bytes of the response read
	timedout:	int;
	status:	string;	# its status line, without the CRLF
	hdrs:	string;	# its header lines
	body:	ref Body;
	pend:	array of byte;	# body read with the header, not yet decoded
	keep:	int;	# the server keeps the connection after it
	complete:	int;	# the body was read to its end
	drain:	int;	# the quiet allowed, if not quietlimit's
	finished:	int;

	header:	fn(r: self ref HResp): string;
	frame:	fn(r: self ref HResp);
	next:	fn(r: self ref HResp): (array of byte, int, string);
	done:	fn(r: self ref HResp, ok: int);
	raw:	fn(r: self ref HResp): (int, array of byte, string);
};

newresp(c: ref HConn): ref HResp
{
	r := ref HResp(c, chan[1] of int, chan[1] of (int, array of byte),
		chan of int, chan[1] of int, 0, 0, 0, "", "", nil, nil, 0, 0, 0, 0);
	spawn _connreader(c, r.want, r.rch);
	spawn _ticker(r.tick, r.stop);
	return r;
}

# Reads c when asked, one read for each 1 on want; stops at a 0.
_connreader(c: ref HConn, want: chan of int, rch: chan of (int, array of byte))
{
	while(<-want) {
		buf := array[8192] of byte;
		n := c.read(buf);
		rch <-= (n, buf);
	}
}

_ticker(tick, stop: chan of int)
{
	for(;;) {
		sys->sleep(HTTP_POLL_MS);
		alt {
		<-stop =>
			return;
		tick <-= 1 =>
			;
		}
	}
}

# The next read of the connection: (n, data, nil), n <= 0 at its end or
# an error, or (-1, nil, err) when it has been quiet too long (it is
# then hung up).
HResp.raw(r: self ref HResp): (int, array of byte, string)
{
	if(!r.reading) {
		r.want <-= 1;
		r.reading = 1;
	}
	idle := 0;
	for(;;) alt {
	(n, buf) := <-r.rch =>
		r.reading = 0;
		if(n > 0)
			r.got += n;
		return (n, buf, nil);
	<-r.tick =>
		idle += HTTP_POLL_MS;
		limit := r.drain;
		if(limit <= 0)
			limit = quietlimit(r.got);
		if(idle >= limit) {
			r.c.hangup();
			r.timedout = 1;
			return (-1, nil, sys->sprint("HTTP read no-progress timeout after %d ms", idle));
		}
	}
}

# Read the response's header, and from it how its body is framed.
HResp.header(r: self ref HResp): string
{
	hb := array[0] of byte;
	for(;;) {
		(n, buf, err) := r.raw();
		if(err != nil)
			return sys->sprint("%s (got %d bytes)", err, r.got);
		if(n <= 0) {
			if(r.got == 0)
				return "connection closed before a response";
			return "connection closed in the response header";
		}
		old := hb;
		hb = array[len old + n] of byte;
		hb[0:] = old;
		hb[len old:] = buf[0:n];
		if(len hb > PROXYHDRMAX)
			return "response header too long";
		for(i := 0; i + 3 < len hb; i++) {
			if(hb[i] != byte '\r' || hb[i+1] != byte '\n' || hb[i+2] != byte '\r' || hb[i+3] != byte '\n')
				continue;
			h := string hb[0:i];
			rest := hb[i+4:];
			(st, hl) := str->splitl(h, "\n");
			if(st != nil && st[len st - 1] == '\r')
				st = st[0:len st - 1];
			if(hl != nil)
				hl = hl[1:];
			(nil, w) := sys->tokenize(st, " ");
			if(len w >= 2 && len hd tl w == 3 && (hd tl w)[0] == '1') {
				# 1xx: an interim response; the real one follows
				hb = rest;
				i = -1;
				continue;
			}
			r.status = st;
			r.hdrs = hl;
			r.pend = rest;
			r.frame();
			return nil;
		}
	}
}

# How the body is framed (RFC 9112 §6.3), and whether the server keeps
# the connection after it (§9.3).
HResp.frame(r: self ref HResp)
{
	r.body = ref Body(BEOF, big 0, CSIZE, "", 0);
	te := str->tolower(httpheader(r.hdrs, "transfer-encoding"));
	cl := httpheader(r.hdrs, "content-length");
	conn := str->tolower(httpheader(r.hdrs, "connection"));
	(nil, w) := sys->tokenize(r.status, " ");
	if(len w >= 2 && (hd tl w == "204" || hd tl w == "304")) {
		r.body.mode = BLEN;	# no body, whatever the header says
		te = cl = "";
	}
	if(contains(te, "chunked"))
		r.body.mode = BCHUNK;
	else if(te == "" && cl != "") {
		(v, rest) := str->tobig(cl, 10);
		if(rest == nil && v >= big 0) {
			r.body.mode = BLEN;
			r.body.left = v;
		}
	}
	if(hasprefix(r.status, "HTTP/1.1 "))
		r.keep = !contains(conn, "close");
	else
		r.keep = contains(conn, "keep-alive");
	if(r.body.mode == BEOF)
		r.keep = 0;
	if(r.body.mode == BLEN && r.body.left == big 0)
		r.complete = 1;
}

# The next of the body: (data, end, nil), end set when the body is over
# (data may hold its last bytes), or (nil, 0, err) on a timeout.
HResp.next(r: self ref HResp): (array of byte, int, string)
{
	if(r.complete)
		return (nil, 1, nil);
	a := r.pend;
	r.pend = nil;
	if(a == nil || len a == 0) {
		(n, buf, err) := r.raw();
		if(err != nil)
			return (nil, 0, err);
		if(n <= 0) {
			# the server closed: the end of a body framed by it,
			# or one cut short, taken as it is
			if(r.body.mode == BEOF)
				r.complete = 1;
			r.keep = 0;
			return (nil, 1, nil);
		}
		a = buf[0:n];
	}
	(d, end, extra) := r.body.feed(a);
	if(end) {
		if(r.body.bad || extra > 0)
			r.keep = 0;	# not what HTTP/1.1 sends: not trusted again
		else
			r.complete = 1;
	}
	return (d, end, nil);
}

# Done with the response: its connection back to the pool if ok is set
# and the body was read to its end on a connection the server keeps,
# closed otherwise.  The reader and the ticker stop.
HResp.done(r: self ref HResp, ok: int)
{
	if(r.finished)
		return;
	r.finished = 1;
	r.stop <-= 1;
	if(ok && r.complete && r.keep && !r.reading && !r.c.hung) {
		r.want <-= 0;
		putconn(r.c);
		return;
	}
	# a read outstanding fails once the socket is hung up, and the
	# reader then finds the 0
	r.c.hangup();
	r.want <-= 0;
	r.c.close();
}

# Send req on a connection to scheme://host:port and read its
# response's header.  A kept connection that answers not one byte
# (the server closed it while it was idle) is replaced: the request
# is sent again on a new connection, once.  A connection that has
# answered anything, or timed out, is not tried again.
roundtrip(scheme, host, port: string, req: array of byte): (ref HResp, string)
{
	fresh := 0;
	for(;;) {
		(c, err) := getconn(scheme, host, port, fresh);
		if(err != nil)
			return (nil, err);
		r := newresp(c);
		if(c.write(req) != len req) {
			if(c.tls != nil)
				err = "TLS write failed";
			else
				err = sys->sprint("write failed: %r");
		} else if((err = r.header()) == nil)
			return (r, nil);
		r.done(0);
		if(!c.reused || r.got > 0 || r.timedout)
			return (nil, err);
		fresh = 1;
	}
}

# A whole request: (status, header lines, body, error).
httpreq(scheme, host, port, method, path, headers, body: string): (string, string, string, string)
{
	if(scheme == "https" && (terr := tlsinit()) != nil)
		return (nil, nil, nil, terr);
	req := method + " " + path + " HTTP/1.1\r\n" +
		"Host: " + hostheader(scheme, host, port) + "\r\n";
	if(method != "GET")
		req += "Content-Length: " + string len array of byte body + "\r\n";
	req += headers + "\r\n" + body;
	(r, err) := roundtrip(scheme, host, port, array of byte req);
	if(err != nil)
		return (nil, nil, nil, err);
	b := array[8192] of byte;
	nb := 0;
	for(;;) {
		(d, end, rerr) := r.next();
		if(rerr != nil) {
			r.done(0);
			return (nil, nil, nil, sys->sprint("%s (got %d bytes)", rerr, r.got));
		}
		if(nb + len d > len b) {
			m := 2 * len b;
			if(m < nb + len d)
				m = nb + len d;
			old := b;
			b = array[m] of byte;
			b[0:] = old[0:nb];
		}
		b[nb:] = d;
		nb += len d;
		if(end)
			break;
	}
	r.done(1);
	return (r.status, r.hdrs, string b[0:nb], nil);
}

httppost(host, port, path, headers, body: string): (string, string)
{
	(status, hdrs, rbody, err) := httpreq("http", host, port, "POST", path, headers, body);
	if(err != nil)
		return (nil, err);
	if((e := httpstatuserr(status, hdrs, rbody)) != nil)
		return (nil, e);
	return (rbody, nil);
}

httpspost(host, port, path, headers, body: string): (string, string)
{
	(status, hdrs, rbody, err) := httpreq("https", host, port, "POST", path, headers, body);
	if(err != nil)
		return (nil, err);
	if((e := httpstatuserr(status, hdrs, rbody)) != nil)
		return (nil, e);
	return (rbody, nil);
}

# Plain-HTTP GET: the body whatever the status, as Ollama's endpoints
# are read.
httpget(host, port, path, headers: string): (string, string)
{
	(nil, nil, rbody, err) := httpreq("http", host, port, "GET", path, headers, nil);
	if(err != nil)
		return (nil, err);
	return (rbody, nil);
}

httpsget(host, port, path, headers: string): (string, string)
{
	(status, nil, rbody, err) := httpreq("https", host, port, "GET", path, headers, nil);
	if(err != nil)
		return (nil, err);
	if(status != "" && !hasprefix(status, "HTTP/1.1 200") && !hasprefix(status, "HTTP/1.0 200")) {
		if(rbody != "")
			return (nil, "HTTP error: " + strip(status) + ": " + rbody);
		return (nil, "HTTP error: " + strip(status));
	}
	return (rbody, nil);
}

# The error a status other than 200 is, as retrydelay reads it, or nil.
httpstatuserr(status, hdrs, body: string): string
{
	if(status == "" || hasprefix(status, "HTTP/1.1 200") || hasprefix(status, "HTTP/1.0 200"))
		return nil;
	e := "HTTP error: " + strip(status);
	if((ra := httpheader(hdrs, "retry-after")) != "")
		e += " retry-after=" + ra;
	if(body != "") {
		if(len body > ERRBODYMAX)
			body = body[0:ERRBODYMAX];
		e += ": " + body;
	}
	return e;
}

# ==================== Context window ====================
#
# How much a model can be given, as its server says: an OpenAI-shape
# server's model list (vLLM and SGLang give max_model_len; others
# context_length or context_window); Ollama's running model (/api/ps) or
# its num_ctx, the window Ollama gives it, which is not the model's own
# (and a prompt longer than it is cut, silently, from the front); the
# Anthropic API's models endpoint (max_input_tokens).

contextwindow(backend, baseurl, apikey, model: string): (int, string)
{
	if(backend == "openai")
		return openaiwindow(baseurl, apikey, model);
	return anthropicwindow(baseurl, apikey, model);
}

openaiwindow(baseurl, apikey, model: string): (int, string)
{
	if(baseurl == nil || baseurl == "")
		baseurl = "http://localhost:11434/v1";
	headers := "";
	if(apikey != nil && apikey != "" && apikey != "not-needed")
		headers = "Authorization: Bearer " + apikey + "\r\n";
	(body, err) := getjson(baseurl + "/models", headers);
	if(err == nil) {
		(jv, nil) := readjsonstring(body);
		if(jv != nil && (data := jv.get("data")) != nil) {
			pick da := data {
			Array =>
				for(i := 0; i < len da.a; i++) {
					m := da.a[i];
					if(jstr(m, "id") != model && len da.a != 1)
						continue;
					for(keys := "max_model_len" :: "context_length" :: "context_window" ::
					    "max_context_length" :: nil; keys != nil; keys = tl keys)
						if((n := jint(m, hd keys)) > 0)
							return (n, hd keys);
				}
			}
		}
	}

	# Ollama: the window it runs the model with
	base := baseurl;
	if(len base > 3 && base[len base - 3:] == "/v1")
		base = base[0:len base - 3];
	(body, err) = getjson(base + "/api/ps", "");
	if(err == nil) {
		(jv, nil) := readjsonstring(body);
		if(jv != nil && (ms := jv.get("models")) != nil) {
			pick ma := ms {
			Array =>
				for(i := 0; i < len ma.a; i++)
					if(ollamaname(jstr(ma.a[i], "name")) == ollamaname(model) &&
					   (n := jint(ma.a[i], "context_length")) > 0)
						return (n, "ollama context_length");
			}
		}
	}
	(body, err) = postjson(base + "/api/show", "{\"model\":" + jquote(model) + "}");
	if(err == nil) {
		(jv, nil) := readjsonstring(body);
		if(jv != nil) {
			# num_ctx, when the model's parameters set it
			(nil, ps) := sys->tokenize(jstr(jv, "parameters"), "\n");
			for(; ps != nil; ps = tl ps) {
				(nil, w) := sys->tokenize(hd ps, " \t");
				if(len w == 2 && hd w == "num_ctx") {
					(n, nil) := str->toint(hd tl w, 10);
					if(n > 0)
						return (n, "ollama num_ctx");
				}
			}
			if(jv.get("model_info") != nil)
				return (OLLAMADEFAULTCTX, "ollama default num_ctx");
		}
	}
	return (0, "the server does not say");
}

# Ollama's window for a model whose num_ctx is not set: its default.
OLLAMADEFAULTCTX: con 4096;

# A model's name as Ollama lists it: a name without a tag is ":latest".
ollamaname(n: string): string
{
	if(n == "" || contains(n, ":"))
		return n;
	return n + ":latest";
}

anthropicwindow(apiurl, apikey, model: string): (int, string)
{
	if(apiurl == nil || apiurl == "")
		apiurl = "api.anthropic.com";
	headers := "x-api-key: " + apikey + "\r\n" + "anthropic-version: 2023-06-01\r\n";
	(host, port) := apihostport(apiurl);
	(body, err) := httpsget(host, port, "/v1/models/" + model, headers);
	if(err != nil)
		return (0, err);
	(jv, nil) := readjsonstring(body);
	if(jv != nil && (n := jint(jv, "max_input_tokens")) > 0)
		return (n, "max_input_tokens");
	return (0, "the models endpoint does not say");
}

getjson(url, headers: string): (string, string)
{
	(scheme, host, port, path, uerr) := parseurl(url);
	if(uerr != nil)
		return (nil, uerr);
	if(scheme == "https")
		return httpsget(host, port, path, headers);
	return httpget(host, port, path, headers);
}

postjson(url, body: string): (string, string)
{
	(scheme, host, port, path, uerr) := parseurl(url);
	if(uerr != nil)
		return (nil, uerr);
	headers := "Content-Type: application/json\r\n";
	if(scheme == "https")
		return httpspost(host, port, path, headers, body);
	return httppost(host, port, path, headers, body);
}

# A refusal of a prompt longer than the window, by how servers word it:
#	vLLM, OpenAI	"maximum context length is 65536 tokens"
#	SGLang		"longer than the model's context length (65536 tokens)"
#	Anthropic	"prompt is too long: 210000 tokens > 200000 maximum"
#	llama.cpp	"exceeds the available context size"
overflowwindow(err: string): (int, int)
{
	l := str->tolower(err);
	if(contains(l, "maximum context length is")) {
		(nil, r) := str->splitstrl(l, "maximum context length is");
		return (firstint(r[len "maximum context length is":]), 1);
	}
	if(contains(l, "context length (")) {
		(nil, r) := str->splitstrl(l, "context length (");
		return (firstint(r[len "context length (":]), 1);
	}
	if(contains(l, "prompt is too long")) {
		(nil, r) := str->splitstrl(l, " > ");
		if(r != nil)
			return (firstint(r[3:]), 1);
		return (0, 1);
	}
	if(contains(l, "context size") || contains(l, "context window") && contains(l, "exceed"))
		return (0, 1);
	return (0, 0);
}

firstint(s: string): int
{
	i := 0;
	while(i < len s && (s[i] < '0' || s[i] > '9'))
		i++;
	n := 0;
	for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
		n = n * 10 + s[i] - '0';
	return n;
}

# List the backend's available models via the OpenAI-compatible
# GET /v1/models endpoint. Returns a newline-separated list of model
# ids. Response shape: {"object":"list","data":[{"id":"name",...},...]}.
listmodels(baseurl, apikey: string): (string, string)
{
	if(baseurl == nil || baseurl == "")
		baseurl = "http://localhost:11434/v1";

	(scheme, host, port, path, uerr) := parseurl(baseurl + "/models");
	if(uerr != nil)
		return ("", "models: " + uerr);

	headers := "";
	if(apikey != nil && apikey != "" && apikey != "not-needed")
		headers = "Authorization: Bearer " + apikey + "\r\n";

	respbody: string;
	err: string;
	if(scheme == "https")
		(respbody, err) = httpsget(host, port, path, headers);
	else
		(respbody, err) = httpget(host, port, path, headers);
	if(err != nil)
		return ("", "models: " + err);

	(jv, jerr) := readjsonstring(respbody);
	if(jerr != nil)
		return ("", "models: parse error: " + jerr);
	if(jv == nil)
		return ("", "models: empty response");

	datav := jv.get("data");
	if(datav == nil)
		return ("", "models: no data field");

	out := "";
	pick da := datav {
	Array =>
		for(i := 0; i < len da.a; i++) {
			idv := da.a[i].get("id");
			if(idv != nil)
				pick ids := idv {
				String =>
					out += ids.s + "\n";
				}
		}
	}
	return (out, nil);
}

# ==================== HTTPS proxy ====================
#
# Hosts that reach the Internet only through an HTTP proxy reach the
# APIs through it (INFR-307): a TLS connection is dialled through the
# proxy named by $https_proxy (or $HTTPS_PROXY), opened with CONNECT,
# and TLS runs inside the tunnel as it would on a direct connection.
# The proxy is written as curl and Go take it, http://[user:pass@]host[:port];
# a user and password are sent as Basic authorisation.  $no_proxy (or
# $NO_PROXY) lists the hosts dialled directly: a name, a domain (with or
# without a leading dot, matching its subdomains too), or * for all.
# Plain HTTP, as to a local Ollama, is always dialled directly.
# The login profile copies these variables from the host's environment.

PROXYHDRMAX: con 16*1024;

getenv(name: string): string
{
	fd := sys->open("/env/" + name, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	for(i := 0; i < n; i++)
		if(buf[i] == byte 0)
			break;
	v := string buf[0:i];
	(nil, v) = str->splitl(v, "^ \t\r\n");
	while(v != nil && str->in(v[len v - 1], " \t\r\n"))
		v = v[0:len v - 1];
	return v;
}

proxyenv(lower, upper: string): string
{
	v := getenv(lower);
	if(v == nil)
		v = getenv(upper);
	return v;
}

# Is host dialled directly, by the list in $no_proxy?
noproxy(host: string): int
{
	(nil, l) := sys->tokenize(proxyenv("no_proxy", "NO_PROXY"), ", \t");
	host = str->tolower(host);
	for(; l != nil; l = tl l){
		e := str->tolower(hd l);
		if(e == "*")
			return 1;
		(e, nil) = str->splitl(e, ":");
		if(e != nil && e[0] == '.')
			e = e[1:];
		if(e == nil)
			continue;
		if(host == e)
			return 1;
		if(len host > len e && host[len host - len e:] == e && host[len host - len e - 1] == '.')
			return 1;
	}
	return 0;
}

# The proxy for host, as (address, Basic credentials, error); nil address for none.
proxyfor(host: string): (string, string, string)
{
	p := proxyenv("https_proxy", "HTTPS_PROXY");
	if(p == nil || noproxy(host))
		return (nil, nil, nil);
	(scheme, rest) := str->splitstrl(p, "://");
	if(rest != nil){
		# not the whole URL: it may hold a password
		if(str->tolower(scheme) != "http")
			return (nil, nil, "proxy scheme " + scheme + ": only an http:// proxy is supported");
		p = rest[len "://":];
	}
	(p, nil) = str->splitl(p, "/");
	cred := "";
	(u, hp) := str->splitr(p, "@");
	if(u != nil){
		cred = u[0:len u - 1];
		p = hp;
	}
	if(p == nil)
		return (nil, nil, "proxy has no host");
	phost := p;
	pport := "80";
	if(p[0] == '['){
		(a, b) := str->splitl(p, "]");
		if(b == nil)
			return (nil, nil, "proxy " + p + ": bad address");
		phost = a[1:];
		if(len b > 1 && b[1] == ':')
			pport = b[2:];
	}else{
		(a, b) := str->splitl(p, ":");
		phost = a;
		if(b != nil)
			pport = b[1:];
	}
	if(phost == nil || pport == nil)
		return (nil, nil, "proxy " + p + ": bad address");
	if(cred != nil){
		if(base64 == nil)
			base64 = load Encoding Encoding->BASE64PATH;
		if(base64 == nil)
			return (nil, nil, sys->sprint("cannot load base64: %r"));
		cred = base64->enc(array of byte urldecode(cred));
	}
	return ("tcp!" + phost + "!" + pport, cred, nil);
}

urldecode(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++){
		if(s[i] == '%' && i+2 < len s){
			(v, rest) := str->toint(s[i+1:i+3], 16);
			if(rest == nil){
				r[len r] = v;
				i += 2;
				continue;
			}
		}
		r[len r] = s[i];
	}
	return r;
}

# Dial host!port for a TLS connection: directly, or through the proxy.
# paddr and cred are proxyfor's for host.
tlsdialvia(host, port, paddr, cred: string): (Sys->Connection, string)
{
	none: Sys->Connection;
	if(paddr == nil){
		(ok, conn) := sys->dial("tcp!" + host + "!" + port, nil);
		if(ok < 0)
			return (none, sys->sprint("cannot connect to %s: %r", host));
		return (conn, nil);
	}
	(ok, conn) := sys->dial(paddr, nil);
	if(ok < 0)
		return (none, sys->sprint("cannot connect to proxy %s: %r", paddr));
	target := host + ":" + port;
	if(str->in(':', host))
		target = "[" + host + "]:" + port;
	req := "CONNECT " + target + " HTTP/1.1\r\nHost: " + target + "\r\n";
	if(cred != nil)
		req += "Proxy-Authorization: Basic " + cred + "\r\n";
	req += "\r\n";
	b := array of byte req;
	if(sys->write(conn.dfd, b, len b) != len b)
		return (none, sys->sprint("proxy %s: write failed: %r", paddr));
	# The reply is read a byte at a time: whatever follows its header
	# belongs to the tunnel.  A proxy that never answers is hung up on.
	answered := chan[1] of int;
	spawn connectdog(conn.cfd, answered);
	hdr := array[PROXYHDRMAX] of byte;
	n := 0;
	for(;;){
		if(n == len hdr){
			answered <-= 1;
			return (none, "proxy " + paddr + ": reply header too long");
		}
		if(sys->read(conn.dfd, hdr[n:], 1) != 1){
			answered <-= 1;
			return (none, "proxy " + paddr + ": no answer to CONNECT");
		}
		n++;
		if(n >= 4 && string hdr[n-4:n] == "\r\n\r\n")
			break;
	}
	answered <-= 1;
	(status, nil) := str->splitl(string hdr[0:n], "\r\n");
	(nil, w) := sys->tokenize(status, " ");
	if(len w < 2 || !str->prefix("HTTP/", hd w) || hd tl w != "200")
		return (none, "proxy " + paddr + " refused CONNECT " + target + ": " + status);
	return (conn, nil);
}

# Hang up a proxy connection whose CONNECT goes unanswered for
# HTTP_NO_PROGRESS_MS.  It looks for the answer often, so as not to
# hold the connection open long after it is done with.
connectdog(cfd: ref Sys->FD, answered: chan of int)
{
	for(t := 0; t < HTTP_NO_PROGRESS_MS; t += HTTP_POLL_MS){
		sys->sleep(HTTP_POLL_MS);
		alt {
		<-answered =>
			return;
		* =>
			;
		}
	}
	if(cfd != nil)
		sys->fprint(cfd, "hangup");
}

parseurl(url: string): (string, string, string, string, string)
{
	scheme := "http";
	port := "80";
	i: int;

	if(len url > 7 && str->tolower(url[0:7]) == "http://") {
		url = url[7:];
	} else if(len url > 8 && str->tolower(url[0:8]) == "https://") {
		scheme = "https";
		port = "443";
		url = url[8:];
	} else {
		return ("", "", "", "", "invalid URL");
	}

	# Find path
	path := "/";
	for(i = 0; i < len url; i++) {
		if(url[i] == '/') {
			path = url[i:];
			url = url[0:i];
			break;
		}
	}

	# Find port
	host := url;
	for(i = 0; i < len url; i++) {
		if(url[i] == ':') {
			host = url[0:i];
			port = url[i+1:];
			break;
		}
	}

	return (scheme, host, port, path, nil);
}

# ==================== Helpers ====================

readjsonstring(s: string): (ref JValue, string)
{
	bio := bufio->aopen(array of byte s);
	if(bio == nil)
		return (nil, "cannot create buffer");
	return json->readjson(bio);
}

jquote(s: string): string
{
	return "\"" + jsonescapestr(s) + "\"";
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[0:len prefix] == prefix;
}

strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

stripnl(s: string): string
{
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[:len s - 1];
	return s;
}

splitlines(s: string): list of string
{
	lines: list of string;
	start := 0;
	for(i := 0; i < len s; i++) {
		if(s[i] == '\n') {
			lines = s[start:i] :: lines;
			start = i + 1;
		}
	}
	if(start < len s)
		lines = s[start:] :: lines;

	# Reverse
	rev: list of string;
	for(; lines != nil; lines = tl lines)
		rev = hd lines :: rev;
	return rev;
}

replaceall(s, old, new: string): string
{
	result := "";
	i := 0;
	while(i <= len s - len old) {
		if(s[i:i+len old] == old) {
			result += new;
			i += len old;
		} else {
			result[len result] = s[i];
			i++;
		}
	}
	while(i < len s) {
		result[len result] = s[i];
		i++;
	}
	return result;
}

joinrev(l: list of string, sep: string): string
{
	# Reverse the list first, then join
	rev: list of string;
	for(; l != nil; l = tl l)
		rev = hd l :: rev;

	result := "";
	first := 1;
	for(; rev != nil; rev = tl rev) {
		if(!first)
			result += sep;
		first = 0;
		result += hd rev;
	}
	return result;
}

estimatetokens(s: string): int
{
	n := len s;
	if(n == 0)
		return 0;
	return n / 4;
}

# extracttoolargs moved to agentlib (INFR-214). The JSON arguments the model
# emits now ride the TOOL: line verbatim; the JSON->positional Plan 9 flatten
# for legacy /tool shell tools happens at the /tool boundary (agentlib calltool),
# so MCP tools (mcp9p /call) receive JSON unmodified.

# List helper functions (for tool call delta accumulation)

listlen(l: list of string): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}

listget(l: list of string, idx: int): string
{
	for(i := 0; l != nil; l = tl l) {
		if(i == idx)
			return hd l;
		i++;
	}
	return "";
}

listset(l: list of string, idx: int, val: string): list of string
{
	result: list of string;
	i := 0;
	for(ol := l; ol != nil; ol = tl ol) {
		if(i == idx)
			result = val :: result;
		else
			result = hd ol :: result;
		i++;
	}
	# Reverse
	rev: list of string;
	for(; result != nil; result = tl result)
		rev = hd result :: rev;
	return rev;
}

append(l: list of string, val: string): list of string
{
	# Append to end by reversing, prepending, reversing
	rev: list of string;
	for(ol := l; ol != nil; ol = tl ol)
		rev = hd ol :: rev;
	rev = val :: rev;
	result: list of string;
	for(; rev != nil; rev = tl rev)
		result = hd rev :: result;
	return result;
}
