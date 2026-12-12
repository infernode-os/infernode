BEGIN { a[1] = "x"; print a["1"]; a[0.1 + 0.2] = 1; b[01] = "y"; print b["1"]; for (k in a) n++; print n }
