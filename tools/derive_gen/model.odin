package mln_tools_derive_gen

// The generator's model of a package, its files, the declarations that
// carry markers, and the trait impls that become proc groups.

import "core:odin/ast"
import "core:odin/tokenizer"

// The command line, in core:flags's Unix style, whose flags may start with one
// dash too.
Options :: struct {
	check:      bool `usage:"Write nothing, and fail on a file that is out of date."`,
	all:        bool `usage:"Write each declaration that a derive can write, whether or not the tree names it."`,
	recursive:  bool `args:"name=r" usage:"Take each directory as a root whose packages it finds."`,
	// The directory `mln:` imports resolve against; "" finds it from each package.
	collection: string `args:"name=collection:mln" usage:"The mln collection's root. Default: the nearest directory above with a packages.json."`,
	// core:flags's name for the arguments that no other field takes.
	overflow:   [dynamic]string `usage:"The package directories."`,
}

// A message at a place in a source file.
Diag :: struct {
	path:    string,
	line:    int,
	column:  int,
	message: string,
}

// What a run did, or would do with --check.
Report :: struct {
	diags:     [dynamic]Diag,
	written:   [dynamic]string,
	removed:   [dynamic]string,
	outdated:  [dynamic]string,
	io_failed: bool,
}

// One file the generator writes.
Output :: struct {
	path:    string,
	content: string,
}

Derive :: enum {
	Wire,
	Property_Set,
	Debug,
	Uniform_Block,
	Paint_Property_Binders,
	Json,
}

// The derives, as markers spell them.
@(private)
derive_names := [Derive]string {
	.Wire                   = "Wire",
	.Property_Set           = "PropertySet",
	.Debug                  = "Debug",
	.Uniform_Block          = "UniformBlock",
	.Paint_Property_Binders = "PaintPropertyBinders",
	.Json                   = "Json",
}

Visibility :: enum {
	Public,
	Package,
	File,
}

Scope :: enum {
	Paint,
	Layout,
}

Import :: struct {
	alias:    string,
	path:     string, // as written, without quotes: "mln:style", "core:fmt"
	pos:      tokenizer.Pos,
	// The import names its alias (`import font_types "mln:third_party/font_types"`).
	explicit: bool,
}

Source :: struct {
	path:       string,
	name:       string, // base name
	src:        string,
	file:       ^ast.File,
	is_test:    bool,
	visibility: Visibility, // from `#+private`
	build_tags: [dynamic]string, // `#+build ..` lines, verbatim
	imports:    [dynamic]Import,
	derived:    [dynamic]^Type_Decl, // in declaration order
}

// A top-level declaration of a type (or anything named that a field may refer to).
Type_Decl :: struct {
	name:              string,
	source:            ^Source,
	decl:              ^ast.Value_Decl,
	value:             ^ast.Expr,
	visibility:        Visibility,
	pos:               tokenizer.Pos,
	derives:           bit_set[Derive],
	marker_pos:        tokenizer.Pos,
	// Wire(default_index = k): the wire index of a union's first variant.
	default_index:     int,
	// Wire(arena): a union that is read into memory that is dropped whole.
	wire_arena:        bool,
	// PropertySet(paint | layout).
	scope:             Maybe(Scope),
	// PaintPropertyBinders(<type>, <format>): the paint properties' type, as
	// written, and how a record of their values is laid out.
	binders_props:     string,
	binders_format:    Binders_Format,
	// Json(tag = <member>): the member that holds a union's variant.
	json_tag:          string,
	// Json(deny_unknown): a member that no field has is an error.
	json_deny_unknown: bool,
}

// How a record of a binder set's values is laid out.
Binders_Format :: enum {
	// Of the data-driven values, one after another, for vertex attributes.
	Vertices,
	// `rows`: of the data-driven values, for numeric and color fields indexed by
	// feature. A layer with no composite expression stores just one stop per
	// field.
	Rows,
	// `fixed_rows`: of every value, for a layout that fits in a single texel.
	Fixed_Rows,
}

// A member of a proc group: an impl of one method of a trait.
Impl :: struct {
	group:        string,
	name:         string, // the proc
	type_key:     string, // the implementing type, for duplicate checks
	for_variants: bool, // the type is a union, and the impl is for each of its types
}

// A group and a type that one of its members takes.
Impl_Key :: struct {
	group, type: string,
}

Package :: struct {
	dir:             string,
	clause:          string,
	sources:         [dynamic]^Source,
	// Every top-level declaration by name, hand-written files only: the one that the whole package
	// sees where there is one, then, along `hidden`, the file-private ones that share its name.
	decls:           map[string]^Top_Decl,
	types:           map[string]^Type_Decl,
	impls:           [dynamic]Impl, // from `// impl(..)` markers
	union_impls:     map[Impl_Key]string, // the procs for each of a union's types, by the type
	// `<t>_interpolated` constants of `// impl(ValueConverter)` procs, by `t`'s type text.
	interpolated:    map[string]bool,
	diags:           ^[dynamic]Diag,
	root:            string,
	// Packages imported by the hand-written non-test files, scanned for impls (by alias).
	imported:        map[string]^Package,
	// The procs this run generates for the package, by name.
	generated_procs: map[string]bool,
	// A file did not parse, or a declaration of the package clause disagrees.
	parse_failed:    bool,
}

// Any top-level name, with where it is declared and whether it is public.
Top_Decl :: struct {
	name:       string,
	source:     ^Source,
	pos:        tokenizer.Pos,
	visibility: Visibility,
	is_proc:    bool,
	value:      ^ast.Expr, // nil when not a single-valued declaration
	hidden:     ^Top_Decl, // the next file-private declaration of this name; nil at the end
}
