# error: cannot cast to P, an adt with pick fields
implement X;
X: module { init: fn(); };
P: adt { a: int; pick { A => x: int; B => y: string; } };
init() { r: ref P; r = ref P P.A(1, 2); }
