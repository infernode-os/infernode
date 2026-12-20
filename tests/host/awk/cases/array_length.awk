BEGIN { a[1] = 1; a[2] = 2; a[3] = 3; print length(a); delete a[2]; print length(a); delete a; print length(a) }
