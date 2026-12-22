BEGIN { s = "aaa"; n = gsub(/a/, "[&]", s); print n, s; t = "abc"; gsub(//, "-", t); print t; u = "a.b"; gsub(".", "x", u); print u; v = "foo"; gsub(/o/, "\\&", v); print v }
