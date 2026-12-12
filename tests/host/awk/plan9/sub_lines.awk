BEGIN { s = "one\ntwo"; sub(/^t/, "T", s); print s; t = "a.\nb."; sub(/.$/, "!", t); print t }
