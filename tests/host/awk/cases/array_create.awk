BEGIN { a[1]; a[2]; a[3]; n = 0; for (k in a) n++; print n, (2 in a), (4 in a), length(a) }
