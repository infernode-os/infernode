# error: can't include a file with no name
implement X;
X: module { init: fn(); };
include "";
init() { }
