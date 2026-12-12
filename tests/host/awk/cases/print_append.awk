BEGIN { print "a" > "app.tmp"; close("app.tmp"); print "b" >> "app.tmp"; close("app.tmp"); while ((getline l < "app.tmp") > 0) print l }
