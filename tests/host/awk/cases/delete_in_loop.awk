BEGIN { for (i = 0; i < 10; i++) a[i]; for (k in a) delete a[k]; print length(a) }
