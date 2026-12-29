package mln_third_party_rusqlite

import "mln:support"

// A column's value, borrowing its text and blob bytes from the statement until
// it steps, resets or is destroyed.
Value_Ref :: union #no_nil {
	Value_Ref_Null,
	i64, // Integer
	f64, // Real
	Value_Ref_Text,
	Value_Ref_Blob,
}

Value_Ref_Null :: struct {}
// The text's bytes, which SQLite doesn't promise are UTF-8.
Value_Ref_Text :: distinct []u8
Value_Ref_Blob :: distinct []u8

// The value's datatype.
value_ref_data_type :: proc(value: Value_Ref) -> Type {
	switch _ in value {
	case Value_Ref_Null:
		return .Null
	case i64:
		return .Integer
	case f64:
		return .Real
	case Value_Ref_Text:
		return .Text
	case Value_Ref_Blob:
		return .Blob
	}
	return .Null
}

// The integer of an Integer value.
value_ref_as_i64 :: proc(value: Value_Ref) -> (i: i64, err: From_Sql_Error) {
	if v, ok := value.(i64); ok {
		return v, nil
	}
	return 0, From_Sql_Error_Invalid_Type{}
}

// The text of a Text value, which must be UTF-8. Result borrows `value`.
value_ref_as_str :: proc(value: Value_Ref) -> (s: string, err: From_Sql_Error) {
	t, ok := value.(Value_Ref_Text)
	if !ok {
		return "", From_Sql_Error_Invalid_Type{}
	}
	if e, valid := support.utf8_validate(([]u8)(t)); !valid {
		return "", From_Sql_Error_Utf8_Error(e)
	}
	return string(t), nil
}

// The bytes of a Text or Blob value, nil for Null. Result borrows `value`.
value_ref_as_bytes_or_null :: proc(value: Value_Ref) -> (bytes_: Maybe([]u8), err: From_Sql_Error) {
	switch v in value {
	case Value_Ref_Null:
		return nil, nil
	case Value_Ref_Text:
		return ([]u8)(v), nil
	case Value_Ref_Blob:
		return ([]u8)(v), nil
	case i64, f64:
	}
	return nil, From_Sql_Error_Invalid_Type{}
}
