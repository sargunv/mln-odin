package mln_third_party_geo_index

import "core:strings"

// Why an index could not be built; nil is success.
Geo_Index_Error :: union {
	Geo_Index_Error_General,
}

// A message, in temp memory.
Geo_Index_Error_General :: distinct string

// Writes the message of `err`.
geo_index_error_format :: proc(b: ^strings.Builder, err: Geo_Index_Error) {
	switch e in err {
	case Geo_Index_Error_General:
		strings.write_string(b, "General error: ")
		strings.write_string(b, string(e))
	}
}
