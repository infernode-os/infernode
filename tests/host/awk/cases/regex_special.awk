BEGIN { print ("a+b" ~ /a\+b/), ("a/b" ~ /a\/b/), ("ab" ~ /^(a|x)b$/), ("" ~ /^$/), ("aaa" ~ /^a{3}$/) }
