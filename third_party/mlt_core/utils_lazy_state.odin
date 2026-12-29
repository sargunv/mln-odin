package mln_third_party_mlt_core

// A lazily decoded layer is `Layer01`, whose columns are `Lazy_Parsed` values,
// and a decoded one is `Parsed_Layer01`, whose columns are the parsed types
// themselves. The generated group `decode` turns each raw type into its parsed
// one; its members are marked `impl(Decode)` and take ownership of the raw value.

// A value that may still be in the original (raw) format or already parsed (but
// still columnar).
Lazy_Parsed :: union($R, $P: typeid) #no_nil {
	R,
	P,
	Lazy_Parsed_Parsing_Failed,
}

// A decode of this value failed earlier.
Lazy_Parsed_Parsing_Failed :: struct {}

// Decode in place, replacing the raw value with the parsed result.
//
// Returns a pointer into `self`. Returns memory from `allocator`; free the
// value with its parsed type's destroy proc.
lazy_parsed_decode :: proc(
	self: ^Lazy_Parsed($R, $P),
	decoder: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: ^P,
	err: Mlt_Error,
) {
	switch &v in self {
	case P:
		return &v, nil
	case R:
		raw := v
		self^ = Lazy_Parsed_Parsing_Failed{}
		self^ = decode(raw, decoder, allocator) or_return
		parsed, _ = &self.(P)
		return parsed, nil
	case Lazy_Parsed_Parsing_Failed:
		return nil, Mlt_Error_Prior_Parse_Failure{}
	}
	return nil, Mlt_Error_Prior_Parse_Failure{}
}

// Consume and return the parsed value, decoding if currently raw.
//
// Takes ownership of `self`. Returns memory from `allocator` when it
// decodes; free the value with its parsed type's destroy proc.
lazy_parsed_into_parsed :: proc(
	self: Lazy_Parsed($R, $P),
	decoder: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: P,
	err: Mlt_Error,
) {
	switch v in self {
	case P:
		return v, nil
	case R:
		return decode(v, decoder, allocator)
	case Lazy_Parsed_Parsing_Failed:
		return {}, Mlt_Error_Prior_Parse_Failure{}
	}
	return {}, Mlt_Error_Prior_Parse_Failure{}
}

// The raw value, or nil when `self` is parsed or failed.
@(require_results)
lazy_parsed_as_raw :: proc(self: ^Lazy_Parsed($R, $P)) -> ^R {
	raw, _ := &self.(R)
	return raw
}

// The parsed value, or `Mlt_Error_Not_Decoded` while it is raw.
lazy_parsed_as_parsed :: proc(self: ^Lazy_Parsed($R, $P)) -> (parsed: ^P, err: Mlt_Error) {
	switch &v in self {
	case P:
		return &v, nil
	case R:
		return nil, Mlt_Error_Not_Decoded(parsed_type_name(P))
	case Lazy_Parsed_Parsing_Failed:
		return nil, Mlt_Error_Prior_Parse_Failure{}
	}
	return nil, Mlt_Error_Prior_Parse_Failure{}
}

// Frees what `self` holds with `destroy_raw` or `destroy_parsed` (nil when that
// type owns nothing), and leaves it failed.
lazy_parsed_destroy :: proc(self: ^Lazy_Parsed($R, $P), destroy_raw: proc(_: ^R), destroy_parsed: proc(_: ^P)) {
	switch &v in self {
	case R:
		if destroy_raw != nil {
			destroy_raw(&v)
		}
	case P:
		if destroy_parsed != nil {
			destroy_parsed(&v)
		}
	case Lazy_Parsed_Parsing_Failed:
	}
	self^ = Lazy_Parsed_Parsing_Failed{}
}

// How `Mlt_Error_Not_Decoded` names a parsed type.
@(private = "file")
parsed_type_name :: proc(
	$T: typeid,
) -> string where T == string ||
	T == Parsed_Id ||
	T == Geometry_Values ||
	T == Parsed_Property {
	when T == string {
		return "alloc::string::String"
	} else when T == Parsed_Id {
		return "mlt_core::decoder::id::model::ParsedId"
	} else when T == Geometry_Values {
		return "mlt_core::decoder::geometry::model::GeometryValues"
	} else {
		return "mlt_core::decoder::property::model::ParsedProperty"
	}
}
