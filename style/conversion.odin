package mln_style

// Style conversion: `Convertible_Error`, the type-erased `Convertible` view of
// a JSON-like value, its front ends over `serde_json` values, over the style
// parser's borrowed tree (`Json`, conversion_borrowed.odin) and over
// `Feature_Value`, `json_type`, and the converters of value types.
//
// The converters of constants take no arguments besides the value and the
// error: the `// impl(Converter)` procs `<x>_convert($T: typeid, value:
// ^Convertible, error: ^Convertible_Error) -> (T, bool) where T == X`, which
// derive_gen gathers into the proc group `converter_convert`. A structure that
// can hold an expression has its converter next to it, a proc that takes the
// expression functions it parses against, such as `convert_filter(value,
// functions, error)` and `convert_property_value(T, value, error, options,
// functions)`.

// Reads `value` as a `T` with its converter; on failure it returns `ok = false`
// and says why in `error`. What a `T` that owns memory owns comes from
// `context.allocator`.
conversion_convert :: proc($T: typeid, value: ^Convertible, error: ^Convertible_Error) -> (result: T, ok: bool) {
	return converter_convert(T, value, error)
}
