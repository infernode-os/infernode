BEGIN { print "hi" > "out.tmp"; print "there" > "out.tmp"; close("out.tmp"); while ((getline l < "out.tmp") > 0) print "r", l }
