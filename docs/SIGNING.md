# Signing programs for InferNode

How a developer signs a Dis module, and how somebody else comes to run it.

A machine that takes signed releases is in **strict mode**: it loads only
modules signed by a key it trusts. A program you compile, on it or anywhere
else, does not run there until you have signed it and the machine's owner has
said that they trust you. A machine that is not in strict mode runs it signed
or not.

You need no certificate, and nobody's permission to make a key.

## In short

Once, in a shell window, logged in:

```
run /lib/sh/audit-setup
cat /mnt/audit/pubkey > me.pub
```

For each program:

```
limbo hello.b
auth/dissign hello.dis
```

Give people `hello.dis` and `me.pub`, and tell them your key's fingerprint
some other way:

```
sha1sum -2 384 < me.pub
```

## 1. Make a key, once

```
run /lib/sh/audit-setup
```

- **Log in first.** The secret key is made inside factotum and kept in your
  secstore, under your password, and your security key if the account has one.
  It is never in a file. If you skipped the login, it is gone when InferNode
  stops.
- **`run`, not `sh`.** With `sh` the key is made, but `/mnt/audit` is not
  there in your window until InferNode is started again.
- It turns the audit log on. One key signs the log and your programs; what is
  signed says which it is, so neither passes for the other.
- **Do it once.** A second time replaces the key, and everyone who trusted the
  first must remove it and add the new one.

The key has your user name. If yours was made before 2027 it is called
`audit`, as everybody's was, and nobody can trust two developers of one name:
run this again before you give it out. To see the name:

```
sed -n 2p /mnt/audit/pubkey
```

A name can have letters, digits, `-`, `_` and `.`, and no more than 64 of them.

## 2. Sign

```
auth/dissign hello.dis
```

It takes any number of files, and signs each in its place. Or open the file in
the Module manager (`wm/rt`) and choose Properties, Sign module.

Sign last. A signature is of the exact file: compile again, or change the
module's flags, and it must be signed again. Sign every module of your
program, those it loads as well as the one that is started.

To check, before you send it:

```
auth/dissign -n -k me.pub *.dis
```

names the files that your key has **not** signed. No output is what you want.

## 3. Give it out

Send the signed `.dis` files and your public key, `me.pub`. The public key is
no secret.

Send the fingerprint another way: say it on the telephone, or put it on a page
that people know is yours. Whoever can change the key on its way can change a
fingerprint that travels with it.

```
sha1sum -2 384 < me.pub
```

## 4. What the other person does

1. Settings, **Trusted Developers**: type the name of the file with your key,
   and press Look it up.
2. Compare the fingerprint shown with the one you gave them.
3. Enter their password, and touch the security key if the account has one.
4. Start InferNode again, and log in.

Your programs run from then on. They do not run before the login, or if it is
skipped: the keys are in that person's secstore.

To stop trusting you they type your name in the same place. It takes effect at
the next start.

**This is all they have to go by, so tell them plainly:** a developer who is
trusted is trusted with everything. Your programs are not confined, and can do
whatever InferNode's own can.

## Your own machine

If it is in strict mode, what you compile does not run on it either. Trust your
own key, as in section 4, and sign after each compile. Or turn strict mode off
in Settings, Updates; that too is from the next start.

## When it does not work

| What you see | Why |
|---|---|
| `security violation: not signed` | Nobody signed it, or it was changed or compiled again after; or whoever signed it is not trusted here; or they are, and you have not started again and logged in |
| `dissign: hello.dis: no factotum` | You are not logged in |
| `/mnt/audit/pubkey` does not exist | `audit-setup` was run with `sh`: start again, or `mount {auditfs} /mnt/audit` |
| `another key of NAME's is trusted` | They have a key of that name already, perhaps your last one: remove it first |
| `NAME is the name of a key of InferNode's own, or its key` | That name cannot be a developer's: make a key as another user |

## What a signature does not say

- **Not that a program is good**, only who signed it and that it is unchanged.
- **Not which version it is.** An old module you signed still loads. There is
  no list of withdrawn signatures: a key is trusted or it is not.
- **Nothing about shell scripts.** They are not modules and are not checked.
- **Nothing about a release of InferNode.** Those have keys of their own, which
  each machine has from the start. A developer's key never counts for one.

If your secret key may have been taken, tell everyone who trusts it to remove
it, and make another.

## More

- The signature: SHA-384 and ML-DSA-87, in the module's header (dis(6)).
- dissign(8), sign(3), dist(8) "Strict mode", factotum(4).
- How releases are signed and checked: [UPDATES.md](UPDATES.md), section 6c.
