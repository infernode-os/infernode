implement Twofa;
# a security key for settings_strict_test.sh: there while /tmp/key is, with the PIN 1234
include "sys.m";
	sys: Sys;
include "keyring.m";
	kr: Keyring;
include "twofa.m";

init() { sys = load Sys Sys->PATH; kr = load Keyring Keyring->PATH; }
mount(): string { return nil; }
available(): int { return sys->stat("/tmp/key").t0 >= 0; }
enroll(nil: string): (string, string) { return ("c0ffee", nil); }
derive(cred: string, salt: array of byte, pin: string): (array of byte, string)
{
	if(!available())
		return (nil, "no security key");
	if(pin != "1234")
		return (nil, "wrong PIN");
	d := array[Keyring->SHA256dlen] of byte;
	c := array of byte cred;
	kr->sha256(salt, len salt, d, kr->sha256(c, len c, nil, nil));
	return (d, nil);
}
enrollin(nil, pin: string): (string, string) { return enroll(pin); }
derivein(nil, cred: string, salt: array of byte, pin: string): (array of byte, string) { return derive(cred, salt, pin); }
