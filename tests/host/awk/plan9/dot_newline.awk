BEGIN { print ("a\nb" ~ /a.b/), ("a\nb" ~ /a[^x]b/), ("a\nb" ~ /a\nb/), ("a\nb" ~ /a[\n]b/), ("a-b" ~ /a.b/) }
