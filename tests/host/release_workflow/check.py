#!/usr/bin/env python3
# The rules tests/host/release_workflow_test.sh holds the four release
# workflows to, over their text: see that script's header.  The workflows
# are read by a small reader of the subset of YAML they are written in
# (jobs, steps, "run: |" blocks), so that the test needs no library; where
# PyYAML is installed every run block, job and step is compared with its
# reading, and the files must parse.
#
# usage: check.py WORKFLOWSDIR

import os, re, shutil, subprocess, sys, tempfile

WF = sys.argv[1]
FILES = ['release.yml', 'ios-release.yml', 'android-release.yml', 'publish.yml']
PASSED = FAILED = SKIPPED = 0

def ok(cond, what, detail=''):
    global PASSED, FAILED
    if cond:
        PASSED += 1
        print('PASS: ' + what)
    else:
        FAILED += 1
        print('FAIL: ' + what + (': ' + detail if detail else ''))
    return cond

def skip(what):
    global SKIPPED
    SKIPPED += 1
    print('SKIP: ' + what)

# ---------------------------------------------------------------- reading

def indent(l):
    return len(l) - len(l.lstrip(' '))

def scalar(v):
    v = v.strip()
    if v[:1] in ('"', "'"):
        q = v[0]
        j = v.find(q, 1)
        return v[1:j] if j > 0 else v[1:]
    return re.sub(r'\s+#.*$', '', v)

def block(lines, i, ind):
    """lines from i that are blank or indented more than ind: (text, next i)"""
    out = []
    while i < len(lines) and (not lines[i].strip() or indent(lines[i]) > ind):
        out.append(lines[i])
        i += 1
    while out and not out[-1].strip():
        out.pop()
    if not out:
        return '', i
    cut = min(indent(l) for l in out if l.strip())
    return '\n'.join(l[cut:] for l in out), i

def keyval(l):
    m = re.match(r'^\s*(?:- )?([A-Za-z0-9_.-]+):(?:\s+(.*)|\s*)$', l)
    return (m.group(1), m.group(2) or '') if m else (None, None)

def readmap(lines, i, ind):
    """a mapping whose keys are at indent ind: {key: scalar or block text}"""
    d = {}
    while i < len(lines):
        l = lines[i]
        if not l.strip() or l.lstrip().startswith('#'):
            i += 1
            continue
        if indent(l) < ind:
            break
        k, v = keyval(l)
        i += 1
        if k is None:
            continue
        if v.strip() in ('|', '>', '|-', '>-', ''):
            v, i = block(lines, i, ind)
        else:
            v = scalar(v)
        d[k] = v
    return d, i

def readwf(path):
    lines = open(path).read().split('\n')
    wf = {'on': '', 'jobs': {}, 'text': '\n'.join(lines)}
    i = 0
    while i < len(lines):
        l = lines[i]
        if re.match(r'^on:\s*$', l):
            wf['on'], i = block(lines, i + 1, 0)
            continue
        if re.match(r'^jobs:\s*$', l):
            i += 1
            break
        i += 1
    job = None
    while i < len(lines):
        l = lines[i]
        if not l.strip() or l.lstrip().startswith('#'):
            i += 1
            continue
        m = re.match(r'^  ([A-Za-z0-9_-]+):\s*$', l)
        if m:
            job = {'name': m.group(1), 'keys': {}, 'steps': []}
            wf['jobs'][m.group(1)] = job
            i += 1
            continue
        if job is None:
            i += 1
            continue
        if re.match(r'^    steps:\s*$', l):
            i += 1
            while i < len(lines):
                l = lines[i]
                if not l.strip() or l.lstrip().startswith('#'):
                    i += 1
                    continue
                if indent(l) < 4:
                    break
                if not l.startswith('    - '):
                    i += 1
                    continue
                # a step: its first key on the "- " line, the rest at indent 6
                step, j = readmap([' ' * 6 + l[6:]] + lines[i + 1:], 0, 6)
                # stop the map at the next step
                n = 1
                while i + n < len(lines) and not lines[i + n].startswith('    - ') and \
                        (not lines[i + n].strip() or indent(lines[i + n]) >= 6 or lines[i + n].lstrip().startswith('#')):
                    n += 1
                step, _ = readmap([' ' * 6 + l[6:]] + lines[i + 1:i + n], 0, 6)
                job['steps'].append(step)
                i += n
            continue
        if indent(l) == 4:
            k, v = keyval(l)
            i += 1
            if k is None:
                continue
            if v.strip() in ('|', '>', ''):
                v, i = block(lines, i, 4)
            else:
                v = scalar(v)
            job['keys'][k] = v
            continue
        i += 1
    return wf

def pyyaml_agrees(path, wf):
    try:
        import yaml
    except ImportError:
        return None
    d = yaml.safe_load(open(path))
    jobs = d['jobs']
    if list(jobs) != list(wf['jobs']):
        return 'jobs differ: %s / %s' % (list(jobs), list(wf['jobs']))
    for jn, j in jobs.items():
        mine = wf['jobs'][jn]['steps']
        theirs = j.get('steps', [])
        if len(mine) != len(theirs):
            return '%s: %d steps read, PyYAML has %d' % (jn, len(mine), len(theirs))
        for a, b in zip(mine, theirs):
            for k in ('name', 'run', 'if', 'id', 'uses'):
                x, y = a.get(k), b.get(k)
                if y is not None and not isinstance(y, str):
                    y = str(y).lower() if isinstance(y, bool) else str(y)
                if (x or '').rstrip() != (y or '').rstrip():
                    return '%s / %s: %s differs' % (jn, b.get('name') or b.get('uses'), k)
        for k in ('if', 'environment', 'needs'):
            x, y = wf['jobs'][jn]['keys'].get(k), j.get(k)
            if isinstance(y, list):
                y = '[' + ', '.join(y) + ']'
            if (x or '').rstrip() != (str(y) if y is not None else '').rstrip():
                return '%s: job key %s differs (%r / %r)' % (jn, k, x, y)
    return ''

# ------------------------------------------------- GitHub's expressions
# enough of them to say whether an "if:" can be true for an event: three
# values, None for what the event does not decide (a step's output)

def tokens(s):
    out = []
    for m in re.finditer(r"\s*('(?:[^']|'')*'|==|!=|&&|\|\||[!(),]|[A-Za-z_][\w.*-]*|\d+)", s):
        out.append(m.group(1))
    return out

class Expr:
    def __init__(self, text, ctx):
        t = text.strip()
        m = re.match(r'^\$\{\{(.*)\}\}$', t, re.S)
        if m:
            t = m.group(1)
        self.t = tokens(t)
        self.i = 0
        self.ctx = ctx

    def peek(self):
        return self.t[self.i] if self.i < len(self.t) else None

    def take(self):
        self.i += 1
        return self.t[self.i - 1]

    def value(self):
        return self.orx()

    def orx(self):
        v = self.andx()
        while self.peek() == '||':
            self.take()
            w = self.andx()
            if truth(v) is True:
                pass
            elif truth(v) is False:
                v = w
            else:
                v = True if truth(w) is True else None
        return v

    def andx(self):
        v = self.cmp()
        while self.peek() == '&&':
            self.take()
            w = self.cmp()
            if truth(v) is False:
                pass
            elif truth(v) is True:
                v = w
            else:
                v = False if truth(w) is False else None
        return v

    def cmp(self):
        v = self.unary()
        while self.peek() in ('==', '!='):
            op = self.take()
            w = self.unary()
            if v is None or w is None:
                v = None
            else:
                eq = str(v).lower() == str(w).lower()
                v = eq if op == '==' else not eq
        return v

    def unary(self):
        if self.peek() == '!':
            self.take()
            v = truth(self.unary())
            return None if v is None else not v
        return self.atom()

    def atom(self):
        t = self.take()
        if t == '(':
            v = self.orx()
            self.take()
            return v
        if t[0] == "'":
            return t[1:-1].replace("''", "'")
        if t.isdigit():
            return t
        if self.peek() == '(':
            self.take()
            args = []
            while self.peek() != ')':
                args.append(self.orx())
                if self.peek() == ',':
                    self.take()
            self.take()
            if t in ('always',):
                return True
            if t in ('success',):
                return None
            if t in ('failure', 'cancelled'):
                return None
            if None in args:
                return None
            if t == 'startsWith':
                return str(args[0]).lower().startswith(str(args[1]).lower())
            if t == 'contains':
                return str(args[1]).lower() in str(args[0]).lower()
            return None
        if t in ('true', 'false'):
            return t == 'true'
        if t in self.ctx:
            return self.ctx[t]
        if t.startswith('inputs.') or t.startswith('github.event.inputs.'):
            return ''       # no inputs but on a manual run
        return None

def truth(v):
    if v is None:
        return None
    if isinstance(v, bool):
        return v
    return v != ''

def canrun(cond, ctx):
    """can this "if:" be true for the event?  (no "if:" is yes)"""
    if not cond:
        return True
    try:
        return truth(Expr(cond, ctx).value()) is not False
    except Exception:
        return True

# ---------------------------------------------------------- running steps

SCRATCH = tempfile.mkdtemp(prefix='relwf.')
GITENV = {
    'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_CONFIG_NOSYSTEM': '1',
    'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@example.invalid',
    'GIT_COMMITTER_NAME': 't', 'GIT_COMMITTER_EMAIL': 't@example.invalid',
    'GIT_TERMINAL_PROMPT': '0',
}
nrun = 0

def runstep(script, env, cwd=None, shell='bash'):
    """a step's script as the runner runs it; (status, output, GITHUB_OUTPUT, GITHUB_ENV, dir)"""
    global nrun
    nrun += 1
    d = os.path.join(SCRATCH, 'run%d' % nrun)
    os.mkdir(d)
    if cwd is None:
        cwd = os.path.join(d, 'w')
        os.mkdir(cwd)
    e = {'PATH': os.environ['PATH'], 'HOME': d, 'LANG': 'C', 'RUNNER_TEMP': d}
    e.update(GITENV)
    e['GITHUB_OUTPUT'] = os.path.join(d, 'output')
    e['GITHUB_ENV'] = os.path.join(d, 'env')
    open(e['GITHUB_OUTPUT'], 'w').close()
    open(e['GITHUB_ENV'], 'w').close()
    e.update(env)
    # GitHub puts an expression's value into the script before the shell
    # reads it: done here as it does it, for a script that still has one
    gh = {'github.event.inputs.version_name': e.get('IN_NAME', ''), 'github.event.inputs.track': e.get('IN_TRACK', ''),
          'github.event.inputs.rollout_fraction': e.get('IN_FRACTION', ''), 'inputs.version': e.get('IN_VERSION', ''),
          'github.ref_type': e.get('GITHUB_REF_TYPE', ''), 'github.ref_name': e.get('GITHUB_REF_NAME', ''),
          'github.run_id': e.get('GITHUB_RUN_ID', '1'), 'github.sha': e.get('GITHUB_SHA', ''),
          'steps.version.outputs.version': e.get('RELEASE_VERSION', '')}
    script = re.sub(r'\$\{\{\s*(.*?)\s*\}\}', lambda m: gh.get(m.group(1), ''), script)
    if shell == 'pwsh':
        f = os.path.join(d, 'step.ps1')
        open(f, 'w').write("$ErrorActionPreference = 'stop'\n" + script + "\n")
        cmd = ['pwsh', '-NoProfile', '-NonInteractive', '-File', f]
    else:
        f = os.path.join(d, 'step.sh')
        open(f, 'w').write(script + '\n')
        cmd = ['bash', '--noprofile', '--norc', '-eo', 'pipefail', f]
    try:
        r = subprocess.run(cmd, cwd=cwd, env=e, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        st, out = r.returncode, r.stdout.decode('utf-8', 'replace')
    except subprocess.TimeoutExpired:
        st, out = -1, 'timed out'
    return st, out, open(e['GITHUB_OUTPUT']).read(), open(e['GITHUB_ENV']).read(), cwd

def git(args, cwd, env=None):
    e = dict(os.environ)
    e.update(GITENV)
    if env:
        e.update(env)
    r = subprocess.run(['git'] + args, cwd=cwd, env=e, stdin=subprocess.DEVNULL,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if r.returncode != 0:
        raise RuntimeError('git %s: %s' % (' '.join(args), r.stdout.decode()))
    return r.stdout.decode().strip()

def steps(wf):
    for jn, j in wf['jobs'].items():
        for s in j['steps']:
            yield jn, j, s

def stepname(s):
    return s.get('name') or s.get('uses') or '?'

# ------------------------------------------------------------------ rules

wfs = {}
for f in FILES:
    p = os.path.join(WF, f)
    if not os.path.exists(p):
        ok(False, f + ' is there')
        continue
    wfs[f] = readwf(p)
    a = pyyaml_agrees(p, wfs[f])
    if a is None:
        skip(f + ': no PyYAML to compare the reading with')
    else:
        ok(a == '', f + ' parses, and is read here as PyYAML reads it', a)
    nrunblocks = sum(1 for _, _, s in steps(wfs[f]) if s.get('run'))
    ok(f == 'publish.yml' or nrunblocks > 3, '%s: %d run blocks read' % (f, nrunblocks))

# every script is one the shell can read
for f, wf in wfs.items():
    bad = []
    n = 0
    for jn, j, s in steps(wf):
        if not s.get('run'):
            continue
        sh = s.get('shell', '')
        if sh == 'pwsh' or (not sh and 'windows' in j['keys'].get('runs-on', '')):
            continue
        n += 1
        text = re.sub(r'\$\{\{.*?\}\}', 'X', s['run'], flags=re.S)
        r = subprocess.run(['bash', '-n'], input=text.encode(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if r.returncode != 0:
            bad.append('%s / %s: %s' % (jn, stepname(s), r.stdout.decode()[:200]))
    ok(not bad, '%s: bash reads each of its %d scripts' % (f, n), '; '.join(bad[:3]))

# 1. Nothing an outsider chooses is pasted into a script.  GitHub puts the
# value of ${{ }} into the script's text before the shell reads it.
SAFE = re.compile(r'^(matrix\.[\w.-]+|runner\.[\w.]+|github\.(workspace|sha|run_id|run_number|repository|repository_owner))$')
for f, wf in wfs.items():
    bad = []
    for jn, j, s in steps(wf):
        for m in re.finditer(r'\$\{\{(.*?)\}\}', s.get('run', ''), re.S):
            if not SAFE.match(m.group(1).strip()):
                bad.append('%s / %s: ${{ %s }}' % (jn, stepname(s), m.group(1).strip()))
    ok(not bad, f + ': no run block has a ref name, an input, an output or a secret pasted into it', '; '.join(bad[:6]))

# 2. Every step that makes the version refuses a ref that is none.
HOSTILE = ['v9.9.9$(touch${IFS}marker)', 'v1.2.3;touch${IFS}marker', 'v1.2.3`touch${IFS}marker`',
           'v1.2.3"x', "v1.2.3'x", 'v1.2.3&&id', 'v1.2.3|id', 'v1..2', 'v1.2.3-', 'v', 'vendor-x',
           'v1.2.3/x', 'x/v1.2.3', 'v1.2.3 x', 'v1.2.3$x', 'v1.2.3\\x', '-v1.2.3', 'v1.2.3-rc1!']

def nomarker(d):
    for root, _, fs in os.walk(os.path.dirname(d) if os.path.basename(d) == 'w' else d):
        if 'marker' in fs:
            return False
    return True

if 'release.yml' in wfs:
    vs = [(jn, s) for jn, j, s in steps(wfs['release.yml']) if stepname(s).startswith('Extract version')]
    ok(len(vs) >= 9, 'release.yml: every job makes its version in a step of its own (%d)' % len(vs))
    have_pwsh = shutil.which('pwsh') is not None
    for jn, s in vs:
        sh = 'pwsh' if s.get('shell') == 'pwsh' else 'bash'
        if sh == 'pwsh' and not have_pwsh:
            r = s.get('run', '')
            ok('${{' not in r and 'GITHUB_REF_NAME' in r and 'notmatch' in r and 'exit 1' in r,
               'release.yml / %s: the PowerShell step reads the ref from the environment and refuses one that is no version (by its text: no pwsh here)' % jn)
            continue
        bad = []
        for name in HOSTILE:
            st, out, o, e, d = runstep(s['run'], {'GITHUB_REF_TYPE': 'tag', 'GITHUB_REF_NAME': name}, shell=sh)
            if st == 0 or o.strip() or e.strip() or not nomarker(d):
                bad.append('%r: status %d, output %r' % (name, st, (o + e).strip()))
        ok(not bad, 'release.yml / %s: a tag that is no version is refused, nothing written (%d names)' % (jn, len(HOSTILE)), '; '.join(bad[:3]))
        bad = []
        for name, want in (('v0.12.1', '0.12.1'), ('v1.0.0-rc1', '1.0.0-rc1'), ('v2', '2'), ('v10.20.30-beta.2', '10.20.30-beta.2')):
            st, out, o, e, d = runstep(s['run'], {'GITHUB_REF_TYPE': 'tag', 'GITHUB_REF_NAME': name}, shell=sh)
            if st != 0 or o.strip() != 'version=' + want or e.strip() != 'RELEASE_VERSION=' + want:
                bad.append('%s: status %d, %r %r %s' % (name, st, o, e, out[-200:]))
        ok(not bad, 'release.yml / %s: a version tag gives its version, as an output and as $RELEASE_VERSION' % jn, '; '.join(bad[:3]))
        # a manual run from a branch: as before for an ordinary name, and a
        # name that is not ordinary is made one that names a file
        pre = '0.0.0-' if sh == 'pwsh' else ''
        bad = []
        for name, want in (('claude/fix-thing', 'claude-fix-thing'), ('master', 'master'), ('vnext', 'next'),
                           ('x$(touch${IFS}marker)', None), ('a;b|c&d', None), ("it's", None)):
            st, out, o, e, d = runstep(s['run'], {'GITHUB_REF_TYPE': 'branch', 'GITHUB_REF_NAME': name}, shell=sh)
            v = o.strip()[len('version='):]
            if st != 0 or not o.startswith('version=') or not re.match(r'^[0-9A-Za-z._-]+$', v) or \
                    (want is not None and v != pre + want) or e.strip() != 'RELEASE_VERSION=' + v or not nomarker(d):
                bad.append('%r: status %d, %r %r' % (name, st, o, e))
        ok(not bad, 'release.yml / %s: a branch\'s name is made a version that names a file' % jn, '; '.join(bad[:3]))

def gitwork():
    """a repository with one commit, for steps that ask git about HEAD"""
    d = tempfile.mkdtemp(prefix='w.', dir=SCRATCH)
    git(['init', '-q', '-b', 'master', '.'], d)
    git(['commit', '-q', '--allow-empty', '-m', 'one'], d)
    return d

if 'android-release.yml' in wfs:
    s = [s for _, _, s in steps(wfs['android-release.yml']) if stepname(s) == 'Compute version']
    if ok(len(s) == 1, 'android-release.yml: a "Compute version" step'):
        s = s[0]
        sha = {'GITHUB_SHA': '0123456789abcdef0123456789abcdef01234567'}
        bad = []
        for n in ('x"; touch "marker"; echo "', '$(touch marker)', '`touch marker`', 'a b', "a'b", 'a/b', 'a:b'):
            st, out, o, e, d = runstep(s['run'], dict(sha, GITHUB_REF_TYPE='branch', GITHUB_REF_NAME='master', IN_NAME=n, IN_TRACK='internal', IN_FRACTION='0.2'), cwd=gitwork())
            if st == 0 or o.strip() or not nomarker(d):
                bad.append('%r: status %d, %r%s' % (n, st, o, '' if nomarker(d) else ', and its command ran'))
        ok(not bad, 'android-release.yml: a versionName that is none is refused, and is not run', '; '.join(bad[:3]))
        bad = []
        for t, f in (('$(touch marker)', '0.2'), ('production; touch marker', '0.2'), ('internal', '0.2; touch marker'),
                     ('production', '0'), ('production', '1.5'), ('production', 'x'), ('production', '0.0')):
            st, out, o, e, d = runstep(s['run'], dict(sha, GITHUB_REF_TYPE='branch', GITHUB_REF_NAME='master', IN_NAME='', IN_TRACK=t, IN_FRACTION=f), cwd=gitwork())
            if st == 0 or o.strip() or not nomarker(d):
                bad.append('%r %r: status %d, %r' % (t, f, st, o))
        ok(not bad, 'android-release.yml: a track or a rollout fraction that is none is refused', '; '.join(bad[:3]))
        def outs(o):
            return dict(l.split('=', 1) for l in o.strip().split('\n') if '=' in l)
        st, out, o, e, d = runstep(s['run'], dict(sha, GITHUB_REF_TYPE='tag', GITHUB_REF_NAME='android-v0.1.1'), cwd=gitwork())
        v = outs(o)
        ok(st == 0 and v.get('name') == '0.1.1' and v.get('code') == '11' and v.get('track') == 'production'
           and v.get('status') == 'inProgress' and v.get('fraction') == '0.2',
           'android-release.yml: a version tag is production at 20%, its versionName the tag\'s', '%d %r %s' % (st, o, out[-200:]))
        st, out, o, e, d = runstep(s['run'], dict(sha, GITHUB_REF_TYPE='branch', GITHUB_REF_NAME='master'), cwd=gitwork())
        v = outs(o)
        ok(st == 0 and v.get('name') == '0.0.0-dev-0123456' and v.get('code') == '10' and v.get('track') == 'internal'
           and v.get('status') == 'completed' and v.get('fraction') == '',
           'android-release.yml: a push to master is the internal track, as before', '%d %r' % (st, o))
        st, out, o, e, d = runstep(s['run'], dict(sha, GITHUB_REF_TYPE='branch', GITHUB_REF_NAME='master', IN_NAME='0.3.0-rc1', IN_TRACK='production', IN_FRACTION='1.0'), cwd=gitwork())
        v = outs(o)
        ok(st == 0 and v.get('name') == '0.3.0-rc1' and v.get('track') == 'production' and v.get('status') == 'completed' and v.get('fraction') == '',
           'android-release.yml: a manual run\'s name, track and whole rollout are taken, as before', '%d %r' % (st, o))
    names = [stepname(s) for _, _, s in steps(wfs['android-release.yml'])]
    ok('Decode upload keystore' in names and 'Compute version' in names and
       names.index('Compute version') < names.index('Decode upload keystore'),
       'android-release.yml: the keystore is decoded after the inputs have been read, not before')

if 'ios-release.yml' in wfs:
    s = [s for _, _, s in steps(wfs['ios-release.yml']) if stepname(s) == 'Version']
    if ok(len(s) == 1, 'ios-release.yml: a "Version" step'):
        s = s[0]
        bad = []
        for n in ('1.2"; touch "marker"; echo "', '$(touch marker)', '1.2.3.4', '1..2', '1.2-rc1', '.1', '1.'):
            st, out, o, e, d = runstep(s['run'], {'GITHUB_REF_TYPE': 'branch', 'GITHUB_REF_NAME': 'x', 'IN_VERSION': n})
            if st == 0 or o.strip() or not nomarker(d):
                bad.append('%r: status %d, %r%s' % (n, st, o, '' if nomarker(d) else ', and its command ran'))
        for n in ('v1.2.3.4', 'v1.2.3$(touch${IFS}marker)', 'v1.2.3-rc1', 'vx'):
            st, out, o, e, d = runstep(s['run'], {'GITHUB_REF_TYPE': 'tag', 'GITHUB_REF_NAME': n})
            if st == 0 or o.strip() or not nomarker(d):
                bad.append('tag %r: status %d, %r' % (n, st, o))
        ok(not bad, 'ios-release.yml: a version that is not up to three numbers is refused, and is not run', '; '.join(bad[:3]))
        st, out, o, e, d = runstep(s['run'], {'GITHUB_REF_TYPE': 'tag', 'GITHUB_REF_NAME': 'v0.12.1'})
        ok(st == 0 and o.startswith('version=0.12.1\nbuild='), 'ios-release.yml: a version tag gives its version', '%d %r %s' % (st, o, out[-200:]))
        st, out, o, e, d = runstep(s['run'], {'GITHUB_REF_TYPE': 'branch', 'GITHUB_REF_NAME': 'x', 'IN_VERSION': '1.4'})
        ok(st == 0 and o.startswith('version=1.4\nbuild='), 'ios-release.yml: a manual run\'s version is taken, as before', '%d %r' % (st, o))

# 3. A pull request, or a push to a branch that is not master, meets no
# secret in a job that checks the tree out (and so runs its scripts).
def events(wf):
    ev = []
    on = wf['on']
    if re.search(r'^\s*pull_request(_target)?:', on, re.M) or re.search(r'\bpull_request\b', on.split('\n')[0] if on else ''):
        ev.append(('a pull request', {'github.event_name': 'pull_request', 'github.ref_type': 'branch',
                                       'github.ref': 'refs/pull/1/merge', 'github.ref_name': '1/merge'}))
    m = re.search(r'^\s*branches:\s*\[(.*?)\]', on, re.M)
    if m:
        for b in m.group(1).split(','):
            b = b.strip().strip('\'"')
            if b and b != 'master':
                ev.append(('a push to ' + b, {'github.event_name': 'push', 'github.ref_type': 'branch',
                                              'github.ref': 'refs/heads/' + b, 'github.ref_name': b}))
    return ev

SECRET = re.compile(r'secrets\.(?!GITHUB_TOKEN\b)[A-Za-z0-9_]+')
for f, wf in wfs.items():
    ok('pull_request_target' not in wf['on'], f + ': not started by pull_request_target')
    for what, ctx in events(wf):
        bad = []
        for jn, j in wf['jobs'].items():
            if not canrun(j['keys'].get('if'), ctx):
                continue
            if not any('actions/checkout' in s.get('uses', '') for s in j['steps']):
                continue
            jobsecrets = SECRET.findall(j['keys'].get('env', ''))
            if jobsecrets:
                bad.append('%s: its env has %s' % (jn, ', '.join(jobsecrets)))
            env = j['keys'].get('environment', '')
            if env and canrun(None, ctx):
                try:
                    v = Expr(env, ctx).value() if '${{' in env else env
                except Exception:
                    v = env
                if v not in ('', False):
                    bad.append('%s: runs in the environment %r' % (jn, v))
            for s in j['steps']:
                if not canrun(s.get('if'), ctx):
                    continue
                found = SECRET.findall(' '.join(str(v) for v in s.values()))
                if found:
                    bad.append('%s / %s: %s' % (jn, stepname(s), ', '.join(sorted(set(found)))))
        ok(not bad, '%s: %s meets no secret in a job that runs the tree\'s scripts' % (f, what), '; '.join(bad[:4]))
if 'ios-release.yml' in wfs:
    ok(len(events(wfs['ios-release.yml'])) == 2, 'ios-release.yml: its pull request and its branch push were both looked at')

for f, wf in wfs.items():
    bad = []
    for jn, j, s in steps(wf):
        if 'actions/checkout' in s.get('uses', '') and not re.search(r'persist-credentials:\s*false', s.get('with', '')):
            bad.append(jn)
    ok(not bad, f + ': no checkout leaves the token in .git/config', ', '.join(bad))
    bad = []
    for jn, j in wf['jobs'].items():
        if 'contents: write' not in j['keys'].get('permissions', ''):
            continue
        if any('actions/checkout' in s.get('uses', '') for s in j['steps']) and \
                any(re.search(r'(^|\s|/)(\./)?[\w./-]+\.sh\b|mk install|makemk', s.get('run', '')) for s in j['steps']):
            bad.append(jn)
    ok(not bad, f + ': no job that may write to the repository runs a script of the tree', ', '.join(bad))

# 4. What is released is a commit of master: the check is there, it is
# before any secret, every job waits for it, and it does what it says.
def origin():
    """a repository with master A-B-C, a commit S off A on no branch of
    master's, and version tags; returns its path and the commits"""
    o = tempfile.mkdtemp(prefix='origin.', dir=SCRATCH)
    git(['init', '-q', '-b', 'master', '.'], o)
    c = {}
    for n in 'ABC':
        git(['commit', '-q', '--allow-empty', '-m', n], o)
        c[n] = git(['rev-parse', 'HEAD'], o)
    git(['checkout', '-q', '-b', 'side', c['A']], o)
    git(['commit', '-q', '--allow-empty', '-m', 'S'], o)
    c['S'] = git(['rev-parse', 'HEAD'], o)
    git(['checkout', '-q', 'master'], o)
    return o, c

def checkout(o, tag, depth=None):
    """as actions/checkout leaves a tag run's work tree"""
    d = tempfile.mkdtemp(prefix='co.', dir=SCRATCH)
    if depth:
        git(['clone', '-q', '--depth', str(depth), '--branch', tag, 'file://' + o, d], SCRATCH)
        for r in git(['for-each-ref', '--format=%(refname)', 'refs/remotes'], d).split():
            git(['update-ref', '-d', r], d)
    else:
        git(['clone', '-q', 'file://' + o, d], SCRATCH)
        git(['checkout', '-q', tag], d)
    return d

GATEFILES = {'release.yml': 'v', 'ios-release.yml': 'v', 'android-release.yml': 'android-v', 'publish.yml': 'v'}
for f, pre in GATEFILES.items():
    if f not in wfs:
        continue
    wf = wfs[f]
    g = [(jn, j, s) for jn, j, s in steps(wf) if 'merge-base --is-ancestor' in s.get('run', '')]
    if not ok(len(g) == 1, f + ': one step asks whether the commit is on master', '%d' % len(g)):
        continue
    gjn, gj, gs = g[0]
    # before anything secret in its own job, and every other job after it
    names = [stepname(s) for s in gj['steps']]
    first = [i for i, s in enumerate(gj['steps']) if SECRET.search(' '.join(str(v) for v in s.values())) or 'login-action' in s.get('uses', '')]
    ok(not first or gj['steps'].index(gs) < first[0], f + ': the check is before the first step that is given a secret')
    late = [jn for jn, j in wf['jobs'].items() if jn != gjn and not re.search(r'\b%s\b' % re.escape(gjn), j['keys'].get('needs', ''))
            and not (f == 'ios-release.yml' and jn.startswith('screenshots'))]
    ok(not late, f + ': every job waits for the check', ', '.join(late))
    run = gs['run']
    o, c = origin()
    git(['tag', pre + '1.2.3', c['B']], o)
    git(['tag', pre + '6.6.6', c['S']], o)
    T = {'GITHUB_REF_TYPE': 'tag'}
    st, out, *_ = runstep(run, dict(T, GITHUB_REF_NAME=pre + '1.2.3'), cwd=checkout(o, pre + '1.2.3'))
    ok(st == 0, f + ': a version tag on a commit of master passes', out[-300:])
    st, out, *_ = runstep(run, dict(T, GITHUB_REF_NAME=pre + '6.6.6'), cwd=checkout(o, pre + '6.6.6'))
    ok(st != 0 and 'not on master' in out, f + ': a version tag on a commit that is not on master is refused', '%d %s' % (st, out[-300:]))
    st, out, *_ = runstep(run, dict(T, GITHUB_REF_NAME=pre + '1.2.3'), cwd=checkout(o, pre + '1.2.3', depth=1))
    ok(st == 0, f + ': a shallow checkout of a tag on master has its history fetched, and passes', out[-300:])
    st, out, *_ = runstep(run, dict(T, GITHUB_REF_NAME=pre + '6.6.6'), cwd=checkout(o, pre + '6.6.6', depth=1))
    ok(st != 0, f + ': a shallow checkout of a tag that is not on master is refused', out[-300:])
    # a shallow checkout whose history cannot be had is refused, not passed
    d = checkout(o, pre + '1.2.3', depth=1)
    git(['remote', 'set-url', 'origin', 'file://' + os.path.join(SCRATCH, 'gone')], d)
    st, out, *_ = runstep(run, dict(T, GITHUB_REF_NAME=pre + '1.2.3'), cwd=d)
    ok(st != 0, f + ': with no history to ask, a tag is refused', out[-300:])
    bad = []
    for name in HOSTILE + ['1.2.3', pre + 'x']:
        if f == 'publish.yml' and name == 'v':
            pass
        d = checkout(o, pre + '1.2.3')
        st, out, *_ = runstep(run, dict(T, GITHUB_REF_NAME=name), cwd=d)
        if st == 0 or not nomarker(d):
            bad.append(repr(name))
    ok(not bad, f + ': a tag whose name is no version is refused whatever commit it is on', ', '.join(bad[:5]))
    d = checkout(o, pre + '6.6.6')
    st, out, *_ = runstep(run, {'GITHUB_REF_TYPE': 'branch', 'GITHUB_REF_NAME': 'side'}, cwd=d)
    ok(st == 0, f + ': a run that is not of a tag is let by, as before', out[-300:])
    if f == 'android-release.yml':
        st, out, *_ = runstep(run, {'GITHUB_REF_TYPE': 'branch', 'GITHUB_REF_NAME': 'side', 'IN_TRACK': 'production'}, cwd=checkout(o, pre + '6.6.6'))
        ok(st != 0, f + ': a manual run to production from a commit that is not on master is refused', out[-300:])
        st, out, *_ = runstep(run, {'GITHUB_REF_TYPE': 'branch', 'GITHUB_REF_NAME': 'master', 'IN_TRACK': 'production'}, cwd=checkout(o, pre + '1.2.3'))
        ok(st == 0, f + ': a manual run to production from master passes', out[-300:])
    if f == 'publish.yml':
        # latest and major.minor move forward only
        for t, cm in (('v1.2.4', 'C'), ('v1.3.0', 'C'), ('v1.1.9', 'A'), ('v2.0.0-rc1', 'C'), ('v0.9.0', 'A')):
            git(['tag', t, c[cm]], o)
        def moves(tag):
            st, out, oo, *_ = runstep(run, dict(T, GITHUB_REF_NAME=tag), cwd=checkout(o, tag))
            v = dict(l.split('=', 1) for l in oo.strip().split('\n') if '=' in l)
            return st, v.get('version'), v.get('latest'), v.get('minor'), out
        for tag, lat, mi, why in (('v1.3.0', 'true', 'true', 'the newest release moves latest and its major.minor'),
                                  ('v1.2.4', 'false', 'true', 'the newest of an older line moves its major.minor and not latest'),
                                  ('v1.2.3', 'false', 'false', 'an older version pushed again moves neither'),
                                  ('v0.9.0', 'false', 'true', 'an old line\'s only release does not take latest'),
                                  ('v2.0.0-rc1', 'false', 'false', 'a pre-release moves neither')):
            st, ver, l, m, out = moves(tag)
            ok(st == 0 and ver == tag[1:] and l == lat and m == mi, 'publish.yml: ' + why, '%d version=%s latest=%s minor=%s %s' % (st, ver, l, m, out[-200:]))
        st, out, oo, *_ = runstep(run, {'GITHUB_REF_TYPE': 'branch', 'GITHUB_REF_NAME': 'side'}, cwd=checkout(o, 'v6.6.6'))
        ok(st == 0 and 'latest=false' in oo and 'minor=false' in oo, 'publish.yml: a run that is not of a tag moves no name', oo)

# the jobs that sign or publish are in an environment its owner can guard
for f, wf in wfs.items():
    bad = []
    for jn, j in wf['jobs'].items():
        text = j['keys'].get('env', '') + ' '.join(' '.join(str(v) for v in s.values()) for s in j['steps'])
        perms = j['keys'].get('permissions', '')
        if SECRET.search(text) or 'id-token: write' in perms or 'packages: write' in perms:
            if 'release' not in j['keys'].get('environment', ''):
                bad.append(jn)
    ok(not bad, f + ': every job with a signing or publishing secret names the environment "release"', ', '.join(bad))

if 'release.yml' in wfs:
    wf = wfs['release.yml']
    mac = wf['jobs'].get('macos', {'steps': []})
    names = [stepname(s) for s in mac['steps']]
    imp = names.index('Import signing certificate') if 'Import signing certificate' in names else -1
    sign = names.index('Sign app bundles') if 'Sign app bundles' in names else -1
    ok(imp >= 0 and sign == imp + 1, 'release.yml: the Developer ID certificate is imported just before the apps are signed, after the tree\'s scripts have run',
       'import at %d, sign at %d' % (imp, sign))
    tree = re.compile(r'(?<![\w"/$}])(\./)?(tools|tests|hooks)/[\w./-]+\.(sh|py)\b|\./[\w-]+\.sh\b|makemk|mk install|o\.emu')
    after = [names[i] for i in range(max(imp, 0), len(names)) if tree.search(mac['steps'][i].get('run', ''))] if imp >= 0 else ['?']
    ok(not after, 'release.yml: no step from the import on runs a script of the tree', ', '.join(after))
    ok(any('delete-keychain' in s.get('run', '') for s in mac['steps'][max(imp, 0):]), 'release.yml: the signing keychain is deleted when it has been used')
    manual = {'github.event_name': 'workflow_dispatch', 'github.ref_type': 'branch', 'github.ref': 'refs/heads/x', 'github.ref_name': 'x'}
    signs = [n for n in ('Import signing certificate', 'Sign app bundles', 'Notarize DMGs')
             if n not in names or canrun(mac['steps'][names.index(n)].get('if'), manual)]
    withsecret = [stepname(s) for s in mac['steps'] if canrun(s.get('if'), manual) and SECRET.search(' '.join(str(v) for v in s.values()))]
    try:
        env = Expr(mac['keys'].get('environment', ''), manual).value()
    except Exception:
        env = '?'
    ok(not signs and not withsecret and env == '',
       'release.yml: a manual run from a branch neither signs nor notarises, and has no secret and no environment',
       'runs: %s; with a secret: %s; environment %r' % (', '.join(signs), ', '.join(withsecret), env))
    tagrun = {'github.event_name': 'push', 'github.ref_type': 'tag', 'github.ref': 'refs/tags/v1.2.3', 'github.ref_name': 'v1.2.3'}
    try:
        env = Expr(mac['keys'].get('environment', ''), tagrun).value()
    except Exception:
        env = '?'
    ok(env == 'release' and all(n in names and canrun(mac['steps'][names.index(n)].get('if'), tagrun)
                                for n in ('Import signing certificate', 'Sign app bundles', 'Notarize DMGs')),
       'release.yml: a tag run signs and notarises, in the environment "release"', 'environment %r' % env)

    # 5. the release's own test step: what it makes of a run's output
    ts = [(jn, s) for jn, j, s in steps(wf) if stepname(s) == 'Run test suite']
    ok(len(ts) == 4, 'release.yml: four jobs run the test suite (%d)' % len(ts))
    whole = '''=== LIMBO TESTS ===
=== RUN   hello
=== RUN   Print
--- PASS: Print (0.00s)

PASS
4 passed
--- PASS: hello (0.00s)
=== RUN   other
--- PASS: other (0.01s)

========================================
Internal Test Summary
========================================
Limbo tests:    2 passed, 0 failed, 0 skipped
Inferno sh:     0 passed, 0 failed, 0 skipped
Total:          2 passed, 0 failed, 0 skipped

PASS
'''
    cut = whole[:whole.index('=== RUN   other')]
    failing = whole.replace('--- PASS: other (0.01s)', '\nFAIL\n0 passed, 1 failed, 0 skipped\n--- FAIL: other (0.01s)') \
                   .replace('Total:          2 passed, 0 failed', 'Total:          1 passed, 1 failed').replace('\nPASS\n', '\nFAIL\n')
    failing = failing.replace('\nFAIL\n4 passed', '\nPASS\n4 passed')
    for jn, s in ts:
        r = s.get('run', '')
        i = r.find('cat test-output.txt')
        if not ok(i >= 0, 'release.yml / %s: the test step shows its output and then judges it' % jn):
            continue
        verdict = r[i:]
        got = []
        for text in (cut, failing, whole):
            d = tempfile.mkdtemp(prefix='verdict.', dir=SCRATCH)
            open(os.path.join(d, 'test-output.txt'), 'w').write(text)
            st, out, *_ = runstep(verdict, {}, cwd=d)
            got.append(st)
        ok(got[0] != 0, 'release.yml / %s: a run cut off after its first test file is a failure' % jn, 'status %d' % got[0])
        ok(got[1] != 0, 'release.yml / %s: a run with a failing test is a failure' % jn, 'status %d' % got[1])
        ok(got[2] == 0, 'release.yml / %s: a whole run that fails nothing passes' % jn, 'status %d' % got[2])
        ok('^Total:' in r[:i] and not re.search(r'\btimeout\s+\d+\s+\./emu', r),
           'release.yml / %s: the runner is waited for to its Total: line, not cut off by a timeout' % jn)

    # the version is stamped, or the job fails
    st_ = [(jn, s) for jn, j, s in steps(wf) if stepname(s) == 'Stamp build version']
    ok(len(st_) >= 8, 'release.yml: every build job stamps its version (%d)' % len(st_))
    bad = []
    ran = 0
    for jn, s in st_:
        r = s.get('run', '')
        if s.get('shell') == 'pwsh' or "sed -i ''" in r:
            # PowerShell, or BSD sed's -i: by the text
            if not re.search(r'grep -q "InferNode \$\{VERSION\} build " include/version\.h \|\| \{[^}]*exit 1', r) and \
                    not re.search(r'Select-String[^\n]*InferNode \$VERSION build [^\n]*\n[^\n]*\n\s*exit 1', r):
                bad.append(jn + ': no check of the stamp')
            continue
        ran += 1
        for have, want in (('InferNode 0.1 (based on Inferno)', 0), ('InferNode 1.0 (based on Inferno)', 1)):
            d = tempfile.mkdtemp(prefix='stamp.', dir=SCRATCH)
            os.mkdir(os.path.join(d, 'include'))
            open(os.path.join(d, 'include', 'version.h'), 'w').write('#define VERSION\t"%s"\n' % have)
            st, out, *_ = runstep(r, {'RELEASE_VERSION': '9.8.7', 'GITHUB_SHA': '0123456789abcdef'}, cwd=d)
            got = open(os.path.join(d, 'include', 'version.h')).read()
            if (st != 0) != bool(want) or (not want and 'InferNode 9.8.7 build ' not in got):
                bad.append('%s: version.h %r: status %d, %r' % (jn, have, st, got.strip()))
    ok(not bad and ran >= 5, 'release.yml: a version.h that is stamped passes, and one that no longer says 0.1 fails the job', '; '.join(bad[:3]))

    text = wf['text']
    ok(not re.search(r'certificate-identity-regexp', text) and
       re.search(r"--certificate-identity 'https://github\.com/infernode-os/infernode/\.github/workflows/release\.yml@refs/tags/\$\{\{ github\.ref_name \}\}'", text) is not None,
       'release.yml: the verification its notes give names this workflow at this tag, not a pattern other workflows and repositories match')
    sums = [s for _, _, s in steps(wf) if 'SHA256SUMS.txt' in s.get('run', '') and 'sha256sum' in s.get('run', '')]
    sign = [s for _, _, s in steps(wf) if 'cosign sign-blob' in s.get('run', '')]
    ok(len(sums) == 1 and 'os_list_infernode.json' in sums[0]['run'] and len(sign) == 1 and 'os_list_infernode.json' in sign[0]['run'],
       'release.yml: the Raspberry Pi Imager list is in SHA256SUMS.txt and is signed')
    ok(re.search(r"prerelease:\s*\$\{\{ contains\(github\.ref_name, '-'\) \}\}", text) is not None,
       'release.yml: a tag with a pre-release suffix is published as a pre-release')
    tars = re.findall(r'^\s*(tar czf .*)$', text, re.M)
    bad = [t for t in tars if not (('--owner=0' in t and '--group=0' in t and '--numeric-owner' in t) or ('--uid 0' in t and '--gid 0' in t))]
    ok(len(tars) >= 7 and not bad, 'release.yml: every tarball is made with root\'s ids, not the runner\'s (%d)' % len(tars), '; '.join(bad[:3]))
    gnu = [t for t in tars if '--owner=0' in t]
    if gnu and shutil.which('tar') and 'GNU' in subprocess.run(['tar', '--version'], stdout=subprocess.PIPE).stdout.decode():
        d = tempfile.mkdtemp(prefix='tar.', dir=SCRATCH)
        os.mkdir(os.path.join(d, 'stage'))
        open(os.path.join(d, 'stage', 'o.emu'), 'w').write('x')
        if os.getuid() == 0:
            os.chown(os.path.join(d, 'stage', 'o.emu'), 1001, 1001)
            os.chown(os.path.join(d, 'stage'), 1001, 1001)
        st, out, *_ = runstep('STAGE=stage\n' + gnu[0] + '\ntar tvzf stage.tar.gz --numeric-owner', {}, cwd=d)
        owners = set(l.split()[1] for l in out.strip().split('\n') if l.strip())
        ok(st == 0 and owners == {'0/0'}, 'release.yml: such a tarball\'s files are uid 0 and gid 0 whoever made it', '%d %s' % (st, out))
    else:
        skip('no GNU tar to make a tarball with')

if 'android-release.yml' in wfs:
    s = [s for _, _, s in steps(wfs['android-release.yml']) if stepname(s).startswith('Verify AAB')]
    if ok(len(s) == 1, 'android-release.yml: a step verifies the bundle'):
        run = s[0]['run']
        if all(shutil.which(x) for x in ('keytool', 'jarsigner', 'zip')) or all(shutil.which(x) for x in ('keytool', 'jarsigner')):
            d = tempfile.mkdtemp(prefix='aab.', dir=SCRATCH)
            jenv = dict(os.environ, HOME=d)
            def sh(cmd):
                r = subprocess.run(cmd, cwd=d, env=jenv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                if r.returncode != 0:
                    raise RuntimeError('%s: %s' % (cmd[0], r.stdout.decode()[-400:]))
            try:
                import zipfile
                for ks, cn in (('upload.jks', 'the upload key'), ('other.jks', 'not the upload key')):
                    sh(['keytool', '-genkeypair', '-keystore', ks, '-storetype', 'JKS', '-storepass', 'changeit', '-keypass', 'changeit',
                        '-alias', 'upload', '-keyalg', 'RSA', '-keysize', '2048', '-validity', '2', '-dname', 'CN=' + cn])
                for aab, ks in (('good.aab', 'upload.jks'), ('other.aab', 'other.jks'), ('unsigned.aab', None)):
                    with zipfile.ZipFile(os.path.join(d, aab), 'w') as z:
                        z.writestr('base/manifest/AndroidManifest.xml', 'x')
                    if ks:
                        sh(['jarsigner', '-keystore', ks, '-storepass', 'changeit', '-keypass', 'changeit', aab, 'upload'])
                def verify(aab, **more):
                    w = tempfile.mkdtemp(prefix='w.', dir=d)
                    rel = os.path.join(w, 'android-app/app/build/outputs/bundle/release')
                    os.makedirs(rel)
                    shutil.copy(os.path.join(d, aab), os.path.join(rel, 'app-release.aab'))
                    t = tempfile.mkdtemp(prefix='t.', dir=d)
                    shutil.copy(os.path.join(d, 'upload.jks'), os.path.join(t, 'upload.jks'))
                    env = {'KS_PASS': 'changeit', 'RUNNER_TEMP': t, 'JAVA_TOOL_OPTIONS': '', '_JAVA_OPTIONS': ''}
                    env.update(more)
                    st, out, *_ = runstep(run, env, cwd=w)
                    return st, out
                st, out = verify('good.aab')
                ok(st == 0, 'android-release.yml: a bundle signed with the keystore\'s upload key passes', out[-300:])
                st, out = verify('other.aab')
                ok(st != 0, 'android-release.yml: a bundle signed with another key is refused ("jar verified" was enough)', out[-300:])
                st, out = verify('unsigned.aab')
                ok(st != 0, 'android-release.yml: an unsigned bundle is refused', out[-300:])
                st, out = verify('good.aab', WANT_SHA256='00:11:22')
                ok(st != 0, 'android-release.yml: a bundle whose signer is not the certificate the repository names is refused', out[-300:])
            except RuntimeError as e:
                skip('cannot make keys and bundles here (%s)' % str(e)[:120])
        else:
            skip('no keytool and jarsigner to sign a bundle with')
            ok('keytool -printcert -jarfile' in run and 'upload.jks' in run, 'android-release.yml: the signer\'s certificate is compared with the upload key\'s (by the text)')

if 'ios-release.yml' in wfs:
    wf = wfs['ios-release.yml']
    s = [s for _, _, s in steps(wf) if stepname(s) == 'App Store Connect key']
    if ok(len(s) == 1, 'ios-release.yml: a step writes the App Store Connect key'):
        run = s[0]['run']
        st, out, o, e, d = runstep(run, {'UPLOAD': '1'})
        ok(st != 0, 'ios-release.yml: a run that is to upload and has no key fails (it was green, with nothing uploaded)', out[-200:])
        st, out, o, e, d = runstep(run, {'UPLOAD': '0'})
        ok(st == 0 and 'have=0' in o, 'ios-release.yml: a run that is not to upload builds unsigned with no key', out[-200:])
        st, out, o, e, d = runstep(run, {'UPLOAD': '1', 'KEY_ID': 'ABCDE12345', 'ISSUER': '01234567-89ab-cdef-0123-456789abcdef', 'KEY': 'k'})
        ok(st == 0 and 'have=1' in o and 'ASC_KEY_ID=ABCDE12345' in e, 'ios-release.yml: with the key, it is written for the archive step', out[-200:])
    arch = [s for _, _, s in steps(wf) if stepname(s).startswith('Archive')]
    ok(len(arch) == 1 and 'KEY-ID' in arch[0].get('run', '') and re.search(r'\|\s*\$mask\s*\|\s*tee', arch[0].get('run', '')) is not None,
       'ios-release.yml: the key\'s id and issuer are taken out of the log before it is kept')
    up = [s for _, _, s in steps(wf) if 'upload-artifact' in s.get('uses', '') and 'build/ios/export' in s.get('with', '')]
    ok(len(up) == 1 and not canrun(up[0].get('if'), {'github.event_name': 'push', 'github.ref_type': 'tag', 'github.ref': 'refs/tags/v1'})
       and not canrun(up[0].get('if'), {'github.event_name': 'pull_request', 'github.ref_type': 'branch', 'github.ref': 'refs/pull/1/merge'}),
       'ios-release.yml: the signed .ipa is kept as an artifact only by a manual run that does not upload')
    s = [s for _, _, s in steps(wf) if stepname(s) == 'Push to ios-store-screenshots']
    if ok(len(s) == 1, 'ios-release.yml: a step pushes the screenshots'):
        run = s[0]['run']
        def push(files):
            d = tempfile.mkdtemp(prefix='shots.', dir=SCRATCH)
            os.mkdir(os.path.join(d, 'shots'))
            for n in files:
                open(os.path.join(d, 'shots', n), 'w').write('jpeg')
            stub = os.path.join(d, 'bin')
            os.mkdir(stub)
            open(os.path.join(stub, 'git'), 'w').write('#!/bin/sh\necho "$@" >> "%s/git.log"\n' % d)
            os.chmod(os.path.join(stub, 'git'), 0o755)
            st, out, *_ = runstep(run, {'PATH': stub + ':' + os.environ['PATH'], 'GH_TOKEN': 't', 'GITHUB_REPOSITORY': 'o/r',
                                        'GITHUB_SHA': '0123456789abcdef', 'GITHUB_RUN_ID': '1'}, cwd=d)
            log = open(os.path.join(d, 'git.log')).read() if os.path.exists(os.path.join(d, 'git.log')) else ''
            return st, out, log
        four = ['iphone69-1-first-launch.jpg', 'iphone69-2-desktop.jpg', 'ipad13-1-first-launch.jpg', 'ipad13-2-desktop.jpg']
        st, out, log = push(four)
        ok(st == 0 and 'push -f' in log, 'ios-release.yml: a whole set of screenshots is pushed', '%d %s %s' % (st, out[-200:], log))
        st, out, log = push(four[:2] + four[3:])
        ok(st != 0 and 'push' not in log, 'ios-release.yml: with a screenshot missing the branch is not pushed over', '%d %s' % (st, log))

if 'publish.yml' in wfs:
    wf = wfs['publish.yml']
    names = [stepname(s) for _, _, s in steps(wf)]
    def at(n):
        return names.index(n) if n in names else -1
    b, a, n = at('Build and push'), at('Attest build provenance'), at('Name the attested image by its version')
    ok(0 <= b < a < n, 'publish.yml: the image is pushed by its commit, attested, and then given its version\'s names', '%d %d %d' % (b, a, n))
    build = [s for _, _, s in steps(wf) if stepname(s) == 'Build and push']
    ok(len(build) == 1 and 'steps.meta.outputs.tags' in build[0].get('with', '') and 'steps.names' not in build[0].get('with', '').split('labels')[0],
       'publish.yml: the build pushes under the commit\'s name alone')
    ok(re.search(r'latest=\$\{\{ steps\.gate\.outputs\.latest \}\}', wf['text']) is not None and
       re.search(r'enable=\$\{\{ steps\.gate\.outputs\.minor \}\}', wf['text']) is not None and 'latest=auto' not in wf['text'],
       'publish.yml: latest and major.minor are given only where the gate says they move forward')
    ok(at('The version is not published yet') >= 0 and at('The version is not published yet') < b,
       'publish.yml: a version already in the registry is refused before anything is pushed')
    def docker(step, answer, status, env):
        """the step with a docker of the test's own, which logs its arguments"""
        d = tempfile.mkdtemp(prefix='docker.', dir=SCRATCH)
        stub = os.path.join(d, 'bin')
        os.mkdir(stub)
        open(os.path.join(stub, 'docker'), 'w').write('#!/bin/sh\necho "$@" >> "%s/docker.log"\necho "%s"\nexit %d\n' % (d, answer, status))
        os.chmod(os.path.join(stub, 'docker'), 0o755)
        e = {'PATH': stub + ':' + os.environ['PATH'], 'GITHUB_REPOSITORY': 'Owner/Repo'}
        e.update(env)
        st, out, *_ = runstep(step['run'], e, cwd=d)
        log = open(os.path.join(d, 'docker.log')).read() if os.path.exists(os.path.join(d, 'docker.log')) else ''
        return st, out, log
    s = [s for _, _, s in steps(wf) if stepname(s) == 'The version is not published yet']
    if s:
        st, out, log = docker(s[0], 'Name: ghcr.io/owner/repo:1.2.3', 0, {'VERSION': '1.2.3'})
        ok(st != 0 and 'ghcr.io/owner/repo:1.2.3' in log, 'publish.yml: a version the registry has is not published again', '%d %s' % (st, log))
        st, out, log = docker(s[0], 'ERROR: ghcr.io/owner/repo:1.2.3: not found', 1, {'VERSION': '1.2.3'})
        ok(st == 0, 'publish.yml: a version the registry has not is published', '%d %s' % (st, out[-200:]))
        st, out, log = docker(s[0], 'ERROR: unexpected status from HEAD request: 401 Unauthorized', 1, {'VERSION': '1.2.3'})
        ok(st != 0, 'publish.yml: a registry that could not be asked is not taken for one without the version', '%d %s' % (st, out[-200:]))
    s = [s for _, _, s in steps(wf) if stepname(s) == 'Name the attested image by its version']
    if s:
        st, out, log = docker(s[0], '', 0, {'VERSION': '1.2.3', 'DIGEST': 'sha256:abc',
                              'NAMES': 'ghcr.io/owner/repo:1.2.3\nghcr.io/owner/repo:1.2\nghcr.io/owner/repo:latest'})
        lines = log.strip().split('\n')
        ok(st == 0 and len(lines) == 3 and all(l.endswith('ghcr.io/owner/repo@sha256:abc') for l in lines)
           and '-t ghcr.io/owner/repo:1.2.3 ' in lines[-1] and ':latest' in log and ':1.2 ' in log,
           'publish.yml: each name is given to the attested digest, the version\'s own last', '%d %s' % (st, log))

shutil.rmtree(SCRATCH, ignore_errors=True)
print('%d passed, %d failed, %d skipped' % (PASSED, FAILED, SKIPPED))
sys.exit(1 if FAILED else 0)
