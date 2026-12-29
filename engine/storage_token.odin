package mln_engine

import "core:strings"

// Replaces `{tokens}` in `source` by calling `lookup`; unknown tokens stay
// as they are.
//
// `lookup` gets `data`, and answers a token with its value (`ok` false: none),
// which it may leave in temp memory: it is copied before the next call.
// Returns memory from `allocator`.
@(private, require_results)
replace_tokens :: proc(
	source: string,
	lookup: proc(token: string, data: $T) -> (value: string, ok: bool),
	data: T,
	allocator := context.allocator,
) -> string {
	result := strings.builder_make(0, len(source), allocator)
	rest := source
	for part, is_token in token_parts_next(&rest) {
		if !is_token {
			strings.write_string(&result, part)
		} else if value, ok := lookup(part, data); ok {
			strings.write_string(&result, value)
		} else {
			strings.write_byte(&result, '{')
			strings.write_string(&result, part)
			strings.write_byte(&result, '}')
		}
	}
	return strings.to_string(result)
}

// Takes the next part off a text with `{tokens}`: the name of a token, or the
// text up to the next brace that may open one. Both borrow from `rest`.
@(private = "file")
token_parts_next :: proc(rest: ^string) -> (part: string, is_token: bool, ok: bool) {
	text := rest^
	if text == "" {
		return
	}
	end := len(text)
	if text[0] != '{' {
		if brace := strings.index_byte(text, '{'); brace >= 0 {
			end = brace
		}
	} else if brace := strings.index_any(text[1:], "{}"); brace >= 0 {
		end = brace + 1
		if text[end] == '}' {
			rest^ = text[end + 1:]
			return text[1:end], true, true
		}
	}
	rest^ = text[end:]
	return text[:end], false, true
}
