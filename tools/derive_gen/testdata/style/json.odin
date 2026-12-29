// Port-only fixture of derive_gen's serde groups: the hand-written
// `<type>_to_json` and `<type>_from_json` of Rust's serde derives, marked `impl(Serialize)` and
// `impl(Deserialize)`, join the groups `to_json` and `from_json` that a generic proc (Rust's
// `fn encode<T: Serialize>`) calls. A builder and a string stand in for serde_json's
// Serializer and Value.
package mln_style

import "core:strconv"
import "core:strings"

// impl(Serialize)
size_to_json :: proc(self: ^Size, s: ^strings.Builder) {
	strings.write_string(s, "[")
	strings.write_uint(s, uint(self.width))
	strings.write_string(s, ",")
	strings.write_uint(s, uint(self.height))
	strings.write_string(s, "]")
}

// impl(Deserialize)
size_from_json :: proc($T: typeid, text: string) -> (value: T, ok: bool) where T == Size {
	inner := strings.trim_suffix(strings.trim_prefix(text, "["), "]")
	width, _, height := strings.partition(inner, ",")
	value.width = u32(strconv.parse_uint(width, 10) or_return)
	value.height = u32(strconv.parse_uint(height, 10) or_return)
	return value, true
}

// impl(Serialize)
text_fit_to_json :: proc(self: ^Text_Fit, s: ^strings.Builder) {
	strings.write_quoted_string(s, text_fit_debug_names[self^])
}

// impl(Deserialize)
text_fit_from_json :: proc($T: typeid, text: string) -> (value: T, ok: bool) where T == Text_Fit {
	for name, fit in text_fit_debug_names {
		if len(text) == len(name) + 2 && text[0] == '"' && text[len(text) - 1] == '"' && text[1:len(text) - 1] == name {
			return fit, true
		}
	}
	return
}
