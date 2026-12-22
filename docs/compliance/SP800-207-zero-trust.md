# Compliance Evidence — NIST SP 800-207 (Zero Trust Architecture)

**Standard:** NIST SP 800-207, *Zero Trust Architecture* (Aug 2020).
**Roadmap row:** Federal / government — Zero Trust, Tier 0 ("Default posture — no
ambient authority — mostly document it").
**Tracking epic:** [INFR-328].
**Artifact date:** 2026-06-22.
**Overall status:** **Met (architectural posture).** Zero Trust is not a feature InferNode
adds; it is the **default and only** posture of the runtime. A process can act only on
what is bound into its per-process namespace — there is no ambient authority to fall back
on. This artifact documents the mechanism and the evidence, as the roadmap directs.

---

## 1. What SP 800-207 requires (tenets, §2.1) and how InferNode meets each

SP 800-207 frames Zero Trust as seven tenets. InferNode satisfies them *by construction*,
because the access primitive is the per-process namespace rather than an ambient
user/host identity.

| # | SP 800-207 tenet (abridged) | InferNode mechanism | Evidence |
|---|------------------------------|---------------------|----------|
| 1 | All data sources & compute are resources | Everything is a file served over Styx/9P | `doc/styx.ms`; `docs/NAMESPACE.md` |
| 2 | All communication secured regardless of network location | 9P-over-TLS + native STS transport, **hybrid PQ** (X25519+ML-KEM, DH+ML-KEM) | `docs/compliance/CNSA-2.0.md` §4; `docs/CRYPTO-MODERNIZATION.md` §10 |
| 3 | Access granted **per-session** | Each agent/process forks its own namespace and is restricted at start of session | `appl/veltro/SECURITY.md` (3 entry points: tools9p/veltro/spawn) |
| 4 | Access by **dynamic policy**, least privilege | Capability set → `restrictns(caps)` bind-replace allowlist; child caps ≤ parent caps | `appl/veltro/nsconstruct.b`; `docs/history/NAMESPACE_SECURITY_REVIEW.md` §11 |
| 5 | Integrity/posture of assets monitored | `verifyns()` post-restriction audit (positive + negative assertions); formal verification of the kernel primitive | `appl/veltro/SECURITY.md` §Verification; `formal-verification/` |
| 6 | **Authn/authz strictly enforced before access** | Resource simply **does not exist** in the namespace if not granted — enforcement is structural, not a checkpoint that can be skipped | `docs/history/NAMESPACE_SECURITY_REVIEW.md` §3.1–3.2 |
| 7 | Collect state to improve posture | `emitauditlog()` records namespace operations; subagent trajectory logging | `appl/veltro/SECURITY.md` (Security Properties: "Auditable") |

---

## 2. The core claim: no ambient authority

On conventional OSes a process inherits the full authority of its UID; "zero trust" is
then bolted on as policy that code must remember to consult. **Inferno inverts this.** What
a process can reach *is* its namespace. If a name is not bound, the process cannot
express it — there is no `/etc/passwd` to deny access to, because it is not in the name
space at all.

That is one half. The other is who the process is: what it may do to a name it does
reach is decided by that name's file server, against the process's user. A confined
agent is therefore not the session's owner but `none` (`/dev/user`, written once its
name space is made, one way). The owner's files are what their permissions give
anyone; what the agent may change is a mount, served by a process that is still the
owner; what it is lent to read is a read-only export (`Sys->EXPREADONLY`), which
refuses every change itself (`appl/veltro/SECURITY.md`, Overview: what refuses what).
The name space alone was once asked to do both, with a read-only flag on a bind; it
was lost wherever a mount point or a union lay beneath the bind (#1392), and is gone
from the kernels (#1475).

- **Default-deny by replacement.** `restrictdir(target, allowed)` builds a shadow
  directory of only the allowed items and bind-replaces (`MREPL`) the target. Everything
  not on the allowlist becomes *invisible*, not *forbidden*. (`appl/veltro/nsconstruct.b`;
  model in `docs/history/NAMESPACE_SECURITY_REVIEW.md` §11.1.)
- **Capability attenuation.** A child forks an already-restricted namespace and can only
  narrow it further. For a spawned child the grant is also checked: `spawn` gives a
  child a path only inside a grant its parent holds (`appl/veltro/SECURITY.md`, "Layered
  Restriction" and the spawn tool). An escape from a delegated subtree was found by an
  adversarial test and is recorded, with the design that closes it, in
  `docs/decisions/0001-rooted-agent-capabilities.md` (status: Proposed).
- **Device-attach gate.** Even kernel `#x` device naming is closed off:
  `pctl(NODEVS)` blocks `sys->bind("#U", …)` / `#sfactotum` / `#p`. The kernel gate is
  in `namec` (`emu/port/chan.c`) and in `emu/port/devindir.c`: the `"|esDa"` exception
  allowlist (pipe, env, srv with an empty spec, ssl, tls). Applied unconditionally
  in spawned children (`appl/veltro/tools/spawn.b`).
- **Truthful environment.** Because denial is by absence, an agent never sees an "access
  denied" on a path it can name — eliminating the probing oracle. (`appl/veltro/SECURITY.md`
  Security Properties: "Truthful namespace".)

This is the property the roadmap calls out: *"a process cannot name what isn't bound."*

## 3. Assurance — what has been checked by machine, and what has not

Parts of the namespace mechanism have been model-checked or bounded-checked.
That is evidence for the design; it is **not a proof that the C
implementation isolates namespaces**, and `formal-verification/README.md`
("What this does and does not establish") is the authority on its scope:

| What was checked | Tool | Result | Limits | Source |
|------------------|------|--------|--------|--------|
| A specification of the namespace copy: post-copy mounts do not leak across namespaces (`NamespaceIsolation`) and 10 other invariants | TLA+ | Holds in every reachable state of the **small** configuration (exhaustive) | The medium run is incomplete and is not a result; the model cannot express shared mount structure, so it does not rule out a bug in the C | `formal-verification/results/VERIFICATION-RESULTS.md` |
| Three use-after-free races in the name space code | SPIN | Found in a model of the code before its fix, absent in a model of the fixed code | Models, not the C; `tests/pgrp_race_test.b` exercises the fixes on the emulator | `formal-verification/spin/` |
| `pgrpcpy()`'s deep copy, on a copy of the C | CBMC | The child gets its own mount head, shares and counts the channel; a mutation that aliases the parent's fails | Bounded: one mount, one concrete shape; error paths not covered | `formal-verification/cbmc/`, `results/PHASE3-CBMC-RESULTS.md` |

Not established by any of this: lock ordering, `exportfs` escape in general
(ancestor binds are not modelled), `restrictdir`, `bind` semantics, union
mounts, the `nodevs` device gate, tools9p, the Dis VM or the JIT.

In CI (`.github/workflows/formal-verification.yml`), on every push: SPIN in
quick mode (assertions and deadlock) and CBMC in quick mode (model harnesses
and the PQC crypto harnesses). Not in CI: TLA+ (`./run-verification.sh
small`, run by hand), the SPIN race model's LTL properties and
expected-violation checks, and the `pgrpcpy` harnesses (`./verify-all.sh
full`).

## 4. Tests

| Test | Covers |
|------|--------|
| `tests/veltro_security_test.b` | allowlist visibility, exclusion of non-granted items, `restrictns()` full policy, `verifyns()` violation detection, audit logging, negative assertions on `/.env`/`/.git`/`/CLAUDE.md`/`/n/local` |
| `tests/veltro_concurrent_test.b` | concurrent init / restrictdir / restrictns (race safety) |

## 5. Residual notes (observability / future hardening)

- **`NODEVS` device-attach gate — applied.** `pctl(NODEVS)` is set at every agent
  FORKNS site: the spawned child (`appl/veltro/tools/spawn.b:1244`), the agent loop
  (`appl/veltro/veltrosrv.b:1396`, right after `FORKNS`), and each tool worker in
  `tools9p.b` (`:1295`; `exec` applies its own in `tools/exec.b:315`). The kernel
  gate (`namec` in `emu/port/chan.c`, the `utfrune("|esDa", r)` test) then blocks any `#x` attach outside the `|esDa`
  allowlist, so device-attach cannot bypass path restriction. Locked in by
  `testNodevsBlocksDeviceAttach` in `tests/veltro_security_test.b` (asserts `#p` /
  `#sfactotum` bind fails after `NODEVS`). The only un-gated `FORKNS` is the throwaway
  manifest fork in `tools9p.b`'s `emitmanifestnow()`, whose namespace is discarded and
  which runs no agent code — not a sandbox. (INFR-341 — verified already implemented.)
- **`nsaudit`** (config-time authority linter, `appl/cmd/nsaudit.b`; CI runs
  `tests/host/nsaudit_rules_test.sh` and `nsaudit_profiles_test.sh`) — a *pre-flight* check that a shipped capability set grants only intended authority. It
  strengthens tenet 7 evidence; the namespace remains the enforcer regardless.

## 6. Disposition

SP 800-207's tenets are satisfied by the default runtime posture, and the mechanism is
documented and tested. **Met** for the architectural posture. The kernel isolation it
rests on is tested, and in part model-checked (section 3); it is not formally verified. The `NODEVS` device-attach gate is applied at all agent
sites and test-locked; `nsaudit` (pre-flight config linter) adds observability on top
and runs in CI.

## 7. References

- NIST SP 800-207, *Zero Trust Architecture*.
- `docs/NAMESPACE.md`, `docs/NAMESPACE-LAYOUT.md`, `docs/history/NAMESPACE_SECURITY_REVIEW.md`.
- `appl/veltro/SECURITY.md` (v3 namespace security model).
- `formal-verification/README.md` and `formal-verification/results/`.
- Pike et al., *The Use of Name Spaces in Plan 9*.
