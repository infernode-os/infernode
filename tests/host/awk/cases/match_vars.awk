BEGIN { print match("xxabc", /ab+/), RSTART, RLENGTH; print match("zzz", /a/), RSTART, RLENGTH }
