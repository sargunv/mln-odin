package mln_support

import "core:strings"

// What separates the components of a path. Procedures that make a path write `/`,
// which Windows takes too.
@(private = "file")
SEPARATORS :: `/\` when ODIN_OS == .Windows else "/"

@(private = "file")
is_separator :: proc "contextless" (character: byte) -> bool {
	return character == '/' || ODIN_OS == .Windows && character == '\\'
}

// The start of a path that is no component: `/`. On Windows also a drive, as `C:/`
// or `C:`, and the name of a share, as `//server/share/`; `/` is there the root of
// the current drive. "" for a path without one. Returns a slice of `path`.
@(require_results)
path_root :: proc(path: string) -> string {
	when ODIN_OS == .Windows {
		if len(path) >= 2 && path[1] == ':' && (path[0] | 0x20) >= 'a' && (path[0] | 0x20) <= 'z' {
			return path[:3] if len(path) > 2 && is_separator(path[2]) else path[:2]
		}
		if len(path) > 2 && is_separator(path[0]) && is_separator(path[1]) {
			// The names of a server and a share, `\\?\C:\` reads as such, too. Without
			// both, the path has only the root `/`.
			server := strings.index_any(path[2:], SEPARATORS)
			share := path[2 + server + 1:] if server > 0 else ""
			if share != "" && !is_separator(share[0]) {
				end := strings.index_any(share, SEPARATORS)
				return path if end < 0 else path[:len(path) - len(share) + end + 1]
			}
		}
	}
	return path[:1] if path != "" && is_separator(path[0]) else ""
}

// Whether the path names the same file whatever the current directory is, and on
// Windows the current drive.
@(require_results)
path_is_absolute :: proc(path: string) -> bool {
	root := path_root(path)
	when ODIN_OS == .Windows {
		return len(root) > 2
	} else {
		return root != ""
	}
}

// Joins two paths without normalizing them, as core:path/filepath's `join`
// would. `component` replaces `base` when it has a root, else follows it after
// a `/`, unless `base` is empty or already ends with one. `a//` and `b` give
// `a//b`, `/x` and `../y` give `/x/../y`, and an empty `component` still adds
// the separator: `a/`. Returns memory from `allocator`.
path_join :: proc(base, component: string, allocator := context.allocator) -> string {
	if path_root(component) != "" {
		return strings.clone(component, allocator)
	}
	if base != "" && !is_separator(base[len(base) - 1]) {
		return strings.concatenate({base, "/", component}, allocator)
	}
	return strings.concatenate({base, component}, allocator)
}

// The last component, whatever `/` and `/.` follow it; not ok when that is a
// root, `.` or `..`, or `path` is empty (`os.base` gives those back). Returns a
// slice of `path`.
@(require_results)
path_file_name :: proc(path: string) -> (name: string, ok: bool) {
	rest := path_without_end(path)
	name = rest[max(strings.last_index_any(rest, SEPARATORS) + 1, min(len(path_root(path)), len(rest))):]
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
	root := path_root(path)
	rest := path_without_end(path)
	if len(rest) <= len(strings.trim_right(root, SEPARATORS)) {
		return "", false
	}
	parent = path_without_end(rest[:strings.last_index_any(rest, SEPARATORS) + 1])
	return parent if len(parent) > len(root) else root, true
}

// Whether two paths have the same components, so that `a//b/./c/` equals
// `a/b/c`; a root, or a leading `.`, is a component. Case matters, also where the
// system ignores it.
@(require_results)
path_equal :: proc(a, b: string) -> bool {
	leading_dot :: proc(path: string) -> bool {
		return path == "." || len(path) > 1 && path[0] == '.' && is_separator(path[1])
	}
	root_a, root_b := path_root(a), path_root(b)
	if len(root_a) != len(root_b) || leading_dot(a) != leading_dot(b) {
		return false
	}
	for i in 0 ..< len(root_a) {
		if root_a[i] != root_b[i] && !(is_separator(root_a[i]) && is_separator(root_b[i])) {
			return false
		}
	}
	rest_a, rest_b := a[len(root_a):], b[len(root_b):]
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
		end := strings.index_any(rest^, SEPARATORS)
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
		rest = strings.trim_right(rest, SEPARATORS)
		if len(rest) < 2 || rest[len(rest) - 1] != '.' || !is_separator(rest[len(rest) - 2]) {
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
