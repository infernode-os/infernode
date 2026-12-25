# error: is not a module
implement X;

X: module { init: fn(); Sys: fn(c: ref Sys->FD): int; };
init() { }
Sys(c: ref Sys->FD): int { return 0; }
