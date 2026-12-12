function f(a) { a["k"] = 1 } BEGIN { f(arr); print arr["k"], length(arr) }
