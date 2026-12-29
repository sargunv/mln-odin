package mln_third_party_rusqlite

import "base:runtime"
import "core:strings"

import "mln:support"

// Why a value didn't convert. Nil is success.
From_Sql_Error :: union {
	From_Sql_Error_Invalid_Type,
	From_Sql_Error_Utf8_Error,
}

// The value's type doesn't convert to the requested one.
From_Sql_Error_Invalid_Type :: struct {}
// The text is not UTF-8.
From_Sql_Error_Utf8_Error :: distinct support.Utf8_Error

from_sql_error_format :: proc(b: ^strings.Builder, err: From_Sql_Error) {
	switch e in err {
	case From_Sql_Error_Invalid_Type:
		strings.write_string(b, "Invalid type")
	case From_Sql_Error_Utf8_Error:
		support.utf8_error_format(b, support.Utf8_Error(e))
	}
}

// The conversions behind `row_get`, one per type (picked by
// `from_sql_column_result`). `allocator` holds the owned text of a string.

// impl(FromSql)
i64_column_result :: proc(
	$T: typeid,
	value: Value_Ref,
	allocator: runtime.Allocator,
) -> (
	result: T,
	err: From_Sql_Error,
) where T ==
	i64 {
	return value_ref_as_i64(value)
}

// impl(FromSql)
f64_column_result :: proc(
	$T: typeid,
	value: Value_Ref,
	allocator: runtime.Allocator,
) -> (
	result: T,
	err: From_Sql_Error,
) where T ==
	f64 {
	#partial switch v in value {
	case i64:
		return f64(v), nil
	case f64:
		return v, nil
	}
	return 0, From_Sql_Error_Invalid_Type{}
}

// impl(FromSql)
bool_column_result :: proc(
	$T: typeid,
	value: Value_Ref,
	allocator: runtime.Allocator,
) -> (
	result: T,
	err: From_Sql_Error,
) where T ==
	bool {
	i := value_ref_as_i64(value) or_return
	return i != 0, nil
}

// Returns memory from `allocator`.
// impl(FromSql)
string_column_result :: proc(
	$T: typeid,
	value: Value_Ref,
	allocator: runtime.Allocator,
) -> (
	result: T,
	err: From_Sql_Error,
) where T ==
	string {
	s := value_ref_as_str(value) or_return
	return strings.clone(s, allocator), nil
}

// nil for a Null value, else the value converted to `E`.
// impl(FromSql)
maybe_column_result :: proc(
	$T: typeid/Maybe($E),
	value: Value_Ref,
	allocator: runtime.Allocator,
) -> (
	result: T,
	err: From_Sql_Error,
) {
	if _, null := value.(Value_Ref_Null); null {
		return nil, nil
	}
	return from_sql_column_result(E, value, allocator) or_return, nil
}
