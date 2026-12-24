BEGIN { $0 = "abc" } { } END { }
BEGIN { x = /b/; print x }
