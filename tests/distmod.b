implement Distmod;

# As shipped.  tests/host/distboot_test.sh gives each of its releases one
# that answers with the release's number.

include "distmod.m";

version(): int
{
	return 0;
}
