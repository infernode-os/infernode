BEGIN { "echo zz" | getline v; print v; "echo a b" | getline; print $2, NF }
