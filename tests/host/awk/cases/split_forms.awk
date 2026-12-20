BEGIN { n = split("a1b22c", x, /[0-9]+/); print n, x[1], x[3]; n = split("  a  b  ", y); print n, y[1], y[2]; n = split("a:b::c", z, ":"); print n, z[3]; n = split("", e); print n, length(e) }
