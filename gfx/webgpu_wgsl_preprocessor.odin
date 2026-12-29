package mln_gfx

// The `#ifdef`, `#ifndef`, `#else` and `#endif` blocks of the WGSL sources,
// kept or dropped by the shader's defines.

import "core:strings"

// Whether `b` is ASCII white space, vertical tab included.
@(private = "file")
is_space :: proc(b: u8) -> bool {
	switch b {
	case ' ', '\t', '\n', '\v', '\f', '\r':
		return true
	}
	return false
}

@(private = "file")
is_directive :: proc(line, directive: string) -> bool {
	skip_space :: proc(line: string, from: int) -> int {
		pos := from
		for pos < len(line) && is_space(line[pos]) {
			pos += 1
		}
		return pos
	}
	pos := skip_space(line, 0)
	if pos >= len(line) || line[pos] != '#' {
		return false
	}
	pos = skip_space(line, pos + 1)
	if !strings.has_prefix(line[pos:], directive) {
		return false
	}
	pos += len(directive)
	return pos == len(line) || is_space(line[pos])
}

// The first word after the directive of `line`, a part of it; empty where there
// is none.
@(private = "file")
directive_argument :: proc(line: string) -> string {
	hash := strings.index_byte(line, '#')
	if hash < 0 {
		return ""
	}
	directive := strings.trim_left(line[hash + 1:], " \t")
	end := strings.index_any(directive, " \t")
	if end < 0 {
		return ""
	}
	argument := strings.trim_left(directive[end:], " \t")
	if stop := strings.index_any(argument, " \t\r\n"); stop >= 0 {
		return argument[:stop]
	}
	return argument
}

// `source` without the `#ifdef`, `#ifndef`, `#else` and `#endif` lines and the
// lines that they leave out by `defines`, whose values don't count. Returns
// memory from `allocator`.
@(private)
wgsl_preprocess :: proc(source: string, defines: []Define_Value, allocator := context.allocator) -> string {
	Frame :: struct {
		parent_active: bool,
		condition:     bool,
		else_seen:     bool,
	}
	has_define :: proc(defines: []Define_Value, name: string) -> bool {
		for define in defines {
			if define.name == name {
				return true
			}
		}
		return false
	}

	output := strings.builder_make(0, len(source) + 1, allocator)
	stack := make([dynamic]Frame, context.temp_allocator)
	active := true
	// The text after the last '\n' is a line only if it is not empty, so ""
	// and "a\n" have no trailing empty line.
	rest := source
	for rest != "" {
		line := rest
		if end := strings.index_byte(rest, '\n'); end >= 0 {
			line, rest = rest[:end], rest[end + 1:]
		} else {
			rest = ""
		}
		if ifdef := is_directive(line, "ifdef"); ifdef || is_directive(line, "ifndef") {
			condition := has_define(defines, directive_argument(line)) == ifdef
			append(&stack, Frame{parent_active = active, condition = condition})
			active &&= condition
		} else if is_directive(line, "else") {
			if len(stack) == 0 {
				continue
			}
			frame := &stack[len(stack) - 1]
			active = !frame.else_seen && frame.parent_active && !frame.condition
			frame.else_seen = true
		} else if is_directive(line, "endif") {
			if frame, ok := pop_safe(&stack); ok {
				active = frame.parent_active
			}
		} else if active {
			strings.write_string(&output, line)
			strings.write_byte(&output, '\n')
		}
	}
	return strings.to_string(output)
}
