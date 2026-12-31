# error: clashes with
implement X;
X: module { init: fn(); };
init() { case "a" { 1 to 2 => ; "c" => ; } }
