# error: 
implement X;
X: module { init: fn(); };
P: adt { pick { A => x: int; } };
init() { p: ref P; pick q := p { A => { ; } exception { 255 => ; } } }
