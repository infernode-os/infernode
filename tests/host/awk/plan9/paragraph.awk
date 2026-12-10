BEGIN { RS = "" }
/^y/ { print NR ": a line begins with y" }
/1$/ { print NR ": a line ends with 1" }
{ n = split($0, f, /\n/); print NR ": " n " lines" }
