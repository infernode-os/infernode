BEGIN { print "b" | "sort"; print "a" | "sort"; close("sort"); print "done" }
