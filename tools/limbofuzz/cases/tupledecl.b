# error: illegal declaration
implement X;
X: module { init: fn(); };
init() { { (a, 1) := 2; } { b := 1; } }
