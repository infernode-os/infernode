/^[a-z]+[[:digit:]]+$/ { print "posix", $0 } /[[:space:]]/ { print "space" } /[[:upper:]]/ { print "upper" }
