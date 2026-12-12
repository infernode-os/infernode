# RS="": newline separates fields when FS is one character, is a field of
# its own when FS is empty, and is left to a regular expression FS
# (onetrue-awk's and Plan 9's fldbld and refldbld); split by one
# character splits at newlines too
BEGIN { RS = "" }
{
	n = split($0, A, ":"); o = n; for (i = 1; i <= n; i++) o = o "<" A[i] ">"; print "split", o
	FS = ":"; $0 = $0; o = NF; for (i = 1; i <= NF; i++) o = o "<" $i ">"; print "fs1", o
	FS = "a|:"; $0 = $0; o = NF; for (i = 1; i <= NF; i++) o = o "<" $i ">"; print "fsre", o
	FS = ""; $0 = $0; o = NF; for (i = 1; i <= NF; i++) o = o "<" $i ">"; print "fs0", o
	FS = " "
}
