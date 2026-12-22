BEGIN { OFS = "-" } { $1 = $1; print; $3 = "z"; print }
