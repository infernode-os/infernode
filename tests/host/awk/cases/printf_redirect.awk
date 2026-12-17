BEGIN { printf "%s\n", "x" > "pf.tmp"; close("pf.tmp"); getline y < "pf.tmp"; print y }
