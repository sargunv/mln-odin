package mln_tools_lint

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// A package as packages.json lists it.
Plan_Package :: struct {
	dir:          string, // "engine"
	kind:         string,
	layer:        int,
	rust_sources: []string,
	depends_on:   []string,
	test_only:    []string,
}

Plan :: struct {
	packages: map[string]^Plan_Package, // by dir
}

plan_load :: proc(path: string) -> (plan: Plan, err: string) {
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		return {}, fmt.tprintf("cannot read %s", path)
	}
	entries: []Plan_Package
	if uerr := json.unmarshal(data, &entries); uerr != nil {
		return {}, fmt.tprintf("%s is not a packages.json: %v", path, uerr)
	}
	plan.packages = make(map[string]^Plan_Package)
	for &e in entries {
		plan.packages[e.dir] = &e
	}
	return plan, ""
}

// The packages imported without an alias: they aren't named for a crate.
@(private, rodata)
unaliased_imports := [?]string {
	"support",
	"support/test_host",
	"support/testkit",
	"sys/curl",
	"sys/darwin",
	"sys/dwrite",
	"sys/fontconfig",
	"sys/icu",
	"sys/iphlpapi",
	"sys/jni",
	"sys/platform",
	"sys/sqlite3",
	"sys/winhttp",
	"sys/x11",
}

// The crate name of a package: the alias every import of it takes. A
// third-party package is named for its crate's lib (`third_party/<lib>`);
// another names its lib in parentheses in its first rust_sources entry
// (`crates/core/engine (mln_engine)`). "" when packages.json does not say.
plan_lib_name :: proc(p: ^Plan_Package) -> string {
	if p.kind == "dep" {
		return p.dir[strings.last_index_byte(p.dir, '/') + 1:]
	}
	if len(p.rust_sources) == 0 {
		return ""
	}
	s := p.rust_sources[0]
	open := strings.index_byte(s, '(')
	if open < 0 {
		return ""
	}
	rest := s[open + 1:]
	n := 0
	for n < len(rest) && (rest[n] == '_' || rest[n] >= 'a' && rest[n] <= 'z' || rest[n] >= '0' && rest[n] <= '9') {
		n += 1
	}
	if n == 0 || n == len(rest) {
		return ""
	}
	name := rest[:n]
	switch rest[n] {
	case ')':
		return name
	case ' ', ',', ':', ';':
		if strings.has_prefix(name, "mln_") || strings.has_prefix(name, "maplibre_") {
			return name
		}
	}
	return ""
}

// One row of the names table.
Name_Row :: struct {
	file:    string, // the Odin file's name
	dropped: bool,
}

// What the names table says about one package.
Names_Package :: struct {
	// Identifier → its rows.
	idents: map[string][dynamic]Name_Row,
	// The files with a live row of any kind: the files the names table covers.
	// A package with none is not covered at all.
	files:  map[string]struct{},
}

// The names table: package dir → what it says about the package.
Names :: struct {
	dirs: map[string]^Names_Package,
}

names_load :: proc(path: string) -> (names: Names, err: string) {
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		return {}, fmt.tprintf("cannot read %s", path)
	}
	names.dirs = make(map[string]^Names_Package)
	Column :: enum u8 {
		Odin_Dir,
		Odin_File,
		Odin_Ident,
		Origin,
	}
	columns := [Column]string {
		.Odin_Dir   = "odin_dir",
		.Odin_File  = "odin_file",
		.Odin_Ident = "odin_ident",
		.Origin     = "origin",
	}
	index: [Column]int
	width := 0 // the header's number of columns, 0 before it
	for line in strings.split_lines(string(data)) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		cells := strings.split(line, "\t")
		if width == 0 {
			for name, c in columns {
				found: bool
				index[c], found = slice.linear_search(cells, name)
				if !found {
					return {}, fmt.tprintf("%s has no column %s", path, name)
				}
			}
			width = len(cells)
			continue
		}
		if len(cells) != width {
			return {}, fmt.tprintf("%s: a row of %d columns, not %d: %s", path, len(cells), width, line)
		}
		file, ident := cells[index[.Odin_File]], cells[index[.Odin_Ident]]
		if ident == "" || ident == "-" {
			continue
		}
		pkg := names.dirs[cells[index[.Odin_Dir]]]
		if pkg == nil {
			pkg = new(Names_Package)
			pkg.idents = make(map[string][dynamic]Name_Row)
			pkg.files = make(map[string]struct{})
			names.dirs[cells[index[.Odin_Dir]]] = pkg
		}
		dropped := strings.has_prefix(cells[index[.Origin]], "dropped")
		if !dropped && file != "" && file != "-" {
			pkg.files[file] = {}
		}
		rows := pkg.idents[ident] or_else make([dynamic]Name_Row)
		append(&rows, Name_Row{file = file, dropped = dropped})
		pkg.idents[ident] = rows
	}
	return names, ""
}
