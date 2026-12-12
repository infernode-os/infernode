# a string, then a minus: Plan 9's grammar takes "b" -1 as a subtraction
# within the concatenation, "a" ("b" - 1); onetrue-awk's newer grammar
# takes ("a" "b") - 1
BEGIN {
	print ("-z" "_" -1) + 1
	print "a" "b" -1
	x = "q"; print x "r" -2
	print 1 " " -1, "a" -1
}
