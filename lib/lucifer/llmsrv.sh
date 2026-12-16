#!/dis/sh.dis
# llmsrv.sh — (re-)start the LLM service from /lib/ndb/llm.
#
# Run in the background by Lucifer's boot (lib/lucifer/boot.sh) and by a
# standalone Xenith (tools/xen), so both reach the model the same way:
# a remote /mnt/llm mounted over 9P, or a local llmsrv on the configured
# backend.  Needs std loaded.
#
# Local boot must NEVER block on remote InferNode availability — see
# docs/postmortems/2026-05-04-local-boot-decoupled-from-remote-llm.md.
# A probe of /mnt/llm/new would walk into a potentially-degraded 9P
# export and block indefinitely (no protocol-level timeout); run this in
# a backgrounded subshell so the caller comes up regardless.

llmmode=`{sed -n 's/^mode=//p' /lib/ndb/llm >[2] /dev/null}
if {~ $llmmode remote} {
	llmdial=`{sed -n 's/^dial=//p' /lib/ndb/llm}
	# The mount point may not be there: mnt/ is not in the source (a
	# checkout, and so an app built from one, has only the few that were
	# added by name), and mount does not make it.  Without this a phone
	# set to Remote 9P had no agent at all (iPhone, 2026-12-14).
	mkdir -p /mnt/llm >[2] /dev/null
	llmauth=`{sed -n 's/^auth=//p' /lib/ndb/llm >[2] /dev/null}
	llmkey=`{sed -n 's/^keyfile=//p' /lib/ndb/llm >[2] /dev/null}
	if {~ $llmkey ''} { llmkey=/lib/keyring/serve-llm }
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
			# is tried again for a minute, not once.  This is already in
			# the boot's background, so nothing waits on it.
			for try in 1 2 3 4 5 6 7 8 9 10 11 12 {
				if {! ftest -e /mnt/llm/new} {
					mount -k $llmkey $llmdial /mnt/llm >[2] /dev/null
					if {! ftest -e /mnt/llm/new} {sleep 5}
				}
			}
		}{
			echo 'boot: keyring auth requested but keyfile not found at' $llmkey
		}
	}{
		mount -A $llmdial /mnt/llm >[2] /dev/null
	}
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
