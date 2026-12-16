# keys.sh -- a signer and a certificate under it in /tmp/xb/keys, for the
# authenticated mounts of serve.sh, loop.sh and client.sh.  Run once, on
# one machine; copy /tmp/xb/keys/default to every other machine taking part.
load std
mkdir -p /tmp/xb/keys
user=`{cat /dev/user}
auth/createsignerkey -f /tmp/xb/keys/signer crossbench-signer > /dev/null
auth/mkauthinfo -k 'key=/tmp/xb/keys/signer' $user /tmp/xb/keys/default
echo keys made
