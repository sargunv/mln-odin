package mln_third_party_mlt_core

import "core:strings"

// Encode a single property column, dispatching on variant.
//
// An 8-bit column's `Mlt_Error_Eight_Bit_Needs_V2` carries its name in temp
// memory.
@(private)
write_prop :: proc(prop: ^Staged_Property, enc: ^Encoder, codecs: ^Codecs) -> Mlt_Error {
	switch &v in prop {
	case Staged_Scalar(bool):
		encoder_write_column_header(enc, .Bool, v.name) or_return
		return codecs_write_bool_stream(codecs, v.values[:], Dictionary_Type.None, enc)
	case Staged_Opt_Scalar(bool):
		codecs_begin_opt_col(codecs, .Opt_Bool, v.name, v.presence[:], enc) or_return
		return codecs_write_bool_stream(codecs, v.values[:], Dictionary_Type.None, enc)
	case Staged_Scalar(f32):
		encoder_write_column_header(enc, .F32, v.name) or_return
		ctx := stream_ctx_prop_data(v.name)
		return codecs_write_float_stream(codecs, v.values[:], &ctx, enc)
	case Staged_Opt_Scalar(f32):
		codecs_begin_opt_col(codecs, .Opt_F32, v.name, v.presence[:], enc) or_return
		ctx := stream_ctx_prop_data(v.name)
		return codecs_write_float_stream(codecs, v.values[:], &ctx, enc)
	case Staged_Scalar(f64):
		encoder_write_column_header(enc, .F64, v.name) or_return
		ctx := stream_ctx_prop_data(v.name)
		return codecs_write_float_stream(codecs, v.values[:], &ctx, enc)
	case Staged_Opt_Scalar(f64):
		codecs_begin_opt_col(codecs, .Opt_F64, v.name, v.presence[:], enc) or_return
		ctx := stream_ctx_prop_data(v.name)
		return codecs_write_float_stream(codecs, v.values[:], &ctx, enc)
	case Staged_Scalar(i8), Staged_Opt_Scalar(i8), Staged_Scalar(u8), Staged_Opt_Scalar(u8):
		return Mlt_Error_Eight_Bit_Needs_V2(strings.clone(staged_property_name(prop), context.temp_allocator))
	case Staged_Scalar(i32):
		return codecs_write_scalar_col(codecs, .I32, v.name, &v, enc)
	case Staged_Opt_Scalar(i32):
		return codecs_write_opt_scalar_col(codecs, .Opt_I32, v.name, &v, enc)
	case Staged_Scalar(u32):
		return codecs_write_scalar_col(codecs, .U32, v.name, &v, enc)
	case Staged_Opt_Scalar(u32):
		return codecs_write_opt_scalar_col(codecs, .Opt_U32, v.name, &v, enc)
	case Staged_Scalar(i64):
		return codecs_write_scalar_col(codecs, .I64, v.name, &v, enc)
	case Staged_Opt_Scalar(i64):
		return codecs_write_opt_scalar_col(codecs, .Opt_I64, v.name, &v, enc)
	case Staged_Scalar(u64):
		return codecs_write_scalar_col(codecs, .U64, v.name, &v, enc)
	case Staged_Opt_Scalar(u64):
		return codecs_write_opt_scalar_col(codecs, .Opt_U64, v.name, &v, enc)
	case Staged_Property_Str:
		encoder_write_column_header(enc, .Str, v.name) or_return
		return codecs_write_str_col(codecs, (^Staged_Strings)(&v), nil, enc)
	case Staged_Property_Opt_Str:
		encoder_write_column_header(enc, .Opt_Str, v.name) or_return
		return codecs_write_str_col(codecs, (^Staged_Strings)(&v), (^Staged_Strings)(&v), enc)
	case Staged_Shared_Dict:
		return codecs_write_shared_dict(codecs, &v, enc)
	}
	return nil
}

// Writes the column-type byte, name, and presence stream for an optional column.
//
// Presence is always written: the invariant is that an optional-variant column always
// has a presence stream. Ensuring the column is non-empty and not all-null is the
// caller's responsibility.
@(private = "file")
codecs_begin_opt_col :: proc(
	self: ^Codecs,
	ct: Column_Type,
	name: string,
	presence: []bool,
	enc: ^Encoder,
) -> Mlt_Error {
	encoder_write_column_header(enc, ct, name) or_return
	return codecs_write_presence_stream(self, presence, enc)
}

// Writes a scalar column: its header (or, for an ID column without `name`,
// its type byte) and the values' integer stream.
@(private)
codecs_write_scalar_col :: proc(
	self: ^Codecs,
	ct: Column_Type,
	name: Maybe(string),
	v: ^Staged_Scalar($T),
	enc: ^Encoder,
) -> Mlt_Error {
	begin_scalar_col(ct, name, enc) or_return
	ctx := scalar_ctx(name)
	return codecs_write_int_stream(self, v.values[:], &ctx, enc)
}

// Writes an optional scalar column: its header (or, for an ID column
// without `name`, its type byte), the presence stream and the present
// values' integer stream.
@(private)
codecs_write_opt_scalar_col :: proc(
	self: ^Codecs,
	ct: Column_Type,
	name: Maybe(string),
	v: ^Staged_Opt_Scalar($T),
	enc: ^Encoder,
) -> Mlt_Error {
	begin_scalar_col(ct, name, enc) or_return
	codecs_write_presence_stream(self, v.presence[:], enc) or_return
	ctx := scalar_ctx(name)
	return codecs_write_int_stream(self, v.values[:], &ctx, enc)
}

@(private = "file")
begin_scalar_col :: proc(ct: Column_Type, name: Maybe(string), enc: ^Encoder) -> Mlt_Error {
	if n, ok := name.?; ok {
		return encoder_write_column_header(enc, ct, n)
	}
	return encoder_write_column_type(enc, ct)
}

// Borrows `name`.
@(private = "file")
scalar_ctx :: proc(name: Maybe(string)) -> Stream_Ctx {
	if n, ok := name.?; ok {
		return stream_ctx_prop_data(n)
	}
	return stream_ctx_id(Dictionary_Type.None)
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_bool :: proc(name: string, values: [dynamic]bool, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(bool){name = strings.clone(name, allocator), values = values}
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_i8 :: proc(name: string, values: [dynamic]i8, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(i8){name = strings.clone(name, allocator), values = values}
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_u8 :: proc(name: string, values: [dynamic]u8, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(u8){name = strings.clone(name, allocator), values = values}
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_i32 :: proc(name: string, values: [dynamic]i32, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(i32){name = strings.clone(name, allocator), values = values}
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_u32 :: proc(name: string, values: [dynamic]u32, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(u32){name = strings.clone(name, allocator), values = values}
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_i64 :: proc(name: string, values: [dynamic]i64, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(i64){name = strings.clone(name, allocator), values = values}
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_u64 :: proc(name: string, values: [dynamic]u64, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(u64){name = strings.clone(name, allocator), values = values}
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_f32 :: proc(name: string, values: [dynamic]f32, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(f32){name = strings.clone(name, allocator), values = values}
}

// Copies `name`; takes ownership of `values`, from `allocator`. Free the
// column with `staged_property_destroy`.
@(require_results)
staged_property_f64 :: proc(name: string, values: [dynamic]f64, allocator := context.allocator) -> Staged_Property {
	return Staged_Scalar(f64){name = strings.clone(name, allocator), values = values}
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`. Errors as `staged_strings_from_strings`.
@(require_results)
staged_property_str :: proc(
	name: string,
	values: []string,
	allocator := context.allocator,
) -> (
	prop: Staged_Property,
	err: Mlt_Error,
) {
	s := staged_strings_from_strings(name, values, allocator) or_return
	return Staged_Property_Str(s), nil
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`. Errors as `staged_strings_from_optional`.
@(require_results)
staged_property_opt_str :: proc(
	name: string,
	values: []Maybe(string),
	allocator := context.allocator,
) -> (
	prop: Staged_Property,
	err: Mlt_Error,
) {
	s := staged_strings_from_optional(name, values, allocator) or_return
	return Staged_Property_Opt_Str(s), nil
}

// Optional constructors

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_bool :: proc(
	name: string,
	values: []Maybe(bool),
	allocator := context.allocator,
) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_i8 :: proc(name: string, values: []Maybe(i8), allocator := context.allocator) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_u8 :: proc(name: string, values: []Maybe(u8), allocator := context.allocator) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_i32 :: proc(
	name: string,
	values: []Maybe(i32),
	allocator := context.allocator,
) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_u32 :: proc(
	name: string,
	values: []Maybe(u32),
	allocator := context.allocator,
) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_i64 :: proc(
	name: string,
	values: []Maybe(i64),
	allocator := context.allocator,
) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_u64 :: proc(
	name: string,
	values: []Maybe(u64),
	allocator := context.allocator,
) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_f32 :: proc(
	name: string,
	values: []Maybe(f32),
	allocator := context.allocator,
) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_property_destroy`.
@(require_results)
staged_property_opt_f64 :: proc(
	name: string,
	values: []Maybe(f64),
	allocator := context.allocator,
) -> Staged_Property {
	return staged_opt_scalar_from_optional(name, values, allocator)
}

// The column's name; a shared dictionary's prefix. Borrowed: valid until the
// column is freed.
@(require_results)
staged_property_name :: proc(self: ^Staged_Property) -> string {
	switch &v in self {
	case Staged_Scalar(bool):
		return v.name
	case Staged_Scalar(i8):
		return v.name
	case Staged_Scalar(u8):
		return v.name
	case Staged_Scalar(i32):
		return v.name
	case Staged_Scalar(u32):
		return v.name
	case Staged_Scalar(i64):
		return v.name
	case Staged_Scalar(u64):
		return v.name
	case Staged_Scalar(f32):
		return v.name
	case Staged_Scalar(f64):
		return v.name
	case Staged_Opt_Scalar(bool):
		return v.name
	case Staged_Opt_Scalar(i8):
		return v.name
	case Staged_Opt_Scalar(u8):
		return v.name
	case Staged_Opt_Scalar(i32):
		return v.name
	case Staged_Opt_Scalar(u32):
		return v.name
	case Staged_Opt_Scalar(i64):
		return v.name
	case Staged_Opt_Scalar(u64):
		return v.name
	case Staged_Opt_Scalar(f32):
		return v.name
	case Staged_Opt_Scalar(f64):
		return v.name
	case Staged_Property_Str:
		return v.name
	case Staged_Property_Opt_Str:
		return v.name
	case Staged_Shared_Dict:
		return v.prefix
	}
	return ""
}

// Build from optional values: dense non-null entries in `values`,
// per-feature flags in `presence`.
//
// Copies `name` and the values. Returns memory from `allocator`; free it
// with `staged_opt_scalar_destroy`.
@(require_results)
staged_opt_scalar_from_optional :: proc(
	name: string,
	values: []Maybe($T),
	allocator := context.allocator,
) -> Staged_Opt_Scalar(T) {
	presence := make([dynamic]bool, 0, len(values), allocator)
	dense := make([dynamic]T, 0, len(values), allocator)
	for value in values {
		v, ok := value.?
		append(&presence, ok)
		if ok {
			append(&dense, v)
		}
	}
	return staged_opt_scalar_from_parts(name, presence, dense, allocator)
}

// Copies `name`; takes ownership of `presence` and `values`, from
// `allocator`. Free the column with `staged_opt_scalar_destroy`.
@(private, require_results)
staged_opt_scalar_from_parts :: proc(
	name: string,
	presence: [dynamic]bool,
	values: [dynamic]$T,
	allocator := context.allocator,
) -> Staged_Opt_Scalar(T) {
	return Staged_Opt_Scalar(T){name = strings.clone(name, allocator), presence = presence, values = values}
}
