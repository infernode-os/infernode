BEGIN { print ARGC; for (i = 0; i < ARGC; i++) if (i > 0) print i, ARGV[i] }
