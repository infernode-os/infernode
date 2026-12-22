BEGIN { s = "hello"; print substr(s, 0, 3), substr(s, -1), substr(s, 2), substr(s, 2, 100), "[" substr(s, 9) "]", substr(s, 1.5, 2.3) }
