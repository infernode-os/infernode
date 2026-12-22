BEGIN { for (i = 0; i < 10; i++) { if (i == 2) continue; if (i == 5) break; printf "%d ", i }; print ""; do { j++ } while (j < 3); print j; while (k < 2) k++; print k }
