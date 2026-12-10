function t() { n++; return 1 } BEGIN { if (0 && t()) ; if (1 || t()) ; print n + 0 }
