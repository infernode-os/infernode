# error: y is not declared
implement X;
X: module { init: fn(); };
init() { case 1 { y(6/2) => ; } }
