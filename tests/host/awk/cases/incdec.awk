BEGIN { x = 5; print x++, x, ++x, x--, --x; a["k"]++; print a["k"]; $0 = "3"; $1++; print $1 }
