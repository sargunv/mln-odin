package mln_sys_sqlite3

import "core:fmt"
import "core:strings"

// Writes `Error code <result code>: <SQLite's text for it>`.
error_format :: proc(b: ^strings.Builder, code: Result) {
	// Without the library no code has a text.
	text := errstr(code) if load() == "" else nil
	// sic, as libsqlite3-sys spells it
	fmt.sbprintf(b, "Error code %d: %s", int(code), "Unknown errod code" if text == nil else string(text))
}
