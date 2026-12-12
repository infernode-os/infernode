#!/bin/sh
#
# The onnx voice backend's pronunciation (emu/port/speechkokoro.c),
# compiled by itself: text to Kokoro's phonemes from misaki's British
# dictionary, with flite's rules for a word it lacks.  No sound is made
# and ONNX Runtime's library is not needed, only its header and the
# dictionary: skipped where flite's headers, the header or
# lib/speech/voices/gb_gold.json are absent (speechmodel bf_isabella.bin
# fetches the dictionary).
#
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
ORT=${ONNXRUNTIME_DIR:-$HOME/sdks/onnxruntime}
if [ ! -f /usr/include/flite/flite.h ] || [ ! -f "$ORT/include/onnxruntime_c_api.h" ] || [ ! -f "$ROOT/lib/speech/voices/gb_gold.json" ]; then
	echo "SKIP: kokoro (needs flite's headers, $ORT/include/onnxruntime_c_api.h and lib/speech/voices/gb_gold.json)"
	exit 0
fi
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
if ! cc -O1 -DKOKORO_MAIN -DHAVE_FLITE -I"$ORT/include" "$ROOT/emu/port/speechkokoro.c" -o "$T/kokoro" \
	-lflite_cmu_us_slt -lflite_usenglish -lflite_cmulex -lflite -lm -ldl -lpthread $(ls /usr/lib/*/libasound.so.2 >/dev/null 2>&1 && echo -l:libasound.so.2) 2>"$T/cc.err"; then
	echo "FAIL: speechkokoro.c does not compile by itself"; sed 5q "$T/cc.err"; exit 1
fi
fails=0
check() {	# text, phonemes, what
	got=$("$T/kokoro" -p "$ROOT" bf_isabella "$1")
	if [ "$got" = "$2" ]; then echo "PASS: $3"; else echo "FAIL: $3: got $got"; fails=$((fails+1)); fi
}
check "I can't find the path to the bath in the castle garden." "ˌI kˈɑːnt fˈInd ðə pˈɑːθ tə ðə bˈɑːθ ɪn ðə kˈɑːsᵊl ɡˈɑːdᵊn." "Received Pronunciation's long a, from the dictionary"
check "Shall I ask her to send the schedule on Tuesday?" "ʃˌal ˌI ˈɑːsk hɜː tə sˈɛnd ðə ʃˈɛdjuːl ˌɒn tjˈuːzdA?" "schedule and Tuesday as in Britain"
check "This is Veltro." "ðˌɪs ɪz vˈɛltɹQ." "a word no dictionary has, sounded out"
check "Record a message and present the record to him." "ɹɪkˈɔːd ɐ mˈɛsɪʤ and pɹɪzˈɛnt ðə ɹˈɛkɔːd tə hˌɪm." "verb and noun told apart"
check "read my messages" "ɹˈiːd mI mˈɛsɪʤɪz" "a command's read is the present"
check "She moved to Bath in 2019." "ʃˌiː mˈuːvd tə bˈɑːθ ɪn twˈɛnti nˌIntˈiːn." "a year as words, -ed on a known stem"
check "the apple and the pear" "ði ˈapᵊl and ðə pˈɛː" "the before a vowel"
[ $fails = 0 ] && echo "ALL PASS" || exit 1
