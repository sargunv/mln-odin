package mln_third_party_rusqlite

import "mln:sys/sqlite3"

// The version of the SQLite that a connection has opened with, as a number, such
// as 3054000 for 3.54.0.
version_number :: proc "contextless" () -> i32 {
	return i32(sqlite3.libversion_number())
}

// That version as text, such as "3.54.0".
version :: proc "contextless" () -> string {
	return string(sqlite3.libversion())
}
