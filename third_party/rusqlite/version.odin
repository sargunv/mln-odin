package mln_third_party_rusqlite

import "mln:sys/sqlite3"

// The linked SQLite's version as a number, such as 3054000 for 3.54.0.
version_number :: proc "contextless" () -> i32 {
	return i32(sqlite3.libversion_number())
}

// The linked SQLite's version, such as "3.54.0".
version :: proc "contextless" () -> string {
	return string(sqlite3.libversion())
}
