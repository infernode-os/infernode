# printf past 17 significant digits gives the exact value, as C does;
# '#' keeps the point after rounding; %c truncates
BEGIN {
	printf "%.30g\n%.25e\n%.40f\n%.30G\n", 1e300, 1/3, 0.1, 2^70
	printf "%.0f %.0f %.0f %.3f %.20f\n", 0.5, 1.5, 2.5, 0.0005, 1e-30
	printf "%.18f\n%.40g\n", 123456789.123, 1.7976931348623157e308
	printf "%#.0G|%#.0f|%#.0e|%#.1g|%#.3g\n", 1e6, 0, 5, 3, 1
	printf "%c%c\n", 65.7, 66.2
	print 9007199254740992 - 2147483649, 2^52 + 1, -(2^52 + 3)
	printf "%d %d %x\n", 4503599627370497, -4503599627370497, 4503599627370497
}
