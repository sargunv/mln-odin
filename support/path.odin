package mln_support

import "core:strings"

// Joins two Unix paths without normalizing them, as core:path/filepath's `join`
// would. `component` replaces `base` when it is absolute, else follows it after
// a `/`, unless `base` is empty or already ends with one. `a//` and `b` give
// `a//b`, `/x` and `../y` give `/x/../y`, and an empty `component` still adds
// the separator: `a/`. Returns memory from `allocator`.
path_join :: proc(base, component: string, allocator := context.allocator) -> string {
	if strings.has_prefix(component, "/") {
		return strings.clone(component, allocator)
	}
	if base != "" && !strings.has_suffix(base, "/") {
		return strings.concatenate({base, "/", component}, allocator)
	}
	return strings.concatenate({base, component}, allocator)
}

// The last component, whatever `/` and `/.` follow it; not ok when that is `/`,
// `.` or `..`, or `path` is empty (`os.base` gives those back). Returns a slice
// of `path`.
@(require_results)
path_file_name :: proc(path: string) -> (name: string, ok: bool) {
	rest := path_without_end(path)
	name = rest[strings.last_index_byte(rest, '/') + 1:]
	if name == "" || name == "." || name == ".." {
		return "", false
	}
	return name, true
}

// `path` without its last component and what separates them, "" for a relative
// path of one component; not ok for a root and an empty path, which have none
// (`os.dir` gives "." and cleans its result). Returns a slice of `path`.
@(require_results)
path_parent :: proc(path: string) -> (parent: string, ok: bool) {
	rest := path_without_end(path)
	if rest == "" {
		return "", false
	}
	parent = path_without_end(rest[:strings.last_index_byte(rest, '/') + 1])
	if parent == "" && strings.has_prefix(path, "/") {
		return path[:1], true
	}
	return parent, true
}

// Whether two paths have the same components, so that `a//b/./c/` equals
// `a/b/c`; a root, or a leading `.`, is a component.
@(require_results)
path_equal :: proc(a, b: string) -> bool {
	leading_dot :: proc(path: string) -> bool {
		return path == "." || strings.has_prefix(path, "./")
	}
	if strings.has_prefix(a, "/") != strings.has_prefix(b, "/") || leading_dot(a) != leading_dot(b) {
		return false
	}
	rest_a, rest_b := a, b
	for {
		part_a, more_a := path_component_next(&rest_a)
		part_b, more_b := path_component_next(&rest_b)
		if more_a != more_b || part_a != part_b {
			return false
		}
		if !more_a {
			return true
		}
	}
}

// The next name in what is left of a path, which it advances past it. The root,
// and every `.`, is left out; `..` is a name. The name is a slice of `rest^`.
//
//	rest := path
//	for part in support.path_component_next(&rest) {..}
path_component_next :: proc(rest: ^string) -> (part: string, ok: bool) {
	for rest^ != "" {
		end := strings.index_byte(rest^, '/')
		part = rest^ if end < 0 else rest[:end]
		rest^ = "" if end < 0 else rest[end + 1:]
		if part != "" && part != "." {
			return part, true
		}
	}
	return "", false
}

// The file name up to its last dot, all of it when it has no dot or only the
// one it starts with (`.json`, whose `os.stem` is empty); not ok without a file
// name. Returns a slice of `path`.
@(require_results)
path_file_stem :: proc(path: string) -> (stem: string, ok: bool) {
	name := path_file_name(path) or_return
	return name[:path_stem_len(name)], true
}

// What follows the file name's last dot, without the dot, unless it starts the
// name (`os.ext` keeps it, and calls `.json` one). It can be empty (`a.`); not
// ok without one. Returns a slice of `path`.
@(require_results)
path_extension :: proc(path: string) -> (extension: string, ok: bool) {
	name := path_file_name(path) or_return
	stem := path_stem_len(name)
	if stem == len(name) {
		return "", false
	}
	return name[stem + 1:], true
}

// `path` up to the end of its file stem, and `extension`, given without its
// dot; no dot follows for an empty one, and a `path` without a file name is
// only copied. Returns memory from `allocator`.
@(require_results)
path_with_extension :: proc(path, extension: string, allocator := context.allocator) -> string {
	// What is left without the old extension can have another stem: `..a`
	// becomes `..`, which has none.
	old, _ := path_extension(path)
	kept := path[:len(path) - len(old)]
	name, ok := path_file_name(kept)
	if !ok {
		return strings.clone(kept, allocator)
	}
	// `name` is a slice of `kept`.
	start := int(uintptr(raw_data(name)) - uintptr(raw_data(kept)))
	until_stem := kept[:start + path_stem_len(name)]
	if extension == "" {
		return strings.clone(until_stem, allocator)
	}
	return strings.concatenate({until_stem, ".", extension}, allocator)
}

// `path` without the `/` and `/.` that end it, which are no components; "" for a
// root.
@(private = "file")
path_without_end :: proc(path: string) -> string {
	rest := path
	for {
		rest = strings.trim_right(rest, "/")
		if !strings.has_suffix(rest, "/.") {
			return rest
		}
		rest = rest[:len(rest) - 1]
	}
}

// The length of the stem of the file name `name`.
@(private = "file")
path_stem_len :: proc(name: string) -> int {
	dot := strings.last_index_byte(name, '.')
	return dot if dot > 0 else len(name)
}
