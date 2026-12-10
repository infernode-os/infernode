BEGIN { a[9] = 1; n = split("x y", a); print n, (9 in a) }
