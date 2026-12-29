#!/dis/sh.dis
# llmsrv.sh — start the LLM service from /lib/ndb/llm: a remote /mnt/llm
# mounted over 9P, or a local llmsrv on the configured backend.  Needs
# std loaded.
#
# Run once, by the login profile (lib/sh/profile), and so for every
# login shell's session: Lucifer, the Desktop, a standalone Xenith, a
# headless shell.  A board, which has its own profile, runs it from its
# boot.  It was run again after the login screen, because llmsrv exited
# when its key was still locked in secstore; llmsrv now looks for the key
# when a request needs it, and one start is all there is.
#
# Local: llmsrv in the foreground; it returns once /mnt/llm is mounted
# (it dials nothing until asked), so what follows can count on it.
# Remote: in the background, so that nothing waits on another machine:
# a 9P mount has no timeout of its own, and an export can accept TCP and
# never answer (docs/postmortems/2026-05-04-local-boot-decoupled-from-
# remote-llm.md).

llmmode=`{sed -n 's/^mode=//p' /lib/ndb/llm >[2] /dev/null}
if {~ $llmmode remote} {
	{
		llmdial=`{sed -n 's/^dial=//p' /lib/ndb/llm}
		# The mount point may not be there: mnt/ is not in the source (a
		# checkout, and so an app built from one, has only the few that were
		# added by name), and mount does not make it.  Without this a phone
		# set to Remote 9P had no agent at all (iPhone, 2026-12-14).
		mkdir -p /mnt/llm >[2] /dev/null
		llmauth=`{sed -n 's/^auth=//p' /lib/ndb/llm >[2] /dev/null}
		llmkey=`{sed -n 's/^keyfile=//p' /lib/ndb/llm >[2] /dev/null}
		if {~ $#llmkey 0} { llmkey=/lib/keyring/serve-llm }
		if {~ $llmauth keyring} {
			# Biometric secstore opportunistic unlock (INFR-169
			# follow-up). If /phone/bio_status reports available
			# and the on-disk keyfile is missing, ask the OS
			# secure-element to release the slot. The user sees a
			# FaceID/TouchID prompt. /tmp/serve-llm is tmpfs in
			# the per-boot namespace, so it never hits flash.
			if {! ftest -f $llmkey} {
				if {~ `{cat /phone/bio_status >[2] /dev/null} available} {
					if {bioget serve-llm /tmp/serve-llm >[2] /dev/null} {
						llmkey=/tmp/serve-llm
					}
				}
			}
			if {ftest -f $llmkey} {
				# A phone's way to the server may not be up when the app
				# starts (a VPN coming up, the network changing): the mount
				# is tried again for a minute, not once.
				for try in 1 2 3 4 5 6 7 8 9 10 11 12 {
					if {! ftest -e /mnt/llm/new} {
						mount -k $llmkey $llmdial /mnt/llm >[2] /dev/null
						if {! ftest -e /mnt/llm/new} {sleep 5}
					}
				}
				# still not there: once more, saying why (a key file of an
				# older release is refused, and must be made again)
				if {! ftest -e /mnt/llm/new} {mount -k $llmkey $llmdial /mnt/llm}
			}{
				echo 'llm: keyring auth requested but keyfile not found at' $llmkey
			}
		}{
			mount -A $llmdial /mnt/llm >[2] /dev/null
		}
	} &
}{
	llmbackend=`{sed -n 's/^backend=//p' /lib/ndb/llm >[2] /dev/null}
	llmurl=`{sed -n 's/^url=//p' /lib/ndb/llm >[2] /dev/null}
	llmmodel=`{sed -n 's/^model=//p' /lib/ndb/llm >[2] /dev/null}
	# autocompact=<tokens>: where a session's history is summarised
	# (llmsrv -c; its own default when unset).
	llmcompact=`{sed -n 's/^autocompact=//p' /lib/ndb/llm >[2] /dev/null}
	llmwindow=`{sed -n 's/^window=//p' /lib/ndb/llm >[2] /dev/null}
	llmopts=()
	if {! ~ $#llmcompact 0} { llmopts=(-c $llmcompact) }
	if {! ~ $#llmwindow 0} { llmopts=($llmopts -C $llmwindow) }
	# backend=cli/codex are the host-side CLI gateways (claude-gate,
	# codex-gate) — OpenAI-shaped on localhost, so llmsrv dials them
	# the same way.
	if {~ $llmbackend openai cli codex} {
		if {! ~ $#llmmodel 0} {
			llmsrv $llmopts -b openai -u $llmurl -M $llmmodel >[2] /dev/null
		}{
			llmsrv $llmopts -b openai -u $llmurl >[2] /dev/null
		}
	}{
		if {! ~ $#llmmodel 0} {
			llmsrv $llmopts -M $llmmodel >[2] /dev/null
		}{
			llmsrv $llmopts >[2] /dev/null
		}
	}
}
