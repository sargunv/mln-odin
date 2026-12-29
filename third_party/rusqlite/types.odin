package mln_third_party_rusqlite

import "core:strings"

// SQLite's fundamental datatypes.
Type :: enum {
	Null,
	Integer,
	Real,
	Text,
	Blob,
}

type_format :: proc(b: ^strings.Builder, t: Type) {
	switch t {
	case .Null:
		strings.write_string(b, "Null")
	case .Integer:
		strings.write_string(b, "Integer")
	case .Real:
		strings.write_string(b, "Real")
	case .Text:
		strings.write_string(b, "Text")
	case .Blob:
		strings.write_string(b, "Blob")
	}
}
