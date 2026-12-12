BEGIN {
	print ("a\nb" ~ /^b/), ("a\nb" ~ /a$/), ("a\nb" ~ /^a$/), ("ab" ~ /^b/), ("ab" ~ /a$/)
	print match("ab\ncd", /^c/), RSTART, RLENGTH
}
