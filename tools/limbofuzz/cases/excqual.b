# error: type clash in
implement X;
X: module { init: fn(); };
e: exception;
f() raises (e) { raise e; }
init() { { f(); } exception { 1+"a" => ; } }
