# error: 
implement X;
X: module { init: fn(); };
f(c: int): string { if(c) return "x"; return; }
g(c: int): string { if(c) return "x"; else return; }
h(c: int): string { if(c) return; return "x"; }
init() { f(1); g(1); h(1); }
