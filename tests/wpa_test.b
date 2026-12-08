implement WpaTest;

#
#	wpakey(2) against published test vectors, and the four-way
#	handshake against a synthetic one.
#
#	Every constant asserted here comes from a document, not from this
#	implementation:
#
#	  RFC 6070            PBKDF2-HMAC-SHA1
#	  IEEE 802.11i H.4    the passphrase-to-PSK mapping
#	  IEEE 802.11i H.3    the PRF
#	  RFC 3394 4.1/4.3/4.6  AES key unwrap
#
#	The handshake frames are not from a document -- there is no
#	published four-way capture with its passphrase -- so they were
#	built to the IEEE 802.11 8.5 layouts and their key schedule,
#	MICs and key wrap computed with an independent implementation of
#	the same primitives (Python's hmac/hashlib and the pyca AES key
#	wrap).  What they prove is that this Limbo composes those
#	primitives the way the standard does, which is exactly where a
#	supplicant goes wrong.  What they cannot prove is that any access
#	point agrees; only a board can say that.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "keyring.m";

include "wpakey.m";
	wpakey: Wpakey;
	Supp, Action: import wpakey;

WpaTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/wpa_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

#
#	RFC 6070.  Test case 4 (16777216 rounds) is left out: it is the
#	same code path as case 3 and takes minutes.
#
testPbkdf2(t: ref T)
{
	pw := array of byte "password";
	salt := array of byte "salt";

	t.assertseq(wpakey->hex(wpakey->pbkdf2_sha1(pw, salt, 1, 20)),
		"0c60c80f961f0e71f3a9b524af6012062fe037a6", "RFC 6070 case 1");
	t.assertseq(wpakey->hex(wpakey->pbkdf2_sha1(pw, salt, 2, 20)),
		"ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957", "RFC 6070 case 2");
	t.assertseq(wpakey->hex(wpakey->pbkdf2_sha1(pw, salt, 4096, 20)),
		"4b007901b765489abead49d926f721d065a429c1", "RFC 6070 case 3");

	# Case 5 needs two blocks and a truncated second one.
	t.assertseq(wpakey->hex(wpakey->pbkdf2_sha1(
			array of byte "passwordPASSWORDpassword",
			array of byte "saltSALTsaltSALTsaltSALTsaltSALTsalt", 4096, 25)),
		"3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038", "RFC 6070 case 5");

	# Case 6 has a NUL in both the password and the salt, which is
	# why these two are byte arrays rather than strings.
	t.assertseq(wpakey->hex(wpakey->pbkdf2_sha1(
			wpakey->unhex("7061737300776f7264"),
			wpakey->unhex("7361006c74"), 4096, 16)),
		"56fa6aa75548099dcc37d7f03425e0c3", "RFC 6070 case 6");
}

#
#	IEEE 802.11i-2004 Annex H.4: passphrase and network name to PSK.
#
testPsk(t: ref T)
{
	t.assertseq(wpakey->hex(wpakey->psk("password", "IEEE")),
		"f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e",
		"802.11i H.4 case 1");
	t.assertseq(wpakey->hex(wpakey->psk("ThisIsAPassword", "ThisIsASSID")),
		"0dc0d6eb90555ed6419756b9a15ec3e3209b63df707dd508d14581f8982721af",
		"802.11i H.4 case 2");
	t.assertseq(wpakey->hex(wpakey->psk(
			"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
			"ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ")),
		"becb93866bb8c3832cb777c2f559807c8c59afcb6eae734885001300a981cc62",
		"802.11i H.4 case 3");
}

#
#	The credential as it is actually stored, in either form.
#
#	The passphrase cases are Annex H.4's again, so the stretched path
#	is still held against the document.  The key cases assert the
#	other half of the rule: 64 hexadecimal digits are the key itself,
#	and that reading does not depend on the network name, which is
#	the whole point -- a stored key is already salted with its essid.
#	The remaining cases pin the boundary, because a credential read
#	as the wrong kind produces a handshake that fails with no hint
#	why.
#
testPmkfor(t: ref T)
{
	# 802.11i H.4 case 1: a passphrase is still stretched.
	h4 := "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e";
	t.assertseq(wpakey->hex(wpakey->pmkfor("password", "IEEE")), h4,
		"a passphrase is still stretched (H.4 case 1)");

	# 64 hexadecimal digits are the key, whatever the essid.
	t.assertseq(wpakey->hex(wpakey->pmkfor(h4, "IEEE")), h4,
		"64 hex digits taken verbatim");
	t.assertseq(wpakey->hex(wpakey->pmkfor(h4, "some other network")), h4,
		"a stored key does not depend on the essid");

	# hexval takes A-F as well as a-f, so upper case is a key too.
	t.assertseq(wpakey->hex(wpakey->pmkfor(
			"F42C6FC52DF0EBEF9EBB4B90B38A5F902E83FE1B135A70E23AED762E9710A12E",
			"IEEE")),
		h4, "upper case hex is a key");

	# 63 characters cannot be a key, so they are a passphrase.
	t.assertseq(wpakey->hex(wpakey->pmkfor(h4[0:63], "IEEE")),
		wpakey->hex(wpakey->psk(h4[0:63], "IEEE")),
		"63 hex digits is a passphrase");

	# 64 characters that are not hexadecimal are a passphrase.
	pw := "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz";
	t.assertseq(wpakey->hex(wpakey->pmkfor(pw, "IEEE")),
		wpakey->hex(wpakey->psk(pw, "IEEE")),
		"64 non-hex characters is a passphrase");

	# One non-hex digit among 63 hex ones is still a passphrase: the
	# length test alone must not decide it.
	t.assertseq(wpakey->hex(wpakey->pmkfor("z"+h4[1:], "IEEE")),
		wpakey->hex(wpakey->psk("z"+h4[1:], "IEEE")),
		"64 characters, one not hex, is a passphrase");
}

#
#	IEEE 802.11i-2004 Annex H.3: the PRF.  The published cases are
#	PRF-192; PRF-512 is the length the handshake actually uses, and
#	the construction makes every shorter output a prefix of every
#	longer one, so asking for 512 bits and checking the first 192
#	against the published value tests the four-block path against a
#	document.
#
testPrf(t: ref T)
{
	jefe := array of byte "Jefe";
	b1 := array of byte "what do ya want for nothing?";
	want1 := "51f4de5b33f249adf81aeb713a3c20f4fe631446fabdfa58";
	t.assertseq(wpakey->hex(wpakey->prf(jefe, "prefix", b1, 192)),
		want1, "802.11i H.3 PRF-192, second case");

	k2 := array[20] of {* => byte 16raa};
	b2 := array[50] of {* => byte 16rdd};
	t.assertseq(wpakey->hex(wpakey->prf(k2, "prefix", b2, 192)),
		"e1ac546ec4cb636f9976487be5c86be17a0252ca5d8d8df1",
		"802.11i H.3 PRF-192, third case");

	long := wpakey->prf(jefe, "prefix", b1, 512);
	t.asserteq(len long, 64, "PRF-512 is 64 bytes");
	t.assertseq(wpakey->hex(long[0:24]), want1, "PRF-512 extends PRF-192");
}

#
#	RFC 3394 section 4.  Section 4.1 is the case the handshake uses
#	-- a 128-bit KEK -- and the others exercise the longer keys and
#	the multi-block loop.
#
testKeyunwrap(t: ref T)
{
	kek128 := wpakey->unhex("000102030405060708090A0B0C0D0E0F");
	ct41 := wpakey->unhex("1FA68B0A8112B447AEF34BD8FB5A7B829D3E862371D2CFE5");
	t.assertseq(wpakey->hex(wpakey->aesunwrap(kek128, ct41)),
		"00112233445566778899aabbccddeeff", "RFC 3394 4.1");

	kek192 := wpakey->unhex("000102030405060708090A0B0C0D0E0F1011121314151617");
	ct43 := wpakey->unhex("031D33264E15D33268F24EC260743EDCE1C6C7DDEE725A936BA814915C6762D2");
	t.assertseq(wpakey->hex(wpakey->aesunwrap(kek192, ct43)),
		"00112233445566778899aabbccddeeff0001020304050607", "RFC 3394 4.3");

	kek256 := wpakey->unhex("000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F");
	ct46 := wpakey->unhex("28C9F404C4B810F4CBCCB35CFB87F8263F5786E2D80ED326" +
			"CBC7F0E71A99F43BFB988B9B7A02DD21");
	t.assertseq(wpakey->hex(wpakey->aesunwrap(kek256, ct46)),
		"00112233445566778899aabbccddeeff000102030405060708090a0b0c0d0e0f",
		"RFC 3394 4.6");

	# The integrity check is the whole point: a single changed bit
	# must not yield a key.
	bad := array[len ct41] of byte;
	bad[0:] = ct41;
	bad[9] ^= byte 1;
	t.assert(wpakey->aesunwrap(kek128, bad) == nil, "a tampered wrap does not unwrap");

	# Lengths the standard does not allow.
	t.assert(wpakey->aesunwrap(kek128, ct41[0:20]) == nil, "a length that is not a multiple of 8");
	t.assert(wpakey->aesunwrap(kek128, ct41[0:16]) == nil, "too short to be a wrap");
}

#
#	RFC 4493 section 4: AES-CMAC under the AES-128 key of FIPS-197.
#	The four published examples are the four shapes the construction
#	has -- an empty message, one that is exactly a block, one whose
#	last block is partial, and one that is several whole blocks --
#	and between them they exercise both subkeys and the chain.
#
#	This is the primitive behind key descriptor version 3, and it is
#	here because implementing an integrity check that no document can
#	be held against would be worse than refusing the version.
#
Cmackey: con "2b7e151628aed2a6abf7158809cf4f3c";
Cmacm :=
	"6bc1bee22e409f96e93d7e117393172a"+
	"ae2d8a571e03ac9c9eb76fac45af8e51"+
	"30c81c46a35ce411e5fbc1191a0a52ef"+
	"f69f2445df4f9b17ad2b417be66c3710";

testCmac(t: ref T)
{
	k := wpakey->unhex(Cmackey);
	m := wpakey->unhex(Cmacm);

	t.assertseq(wpakey->hex(wpakey->aescmac(k, nil)),
		"bb1d6929e95937287fa37d129b756746", "RFC 4493 example 1, the empty message");
	t.assertseq(wpakey->hex(wpakey->aescmac(k, m[0:16])),
		"070a16b46b4d4144f79bdd9dd04a287c", "RFC 4493 example 2, one whole block");
	t.assertseq(wpakey->hex(wpakey->aescmac(k, m[0:40])),
		"dfa66747de9ae63030ca32611497c827", "RFC 4493 example 3, a partial last block");
	t.assertseq(wpakey->hex(wpakey->aescmac(k, m[0:64])),
		"51f0bebf7e3b9d92fc49741779363cfe", "RFC 4493 example 4, four whole blocks");

	# A zero-length array is the same message as nil.
	t.assertseq(wpakey->hex(wpakey->aescmac(k, array[0] of byte)),
		"bb1d6929e95937287fa37d129b756746", "an empty array is the empty message");

	#
	# The last block is where the two subkeys diverge, so a message
	# that fills its block and the same message with one more byte
	# must not agree by accident.
	#
	t.assertsne(wpakey->hex(wpakey->aescmac(k, m[0:16])),
		wpakey->hex(wpakey->aescmac(k, m[0:17])),
		"padding changes the subkey and so the result");

	# One flipped bit anywhere changes it.
	bad := array[64] of byte;
	bad[0:] = m[0:64];
	bad[33] ^= byte 1;
	t.assertsne(wpakey->hex(wpakey->aescmac(k, bad)),
		"51f0bebf7e3b9d92fc49741779363cfe", "a flipped bit changes the MAC");

	# A key length AES does not have.
	t.assert(wpakey->aescmac(k[0:15], m[0:16]) == nil, "a 15-byte key is refused");
}

#
#	mic() dispatches on the key descriptor version, and getting that
#	wrong is silent: a MIC computed with the wrong algorithm simply
#	never matches, which looks exactly like a wrong passphrase.
#
testMicversions(t: ref T)
{
	kck := wpakey->unhex(Cmackey);
	m := wpakey->unhex(Cmacm);

	v1 := wpakey->mic(1, kck, m);
	v2 := wpakey->mic(2, kck, m);
	v3 := wpakey->mic(3, kck, m);

	t.asserteq(len v1, 16, "version 1 fills the MIC field");
	t.asserteq(len v2, 16, "version 2 fills the MIC field");
	t.asserteq(len v3, 16, "version 3 fills the MIC field");

	#
	# Version 3 is AES-CMAC and nothing else: pinned to the published
	# vector, not merely to whatever this module computes.
	#
	t.assertseq(wpakey->hex(v3), "51f0bebf7e3b9d92fc49741779363cfe",
		"version 3 is the RFC 4493 CMAC of the frame");

	#
	# And again over a message that does not fill its last block,
	# because that is the other subkey.  A 64-byte message takes K1
	# and a 40-byte one takes K2, and under this key only K2 picks up
	# the field polynomial -- so a fault in that step is invisible to
	# the line above and visible here.  Real EAPOL frames are not a
	# whole number of blocks, so this is the path that matters.
	#
	t.assertseq(wpakey->hex(wpakey->mic(3, kck, m[0:40])),
		"dfa66747de9ae63030ca32611497c827",
		"version 3 over a partial last block");

	t.assertsne(wpakey->hex(v1), wpakey->hex(v2), "versions 1 and 2 differ");
	t.assertsne(wpakey->hex(v2), wpakey->hex(v3), "versions 2 and 3 differ");

	#
	# Everything else is a version this module was never told about,
	# and nil is what makes recv refuse the frame.
	#
	t.assert(wpakey->mic(0, kck, m) == nil, "version 0 has no algorithm");
	t.assert(wpakey->mic(4, kck, m) == nil, "version 4 has no algorithm");
	t.assert(wpakey->mic(7, kck, m) == nil, "version 7 has no algorithm");

	#
	# And a refusal has to name what was asked for.  The old message
	# called every version it did not implement TKIP, which is right
	# for 1 and wrong for 3.
	#
	t.assertseq(wpakey->micname(1), "HMAC-MD5, for WPA1 with TKIP", "version 1 named");
	t.assertseq(wpakey->micname(2), "HMAC-SHA1, for WPA2 with CCMP", "version 2 named");
	t.assertseq(wpakey->micname(3),
		"AES-128-CMAC, for WPA2 with CCMP and protected management frames",
		"version 3 named");
	t.assertsne(wpakey->micname(5), wpakey->micname(1),
		"an undefined version is not called TKIP");
}

#
#	The synthetic handshake.  passphrase "InfernodeTest" on network
#	"infernode", station 02:00:00:00:00:01, access point
#	02:00:00:00:00:02, with fixed nonces.
#
Msg1 :=
	"020000000001020000000002888e0203005f02008a0010000000000000000120212223242526"+
	"2728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f00000000000000000000000000"+
	"00000000000000000000000000000000000000000000000000000000000000000000000000";
Msg2 :=
	"020000000002020000000001888e0203007502010a0010000000000000000180818283848586"+
	"8788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f00000000000000000000000000"+
	"0000000000000000000000000000000000000085fb4de8038d20a744bca597551d770a001630"+
	"140100000fac040100000fac040100000fac020000";
Msg3 :=
	"020000000001020000000002888e020300970213ca0010000000000000000220212223242526"+
	"2728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f00000000000000000000000000"+
	"000000010203040506000000000000000000008f90b88110986fc0357a7686d6e3aad4003815"+
	"84c6e1725d2943eab0c6077a528244284b033e019beca104e441716c3b207839cc93e00b766f"+
	"442636fc7e723153ca1f730f4f2140e99b";
Msg4 :=
	"020000000002020000000001888e0203005f02030a0010000000000000000200000000000000"+
	"0000000000000000000000000000000000000000000000000000000000000000000000000000"+
	"000000000000000000000000000000000000004cf74b8ef267f8f7bcecc40bc0e2b2390000";
Rekey :=
	"020000000001020000000002888e0203007f0213820010000000000000000300000000000000"+
	"0000000000000000000000000000000000000000000000000000000000000000000000000000"+
	"0000000700000000000000000000000000000071b7b94aefaae06922b0c8d94a78ac440020db"+
	"35abcf16ffd8e8e62f80883c8ca72866c8300d8c1c174d86b2011c4ce17e4b";
Rekeyack :=
	"020000000002020000000001888e0203005f0203020010000000000000000300000000000000"+
	"0000000000000000000000000000000000000000000000000000000000000000000000000000"+
	"000000000000000000000000000000000000001b36e9233c2883217e3508d7e06769850000";
Pmk := "8dcf4ea4ad31ab2a87dff1d94f157c0eb0a5a552370bf4256ac30e1e030e7217";
Snonce :=
	"808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f";
Tk := "6e223a19d7abf858e281bd5621c13569";
Gtk1 := "000102030405060708090a0b0c0d0e0f";
Gtk2 := "101112131415161718191a1b1c1d1e1f";

testHandshake(t: ref T)
{
	pmk := wpakey->psk("InfernodeTest", "infernode");
	t.assertseq(wpakey->hex(pmk), Pmk, "the master key of the synthetic network");

	smac := wpakey->unhex("020000000001");
	snonce := wpakey->unhex(Snonce);
	supp := Supp.mk(pmk, smac, wpakey->rsnie());

	# Message 1 in, message 2 out.
	(a1, e1) := supp.recv(wpakey->unhex(Msg1), snonce);
	t.assertnil(e1, "message 1 is accepted");
	if(len a1 != 1){
		t.fatal(sys->sprint("message 1 produced %d actions, want 1", len a1));
		return;
	}
	act := hd a1;
	t.asserteq(act.kind, Wpakey->Asend, "message 1 is answered with a frame");
	t.assertseq(wpakey->hex(act.frame), Msg2, "message 2");

	# Message 3 in: the receive key, message 4, a pause, the transmit
	# key, and the group key -- in that order, because message 4 must
	# leave before the transmit key changes.
	(a3, e3) := supp.recv(wpakey->unhex(Msg3), snonce);
	t.assertnil(e3, "message 3 is accepted");
	if(len a3 != 5){
		t.fatal(sys->sprint("message 3 produced %d actions, want 5", len a3));
		return;
	}
	acts := a3;
	act = hd acts; acts = tl acts;
	t.asserteq(act.kind, Wpakey->Actl, "the pairwise receive key is a ctl write");
	t.assertseq(act.text, "rxkey 020000000002 ccmp:" + Tk + "@0", "rxkey");
	act = hd acts; acts = tl acts;
	t.asserteq(act.kind, Wpakey->Asend, "message 4 is a frame");
	t.assertseq(wpakey->hex(act.frame), Msg4, "message 4");
	act = hd acts; acts = tl acts;
	t.asserteq(act.kind, Wpakey->Adelay, "the transmit key waits");
	act = hd acts; acts = tl acts;
	t.asserteq(act.kind, Wpakey->Actl, "the pairwise transmit key is a ctl write");
	t.assertseq(act.text, "txkey 020000000002 ccmp:" + Tk + "@0", "txkey");
	act = hd acts;
	t.asserteq(act.kind, Wpakey->Actl, "the group key is a ctl write");
	t.assertseq(act.text, "rxkey1 020000000002 ccmp:" + Gtk1 + "@60504030201",
		"the group key and its sequence counter");

	# The same frame again is a replay: the counter has not advanced,
	# so nothing may happen.
	(a3b, e3b) := supp.recv(wpakey->unhex(Msg3), snonce);
	t.asserteq(len a3b, 0, "a replayed message 3 does nothing");
	t.assertnotnil(e3b, "and says why");

	# A group rekey with one bit of its MIC changed.
	bad := wpakey->unhex(Rekey);
	bad[18+77] ^= byte 1;
	(ab, eb) := supp.recv(bad, snonce);
	t.asserteq(len ab, 0, "a bad MIC produces no actions");
	t.assertseq(eb, "bad MIC", "and is named");

	# The real one.
	(a5, e5) := supp.recv(wpakey->unhex(Rekey), snonce);
	t.assertnil(e5, "a group rekey is accepted");
	if(len a5 != 2){
		t.fatal(sys->sprint("the rekey produced %d actions, want 2", len a5));
		return;
	}
	acts = a5;
	act = hd acts; acts = tl acts;
	t.asserteq(act.kind, Wpakey->Asend, "the rekey is acknowledged");
	t.assertseq(wpakey->hex(act.frame), Rekeyack, "the acknowledgement");
	act = hd acts;
	t.assertseq(act.text, "rxkey2 020000000002 ccmp:" + Gtk2 + "@7", "the new group key");
}

#
#	The same handshake at key descriptor version 3, whose integrity
#	check is AES-128-CMAC rather than HMAC-SHA1 (IEEE 802.11-2016
#	12.7.2).  An access point that negotiates protected management
#	frames asks for this one, and the supplicant used to refuse it
#	with a message calling it TKIP.
#
#	The EAPOL protocol version is 3 as well, because an access point
#	new enough to ask for the AES-CMAC descriptor stamps 802.1X-2010
#	in the header; refusing that would make the descriptor
#	unreachable in the case it exists for.
#
#	The key schedule is the same, so the master key and the temporal
#	key are the same constants as the version 2 handshake above --
#	which is the check that only the integrity algorithm changed.
#
V3msg1 :=
	"020000000001020000000002888e0303005f0200cb0010000000000000000120212223242526"+
	"2728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f00000000000000000000000000"+
	"00000000000000000000000000000000000000000000000000000000000000000000000000";
V3msg2 :=
	"020000000002020000000001888e0303007502010b0010000000000000000180818283848586"+
	"8788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f00000000000000000000000000"+
	"00000000000000000000000000000000000000e6ea457c5ec305ef3b76505691708ccd001630"+
	"140100000fac040100000fac040100000fac020000";
V3msg3 :=
	"020000000001020000000002888e0303007f0213cb0010000000000000000220212223242526"+
	"2728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f00000000000000000000000000"+
	"00000001020304050600000000000000000000f60361dbac386a2119940ddb7b42d7140020fe"+
	"94e760aafc989cea36ec488d3ffdc0b0c689972b1251a943f17091956d7470";
V3msg4 :=
	"020000000002020000000001888e0303005f02030b0010000000000000000200000000000000"+
	"0000000000000000000000000000000000000000000000000000000000000000000000000000"+
	"00000000000000000000000000000000000000d4c963c24fbb478582d5c74878c26fcb0000";

testHandshakeV3(t: ref T)
{
	pmk := wpakey->psk("InfernodeTest", "infernode");
	t.assertseq(wpakey->hex(pmk), Pmk, "the master key does not depend on the MIC algorithm");

	smac := wpakey->unhex("020000000001");
	snonce := wpakey->unhex(Snonce);
	supp := Supp.mk(pmk, smac, wpakey->rsnie());

	(a1, e1) := supp.recv(wpakey->unhex(V3msg1), snonce);
	t.assertnil(e1, "a version 3 message 1 is accepted");
	if(len a1 != 1){
		t.fatal(sys->sprint("message 1 produced %d actions, want 1", len a1));
		return;
	}
	act := hd a1;
	t.asserteq(act.kind, Wpakey->Asend, "message 1 is answered with a frame");
	#
	# Message 2 is where the new code is proved: its MIC is a CMAC
	# this module computed, and these bytes came from an independent
	# implementation of RFC 4493 and of the key schedule.
	#
	t.assertseq(wpakey->hex(act.frame), V3msg2, "message 2, with an AES-CMAC MIC");

	(a3, e3) := supp.recv(wpakey->unhex(V3msg3), snonce);
	t.assertnil(e3, "a version 3 message 3 verifies");
	if(len a3 != 5){
		t.fatal(sys->sprint("message 3 produced %d actions, want 5", len a3));
		return;
	}
	acts := a3;
	act = hd acts; acts = tl acts;
	t.assertseq(act.text, "rxkey 020000000002 ccmp:" + Tk + "@0",
		"the same temporal key as version 2");
	act = hd acts; acts = tl acts;
	t.assertseq(wpakey->hex(act.frame), V3msg4, "message 4, with an AES-CMAC MIC");
	acts = tl acts;			# the pause
	act = hd acts; acts = tl acts;
	t.assertseq(act.text, "txkey 020000000002 ccmp:" + Tk + "@0", "txkey");
	act = hd acts;
	t.assertseq(act.text, "rxkey1 020000000002 ccmp:" + Gtk1 + "@60504030201",
		"the group key unwrapped with the same key encryption key");

	#
	# And the check is real: one bit of the CMAC changed must not
	# verify.  Without this the test would pass against a supplicant
	# that computed no MIC at all.
	#
	# This handshake cannot replace the vectors above, and here is
	# why: CMAC only touches the field polynomial when a subkey
	# doubling carries, and under this network's key confirmation key
	# neither doubling does.  Breaking that step deliberately leaves
	# every assertion in this function passing and fails the RFC 4493
	# cases -- which is the whole argument for pinning a primitive to
	# a document rather than to a scenario.
	#
	supp2 := Supp.mk(pmk, smac, wpakey->rsnie());
	supp2.recv(wpakey->unhex(V3msg1), snonce);
	bad := wpakey->unhex(V3msg3);
	bad[18+77] ^= byte 1;
	(ab, eb) := supp2.recv(bad, snonce);
	t.asserteq(len ab, 0, "a bad CMAC produces no actions");
	t.assertseq(eb, "bad MIC", "and is named");
}

#
#	A key descriptor version this supplicant does not implement must
#	be refused by name.  The old message called every one of them
#	TKIP, which was true of version 1 and false of version 3.
#
testUnknownversion(t: ref T)
{
	pmk := wpakey->psk("InfernodeTest", "infernode");
	smac := wpakey->unhex("020000000001");
	snonce := wpakey->unhex(Snonce);
	supp := Supp.mk(pmk, smac, wpakey->rsnie());

	#
	# Version 1 really is TKIP, and saying so is right.  The low
	# three bits of the key information field are the version.
	#
	f := wpakey->unhex(Msg1);
	f[18+2] = byte ((int f[18+2] & 16rF8) | 1);
	(a, e) := supp.recv(f, snonce);
	t.asserteq(len a, 0, "a version 1 frame produces no actions");
	t.assertnotnil(e, "and says why");
	t.assert(has(e, "version 1"), "the refusal names the version asked for");
	t.assert(has(e, "TKIP"), "and version 1 is TKIP");

	#
	# Version 5 is not defined by the standard at all, and must not
	# be described as anything in particular.
	#
	f = wpakey->unhex(Msg1);
	f[18+2] = byte ((int f[18+2] & 16rF8) | 5);
	(a2, e2) := supp.recv(f, snonce);
	t.asserteq(len a2, 0, "a version 5 frame produces no actions");
	t.assert(has(e2, "version 5"), "the refusal names the version asked for");
	t.assert(!has(e2, "TKIP"), "and does not call an undefined version TKIP");
	t.assert(has(e2, "does 2 and 3"), "and says what is implemented");

	# Versions 2 and 3 are not refused.
	f = wpakey->unhex(Msg1);
	(a3, e3) := supp.recv(f, snonce);
	t.asserteq(len a3, 1, "version 2 is implemented");
	t.assertnil(e3, "and not refused");
}

has(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

#
#	Frames that are not this station's business, and frames that are
#	malformed, must be dropped without a word and without state.
#
testIgnored(t: ref T)
{
	pmk := wpakey->psk("InfernodeTest", "infernode");
	smac := wpakey->unhex("020000000001");
	snonce := wpakey->unhex(Snonce);
	supp := Supp.mk(pmk, smac, wpakey->rsnie());

	f := wpakey->unhex(Msg1);

	other := array[len f] of byte;
	other[0:] = f;
	other[0] = byte 16r06;			# addressed to someone else
	(a, e) := supp.recv(other, snonce);
	t.asserteq(len a, 0, "a frame for another station is dropped");
	t.assertnil(e, "silently");

	notEapol := array[len f] of byte;
	notEapol[0:] = f;
	notEapol[12] = byte 16r08;		# IPv4, not EAPOL
	notEapol[13] = byte 16r00;
	(a, e) = supp.recv(notEapol, snonce);
	t.asserteq(len a, 0, "a frame of another protocol is dropped");
	t.assertnil(e, "silently too");

	(a, e) = supp.recv(f[0:20], snonce);
	t.asserteq(len a, 0, "a truncated frame is dropped");
	t.assertnotnil(e, "with a diagnostic");

	# A MIC-bearing frame before any message 1: there is no key to
	# check it with, so it cannot be believed.
	(a, e) = supp.recv(wpakey->unhex(Msg3), snonce);
	t.asserteq(len a, 0, "message 3 without message 1 is dropped");
	t.assertnil(e, "and is not an error, only someone else's handshake");
}

#
#	What the access point's side of the synthetic handshake needs in
#	order to say something the constants above do not: the same frame
#	with another replay counter, or other key data, under a MIC that
#	is right.
#
remic(kck, frame: array of byte, counter: big): array of byte
{
	f := array[len frame] of byte;
	f[0:] = frame;
	kd := 18;
	for(i := 7; i >= 0; i--){
		f[kd+5+i] = byte counter;
		counter >>= 8;
	}
	n := (int f[16] << 8) | int f[17];
	for(i = 0; i < 16; i++)
		f[kd+77+i] = byte 0;
	m := wpakey->mic(int f[kd+2] & 7, kck, f[14:18+n]);
	f[kd+77:] = m;
	return f;
}

# RFC 3394, the direction the access point uses
aeswrap(kek, data: array of byte): array of byte
{
	kr := load Keyring Keyring->PATH;
	n := len data/8;
	a := array[8] of {* => byte 16rA6};
	r := array[len data] of byte;
	r[0:] = data;
	b := array[16] of byte;
	for(j := 0; j <= 5; j++)
		for(i := 1; i <= n; i++){
			b[0:] = a;
			b[8:] = r[(i-1)*8:i*8];
			st := kr->aessetup(kek, nil);
			kr->aescbc(st, b, 16, Keyring->Encrypt);
			t := j*n + i;
			a[0:] = b[0:8];
			a[7] ^= byte t;
			a[6] ^= byte (t >> 8);
			r[(i-1)*8:] = b[8:16];
		}
	out := array[8 + len data] of byte;
	out[0:] = a;
	out[8:] = r;
	return out;
}

# a group rekey carrying this key under this index, from the Rekey frame
rekeywith(ptk: array of byte, kid: int, gtk: array of byte, counter: big): array of byte
{
	kde := array[8 + len gtk] of byte;
	kde[0:] = wpakey->unhex("dd00000fac010000");
	kde[1] = byte (6 + len gtk);
	kde[6] = byte kid;
	kde[8:] = gtk;
	plain := array[(len kde + 8) / 8 * 8] of {* => byte 0};
	plain[0:] = kde;
	if(len plain > len kde)
		plain[len kde] = byte 16rdd;
	data := aeswrap(ptk[16:32], plain);
	base := wpakey->unhex(Rekey);
	f := array[18 + 95 + len data] of byte;
	f[0:] = base[0:18+95];
	f[18+95:] = data;
	f[16] = byte ((95 + len data) >> 8);
	f[17] = byte (95 + len data);
	f[18+93] = byte (len data >> 8);
	f[18+94] = byte len data;
	return remic(ptk[0:16], f, counter);
}

keyed(t: ref T): ref Supp
{
	supp := Supp.mk(wpakey->unhex(Pmk), wpakey->unhex("020000000001"), wpakey->rsnie());
	snonce := wpakey->unhex(Snonce);
	supp.recv(wpakey->unhex(Msg1), snonce);
	(a3, e3) := supp.recv(wpakey->unhex(Msg3), snonce);
	if(e3 != nil || len a3 != 5)
		t.fatal(sys->sprint("the synthetic handshake did not complete: %d actions, %s", len a3, e3));
	return supp;
}

nctl(acts: list of ref Action): int
{
	n := 0;
	for(; acts != nil; acts = tl acts)
		if((hd acts).kind == Wpakey->Actl)
			n++;
	return n;
}

testForgedMessage1(t: ref T)
{
	smac := wpakey->unhex("020000000001");
	snonce := wpakey->unhex(Snonce);
	other := array[32] of {* => byte 16r5a};
	supp := Supp.mk(wpakey->unhex(Pmk), smac, wpakey->rsnie());

	# the real message 1; then one from anybody, with a nonce of its own
	# and every flag it can set; then the real message 3
	(a1, nil) := supp.recv(wpakey->unhex(Msg1), snonce);
	t.asserteq(len a1, 1, "message 1 is answered");
	forged := wpakey->unhex(Msg1);
	for(i := 0; i < 32; i++)
		forged[18+13+i] = byte 16ree;
	forged[19] = byte 16r1e;	# Fenc, Freq, Ferr, Fsec
	(af, ef) := supp.recv(forged, other);
	t.assertnil(ef, "a second message 1 is no error");
	t.asserteq(len af, 1, "and is answered");
	if(af != nil){
		r := (hd af).frame;
		t.asserteq((int r[19] << 8) | int r[20], 16r010a,
			"with our key information, not a copy of its own");
		t.assertseq(wpakey->hex(r[18+13:18+45]), Snonce, "and the nonce the handshake began with");
	}
	(a3, e3) := supp.recv(wpakey->unhex(Msg3), other);
	t.assertnil(e3, "the real message 3 is still accepted");
	t.asserteq(len a3, 5, "and the keys go in");
	if(len a3 == 5)
		t.assertseq((hd a3).text, "rxkey 020000000002 ccmp:" + Tk + "@0", "the key the access point has");

	# with the keys in, a message 1 from anybody changes nothing in use
	forged[6+5] = byte 16r66;	# from another address
	supp.recv(forged, other);
	t.assertseq(wpakey->eaddr(supp.amac), "020000000002", "the access point is still the access point");
	(a5, e5) := supp.recv(wpakey->unhex(Rekey), other);
	t.assertnil(e5, "and its group rekey is still accepted");
	t.asserteq(len a5, 2, "acknowledged and installed");
}

testRetransmissions(t: ref T)
{
	supp := keyed(t);
	kck := supp.ptk[0:16];
	snonce := wpakey->unhex(Snonce);

	# message 3 again with the next counter: our message 4 was lost
	(a, e) := supp.recv(remic(kck, wpakey->unhex(Msg3), big 3), snonce);
	t.assertnil(e, "a retransmitted message 3 is no error");
	t.asserteq(len a, 1, "it is answered");
	t.asserteq(nctl(a), 0, "and no key is installed again");
	if(len a == 1){
		t.asserteq((hd a).kind, Wpakey->Asend, "the answer is a frame");
		want := remic(kck, wpakey->unhex(Msg4), big 3);
		t.assertseq(wpakey->hex((hd a).frame), wpakey->hex(want), "message 4, for that counter");
	}

	# a group rekey, and the same one again as the access point sends it
	# when it missed the acknowledgement
	(a, e) = supp.recv(remic(kck, wpakey->unhex(Rekey), big 4), snonce);
	t.assertnil(e, "a group rekey is accepted");
	t.asserteq(nctl(a), 1, "and its key installed");
	(a, e) = supp.recv(remic(kck, wpakey->unhex(Rekey), big 5), snonce);
	t.assertnil(e, "the same rekey with the next counter is accepted");
	t.asserteq(len a, 1, "and acknowledged");
	t.asserteq(nctl(a), 0, "but the key that is in is not put in again");

	# the counter is unsigned
	(a, e) = supp.recv(rekeywith(supp.ptk, 1, wpakey->unhex(Gtk1), big 1 << 63 | big 1), snonce);
	t.assertnil(e, "a replay counter with its top bit set is after one without");
	t.asserteq(nctl(a), 1, "and a new key under it is installed");
	(a, e) = supp.recv(remic(kck, wpakey->unhex(Rekey), big 6), snonce);
	t.assertnotnil(e, "and a small one after it is stale");
}

testGroupKeyShape(t: ref T)
{
	supp := keyed(t);
	snonce := wpakey->unhex(Snonce);
	# the helper makes what the supplicant takes
	k16 := wpakey->unhex("202122232425262728292a2b2c2d2e2f");
	(a, e) := supp.recv(rekeywith(supp.ptk, 2, k16, big 3), snonce);
	t.assertnil(e, "a rekey made here is accepted");
	t.asserteq(nctl(a), 1, "and its key installed");
	# a key of another cipher's length is not cut down to CCMP's
	k32 := array[32] of {* => byte 16r77};
	(a, e) = supp.recv(rekeywith(supp.ptk, 1, k32, big 4), snonce);
	t.assertnil(e, "a rekey with a 32-byte key is acknowledged");
	t.asserteq(len a, 1, "by its answer");
	t.asserteq(nctl(a), 0, "and half of it is not installed as a CCMP key");
}

# A WPA/WPA2 mixed-mode network keys its group traffic with TKIP: the
# element offered names that group cipher, and the group key is put in
# as TKIP's 32 bytes, whole (the temporal key and both Michael keys, as
# sent), not cut down to CCMP's 16. The element is otherwise the same.
testGroupKeyTkip(t: ref T)
{
	c := wpakey->rsnie();
	k := wpakey->rsniegroup("tkip");
	t.asserteq(len k, len c, "the TKIP-group element is the CCMP one's length");
	t.asserteq(int k[7], 2, "its group cipher is 00-0F-AC-02, TKIP");
	k[7] = c[7];
	t.assertseq(wpakey->hex(k), wpakey->hex(c), "and nothing else differs");
	t.assertseq(wpakey->hex(wpakey->rsniegroup("ccmp")), wpakey->hex(c), "ccmp is rsnie()'s");
	t.assert(wpakey->rsniegroup("wep104") == nil, "a cipher not implemented is nil");

	supp := keyed(t);
	supp.rsne = wpakey->rsniegroup("tkip");
	snonce := wpakey->unhex(Snonce);
	k32 := array[32] of byte;
	for(i := 0; i < 32; i++)
		k32[i] = byte (16r40 + i);
	(a, e) := supp.recv(rekeywith(supp.ptk, 1, k32, big 5), snonce);
	t.assertnil(e, "a TKIP group rekey is accepted");
	t.asserteq(nctl(a), 1, "and its key installed");
	ctl := "";
	for(; a != nil; a = tl a)
		if((hd a).kind == Wpakey->Actl)
			ctl = (hd a).text;
	t.assert(len ctl > 6 && ctl[0:6] == "rxkey1", "in group slot 1: " + ctl);
	want := "tkip:" + wpakey->hex(k32) + "@";
	found := 0;
	for(i = 0; i + len want <= len ctl; i++)
		if(ctl[i:i+len want] == want)
			found = 1;
	t.assert(found, "as tkip, all 32 bytes in the order sent: " + ctl);
	k16 := wpakey->unhex("202122232425262728292a2b2c2d2e2f");
	(a, e) = supp.recv(rekeywith(supp.ptk, 2, k16, big 6), snonce);
	t.assertnil(e, "a 16-byte key under a TKIP group is acknowledged");
	t.asserteq(nctl(a), 0, "and not installed: it is not a TKIP key");
}

# A second association's handshake, as a re-join this supplicant did
# not make itself brings (init's watcher after the access point went,
# the radio re-associating): a new SNonce, so a new pairwise key, and
# the same group key, as a phone's hotspot gives it. The radio forgot
# every key with the old association, so all three go in again -- the
# group key too, though it is the one installed before. Skipped, the
# board heard no broadcast after the re-join: no ARP, no DHCP offer.
testRejoinSameGtk(t: ref T)
{
	supp := keyed(t);
	ptk1 := supp.ptk;
	pmk := wpakey->unhex(Pmk);
	smac := wpakey->unhex("020000000001");
	amac := wpakey->unhex("020000000002");
	snonce2 := array[32] of {* => byte 16r33};
	m1 := withcounter(wpakey->unhex(Msg1), big 10);
	(a1, e1) := supp.recv(m1, snonce2);
	t.assertnil(e1, "the new association's message 1 is accepted");
	t.asserteq(len a1, 1, "and answered");
	kd := 18;
	anonce := m1[kd+13:kd+45];
	ptk2 := wpakey->ptk(pmk, smac, amac, snonce2, anonce);
	t.assert(wpakey->hex(ptk2) != wpakey->hex(ptk1), "a new SNonce makes a new pairwise key");
	(a3, e3) := supp.recv(msg3under(ptk1, ptk2, big 11), snonce2);
	t.assertnil(e3, "its message 3 is accepted");
	t.asserteq(nctl(a3), 3, "the receive, transmit and group keys all go in");
	gk := "";
	for(a := a3; a != nil; a = tl a)
		if((hd a).kind == Wpakey->Actl && len (hd a).text > 6 && (hd a).text[0:6] == "rxkey1")
			gk = (hd a).text;
	t.assert(has(gk, "ccmp:" + Gtk1 + "@"), "the same group key, again: " + gk);
}

# A re-association the radio made by itself, as an iPhone's hotspot
# brought one: the access point started its counter again at 1 where the
# last handshake had ended higher, and no closed queue told the
# supplicant. The new association's message 3 is the new pairwise key's
# and its counter starts again: refused as stale, the board waited out
# the access point's retransmissions. An old message 3 sent again after
# it is still refused, and so is a rekey at a counter the new
# association has passed.
testRejoinCounterRestarts(t: ref T)
{
	supp := keyed(t);
	ptk1 := supp.ptk;
	kck := ptk1[0:16];
	snonce := wpakey->unhex(Snonce);
	(nil, er) := supp.recv(remic(kck, wpakey->unhex(Rekey), big 4), snonce);
	t.assertnil(er, "the first association's counter reaches 4");
	pmk := wpakey->unhex(Pmk);
	smac := wpakey->unhex("020000000001");
	amac := wpakey->unhex("020000000002");
	snonce2 := array[32] of {* => byte 16r44};
	m1 := withcounter(wpakey->unhex(Msg1), big 1);
	(a1, e1) := supp.recv(m1, snonce2);
	t.assertnil(e1, "the new association's message 1, at counter 1, is answered");
	t.asserteq(len a1, 1, "with message 2");
	ptk2 := wpakey->ptk(pmk, smac, amac, snonce2, m1[18+13:18+45]);
	(a3, e3) := supp.recv(msg3under(ptk1, ptk2, big 2), snonce2);
	t.assertnil(e3, "its message 3, at counter 2, is not stale");
	t.asserteq(nctl(a3), 3, "and the receive, transmit and group keys go in");
	(nil, eo) := supp.recv(wpakey->unhex(Msg3), snonce);
	t.assertnotnil(eo, "the old association's message 3 again is refused");
	(nil, es) := supp.recv(remic(ptk2[0:16], wpakey->unhex(Rekey), big 2), snonce2);
	t.assertnotnil(es, "a rekey at the new association's last counter is stale");
	(ar, ek) := supp.recv(rekeywith(ptk2, 2, wpakey->unhex("202122232425262728292a2b2c2d2e2f"), big 3), snonce2);
	t.assertnil(ek, "one past it is accepted");
	t.asserteq(len ar, 2, "acknowledged and installed");
}

# a frame with this replay counter and nothing else changed (message 1
# has no MIC to make again)
withcounter(frame: array of byte, counter: big): array of byte
{
	f := array[len frame] of byte;
	f[0:] = frame;
	for(i := 7; i >= 0; i--){
		f[18+5+i] = byte counter;
		counter >>= 8;
	}
	return f;
}

# Msg3 as another association's: its key data unwrapped with the key it
# was wrapped under and wrapped again under the new one, its MIC the new
# KCK's, under this counter
msg3under(oldptk, newptk: array of byte, counter: big): array of byte
{
	f := wpakey->unhex(Msg3);
	n := (int f[18+93] << 8) | int f[18+94];
	plain := wpakey->aesunwrap(oldptk[16:32], f[18+95:18+95+n]);
	data := aeswrap(newptk[16:32], plain);
	g := array[18 + 95 + len data] of byte;
	g[0:] = f[0:18+95];
	g[18+95:] = data;
	g[16] = byte ((95 + len data) >> 8);
	g[17] = byte (95 + len data);
	g[18+93] = byte (len data >> 8);
	g[18+94] = byte len data;
	return remic(newptk[0:16], g, counter);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	wpakey = load Wpakey Wpakey->PATH;
	if(wpakey == nil){
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Wpakey->PATH);
		raise "fail:cannot load wpakey";
	}
	wpakey->init();

	run("Pbkdf2", testPbkdf2);
	run("Psk", testPsk);
	run("Pmkfor", testPmkfor);
	run("Prf", testPrf);
	run("Keyunwrap", testKeyunwrap);
	run("Cmac", testCmac);
	run("Micversions", testMicversions);
	run("Handshake", testHandshake);
	run("HandshakeV3", testHandshakeV3);
	run("Unknownversion", testUnknownversion);
	run("Ignored", testIgnored);
	run("ForgedMessage1", testForgedMessage1);
	run("Retransmissions", testRetransmissions);
	run("GroupKeyShape", testGroupKeyShape);
	run("GroupKeyTkip", testGroupKeyTkip);
	run("RejoinSameGtk", testRejoinSameGtk);
	run("RejoinCounterRestarts", testRejoinCounterRestarts);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
