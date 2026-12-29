package mln_third_party_fast_mvt

import "core:fmt"
import "core:strings"

import buffa "mln:third_party/buffa"

// An error reading a tile. nil is success.
Mvt_Error :: union {
	Mvt_Error_Decode,
	Mvt_Error_Missing_Layer_Name,
	Mvt_Error_Invalid_Extent,
	Mvt_Error_Unsupported_Version,
	Mvt_Error_Invalid_Tags_Length,
	Mvt_Error_Invalid_Key_Index,
	Mvt_Error_Invalid_Value_Index,
	Mvt_Error_Invalid_Geometry,
}

// The tile is not a valid protobuf message: buffa's error.
Mvt_Error_Decode :: distinct buffa.Decode_Error

// A layer has no name, or an empty one.
Mvt_Error_Missing_Layer_Name :: struct {}

// A layer's extent is 0.
Mvt_Error_Invalid_Extent :: struct {}

// A layer's version is not 1, 2 or 3.
Mvt_Error_Unsupported_Version :: struct {
	layer:   string, // In temp memory.
	version: u32,
}

// A feature's tags end with a key and no value; the payload is the length of
// the unpaired rest, always 1.
Mvt_Error_Invalid_Tags_Length :: distinct int

// A tag's key index is past the layer's keys.
Mvt_Error_Invalid_Key_Index :: distinct u32

// A tag's value index is past the layer's values.
Mvt_Error_Invalid_Value_Index :: distinct u32

// A feature's geometry commands do not make a geometry of its type.
Mvt_Error_Invalid_Geometry :: struct {}

// `err` as an `Mvt_Error`: nil stays nil.
mvt_error_from_decode_error :: proc(err: buffa.Decode_Error) -> Mvt_Error {
	if err == nil {
		return nil
	}
	return Mvt_Error_Decode(err)
}

// Writes `err`'s message to `b`; nothing for nil.
mvt_error_format :: proc(b: ^strings.Builder, err: Mvt_Error) {
	switch e in err {
	case Mvt_Error_Decode:
		strings.write_string(b, "protobuf decode error: ")
		buffa.decode_error_format(b, buffa.Decode_Error(e))
	case Mvt_Error_Missing_Layer_Name:
		strings.write_string(b, "missing required layer name")
	case Mvt_Error_Invalid_Extent:
		strings.write_string(b, "invalid extent 0")
	case Mvt_Error_Unsupported_Version:
		fmt.sbprintf(b, "unsupported layer version %d for layer %s", e.version, e.layer)
	case Mvt_Error_Invalid_Tags_Length:
		fmt.sbprintf(b, "invalid feature tags length: %d", int(e))
	case Mvt_Error_Invalid_Key_Index:
		fmt.sbprintf(b, "invalid key index %d", u32(e))
	case Mvt_Error_Invalid_Value_Index:
		fmt.sbprintf(b, "invalid value index %d", u32(e))
	case Mvt_Error_Invalid_Geometry:
		strings.write_string(b, "invalid geometry command stream")
	}
}
