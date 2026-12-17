BEGIN { s = "aaa"; gsub(/^a/, "x", s); print s; t = "abab"; gsub(/b$/, "y", t); print t }
