package mln_tools_derive_gen

// Struct tags: `key:"value"` pairs in order, duplicates kept so that they can
// be reported.

import "core:odin/ast"
import "core:strings"

Tag :: struct {
	key, value: string,
}

// The pairs of a field's tag. A tag that isn't `key:"value" ..` is an error at the field.
field_tags :: proc(pkg: ^Package, src: ^Source, field: ^ast.Field) -> (tags: []Tag, ok: bool) {
	list: [dynamic]Tag
	raw := field.tag.text
	if raw == "" {
		return list[:], true
	}
	if len(raw) >= 2 && raw[0] == '`' {
		raw = raw[1:len(raw) - 1]
	} else if len(raw) >= 2 && raw[0] == '"' {
		error_at(pkg, src.path, field.tag.pos, "write the tag as a raw string, `key:\"value\"`")
		return nil, false
	}
	i := 0
	for {
		for i < len(raw) && (raw[i] == ' ' || raw[i] == '\t') {
			i += 1
		}
		if i >= len(raw) {
			break
		}
		start := i
		for i < len(raw) && raw[i] != ':' && raw[i] != ' ' && raw[i] != '"' {
			i += 1
		}
		key := raw[start:i]
		if key == "" || i + 1 >= len(raw) || raw[i] != ':' || raw[i + 1] != '"' {
			error_at(pkg, src.path, field.tag.pos, "malformed tag: expected `key:\"value\"` pairs")
			return nil, false
		}
		i += 2
		b := strings.builder_make()
		closed := false
		for i < len(raw) {
			c := raw[i]
			if c == '\\' && i + 1 < len(raw) {
				strings.write_byte(&b, raw[i + 1])
				i += 2
				continue
			}
			i += 1
			if c == '"' {
				closed = true
				break
			}
			strings.write_byte(&b, c)
		}
		if !closed {
			error_at(pkg, src.path, field.tag.pos, "malformed tag: `%s` has no closing quote", key)
			return nil, false
		}
		append(&list, Tag{key, strings.to_string(b)})
	}
	return list[:], true
}

// The value of `key`; a second one is an error.
tag_value :: proc(
	pkg: ^Package,
	src: ^Source,
	field: ^ast.Field,
	tags: []Tag,
	key: string,
) -> (
	value: string,
	found: bool,
) {
	for tag in tags {
		if tag.key != key {
			continue
		}
		if found {
			error_at(pkg, src.path, field.tag.pos, "a second `%s` tag", key)
			return
		}
		value, found = tag.value, true
	}
	return
}

// The name a field prints as: its `debug` tag, else its own name.
debug_field_name :: proc(pkg: ^Package, src: ^Source, field: ^ast.Field, name: string) -> string {
	tags, _ := field_tags(pkg, src, field)
	if value, found := tag_value(pkg, src, field, tags, "debug"); found {
		return value
	}
	return name
}

Wire_Field :: struct {
	name:      string,
	field:     ^ast.Field,
	skip:      bool,
	with:      string,
	default:   string,
	// A stored `runtime.Allocator`: skipped, and read as `context.allocator`.
	allocator: bool,
}

// The `wire` options of a field.
wire_options :: proc(pkg: ^Package, src: ^Source, field: ^ast.Field, name: string) -> (f: Wire_Field, ok: bool) {
	f.name = name
	f.field = field
	tags := field_tags(pkg, src, field) or_return
	value, found := tag_value(pkg, src, field, tags, "wire")
	if !found {
		return f, true
	}
	ok = true
	for item in strings.split(value, ",", context.temp_allocator) {
		option := strings.trim_space(item)
		key, has_value, argument := strings.partition(option, "=")
		key = strings.trim_space(key)
		argument = strings.trim_space(argument)
		repeated := false
		switch {
		case key == "skip" && has_value == "":
			repeated, f.skip = f.skip, true
		case key == "with" && argument != "":
			repeated, f.with = f.with != "", argument
		case key == "default" && argument != "":
			repeated, f.default = f.default != "", argument
		case:
			error_at(
				pkg,
				src.path,
				field.tag.pos,
				"expected `wire:\"skip\"`, `wire:\"skip,default=<proc>\"` or `wire:\"with=<prefix>\"`, not `%s`",
				option,
			)
			ok = false
		}
		if repeated {
			error_at(pkg, src.path, field.tag.pos, "a second `%s` in a `wire` tag", key)
			ok = false
		}
	}
	if f.with != "" && f.skip {
		error_at(pkg, src.path, field.tag.pos, "a skipped field isn't written `with` anything")
		ok = false
	}
	if f.default != "" && !f.skip {
		error_at(pkg, src.path, field.tag.pos, "only a skipped field reads as a `default`")
		ok = false
	}
	return
}
