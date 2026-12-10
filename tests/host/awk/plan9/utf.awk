BEGIN { print utf(65) utf(233) utf(8364), length(utf(8364)), length(utf(233) "x") }
