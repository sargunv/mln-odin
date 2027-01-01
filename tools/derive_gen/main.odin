/*
derive_gen writes the procs that a type's declaration implies: its wire encoding, the procs of a
style's property set, a layer's paint binders, a uniform block's layout, the names an enum prints
as, and the proc groups that generic code calls for any type.

	derive_gen [--all] [--check] [-r] [-collection:mln=<dir>] <dir>...

Each <dir> is a package directory (with -r, a root whose packages it finds, skipping hidden
directories and `testdata`). It reads the markers and tags below in each `.odin` file of the
package, and writes:

	<file>_derived.odin           beside each file that has a `// derive(..)` marker
	<pkg>_traits_generated.odin   the package's proc groups (`<pkg>` is the directory's own
	                              name: `third_party/rusqlite` -> `rusqlite_traits_generated.odin`)

A derived declaration is written only when something names it: a hand-written file of the
collection, a test's too, or another derived declaration that is written. A file without any is
not written, and such files of its own that nothing generates any more are removed. So a new use
of a derived name needs another run. --all writes every declaration (derive_gen's own fixtures
hold them). A package with an error stops the run, as what its files name isn't known.

Output is deterministic. With --check it writes nothing and fails, naming each file, when any
output is out of date. Errors are `path:line:column: message`, at the marker or field. `mln:`
imports resolve against the collection root (default: the nearest ancestor directory with a
packages.json).

Never edit a generated file: change the declaration and rerun.

# Markers

A marker is a line of the comment block directly above a top-level declaration, the whole line
being the marker (other comment lines may come before or after it):

	// derive(Wire)                          struct, distinct type, enum or union
	// derive(Wire(default_index = 3))       a union whose first variant has the wire index 3
	// derive(Wire(arena))                   a union that is read into memory that is dropped whole
	// derive(Debug)                         enum: <enum>_debug_names
	// derive(Json)                          struct, enum or union that is read from JSON or written as it
	// derive(Json(tag = type))              a union whose JSON says the variant in its member `type`
	// derive(Json(deny_unknown))            a struct that refuses names that it has no field for
	// derive(PropertySet(paint))            paint property set; `layout` for a layout set
	// derive(UniformBlock)                  struct that shaders read as a uniform block
	// derive(PaintPropertyBinders(<type>))  struct of the binders of the paint properties
	                                         `<type>` (at .Possibly_Evaluated)
	// impl(Trait)                           a proc that is one of a proc group
	// impl(Trait, method)                   the same, naming the method explicitly

Several derives share one marker: `// derive(Debug, Wire)`. A marker anywhere else, an unknown
derive, a repeated one, or a malformed list is an error.

A derived type may be `@(private)` (its procs are then `@(private)`), never `@(private = "file")`:
the generated file must see it. In a `#+private file` test file, give it `@(private = "package")`.
A derived type must be declared at file scope, not inside a `when`. The generated file copies
the source's `#+build` lines; a `#+test` source gives a `#+test`, `#+private` derived file. A
derive whose procs a file of the package already declares is an error.

The generated file imports what it names under the alias the package's files import it with
(their import path), naming the alias when they do even if the path implies it; a package that
no file imports gets its `mln:<dir>` default. A file whose
only use of a package is a tag (`wire:"with=mln_wire.pod"`) may import it `@(require)`.

# Struct tags

Tags are Odin struct tags, `key:"value"` pairs; `\"` escapes a quote in a value.

	wire:"skip"                    leave the field out; it reads as its zero value
	wire:"skip,default=p"          leave it out; it reads as `p()`
	wire:"with=p"                  write it with `p_write(&field, w)`, read it with
	                               `field = p_read(type_of(field), r) or_return`; `p` is
	                               qualified when another package owns it: `mln_wire.sorted_map`
	                               An option given twice, and `with` or `default` where it would do
	                               nothing, is an error
	property:"<options>"           a property's options, comma-separated:
	                               a kind (constant, data_driven, integer_zoom, cross_faded,
	                               cross_faded_data_driven, cross_faded_or_data_driven, color_ramp),
	                               name=<style name>, interpolated=true|false, derived_from=<field>,
	                               tokens, overridable, elevation
	default:"<Odin expression>"    a property's default value, of its value type
	attributes:"a,b"               the names of a binder's vertex attributes
	value:"p(<arguments>)"         the proc that returns the address of a binder's value in the
	                               paint properties, without `<properties>_` and the properties
	                               themselves, where that isn't the property of the field's name
	json:"<name>,<options>"        a field's name in JSON, its own when left out, and its options
	json:"-"                       the field isn't in the JSON
	default:"<Odin expression>"    what a field that the JSON leaves out reads as
	debug:"name"                   the name a field prints as, and that of a uniform block's
	                               member in its table, where the field's own name differs (`matrix_`)

# derive(Debug)

An enum's names, as logs, errors and snapshots print them:

	@(rodata)
	<enum>_debug_names := [E]string{..}

A member's name is its own without underscores (`.Top_Left` is "TopLeft"); a line comment
`// debug:"Name"` on the member's line overrides it. The table is `#sparse` when the enum has
explicit values. A flag enum (each value a single bit) whose bits span more than 256 (`1 << 17`)
gets `<enum>_debug_name :: proc "contextless" (e: E) -> string` instead, a switch that returns ""
for a value no member has. A struct or union prints with `fmt`, and has no marker.

# derive(Json)

The procs that write a type as JSON and read it back, with the readers and the serializer of
`mln:third_party/serde_json`:

	<type>_to_json :: proc(self: ^X, s: ^serde_json.Serializer)
	<type>_from_json :: proc(source: serde_json.Source, allocator := context.allocator)
		-> (result: X, err: serde_json.Error)

A document is `serde_json.write_document(&x, x_to_json)` and
`serde_json.read_document(text, x_from_json)`. A read that fails calls the package's `x_destroy`
when it has one. The procs are `@(private)`: a package whose JSON is another's to read gives it a
proc of its own.

A struct is an object of its fields, in their order. A field's type is a bool, an integer, a
float, a string, `serde_json.Value`, a type of this package with such procs (derived, or written
by hand under those names), or a `Maybe`, `^T`, `[dynamic]T`, `[]T` or `[N]T` of these; nil is null.
A stored `runtime.Allocator` isn't in the JSON, and a read sets it. A read refuses an object that
lacks a field, but a `Maybe` is then nil. The options after the name in a field's tag:

	optional       a field that is left out has its zero value; a `[dynamic]T` has the allocator
	omitempty      nil, false, "" or an empty list isn't written
	path           strings that name files, as the errors of a read then say
	flatten        a tagged union, whose members are among the struct's own
	with=<prefix>  `<prefix>_to_json` and `<prefix>_from_json` write and read the value; of a
	               `Maybe` or a list, what is in it

A tag `default:"<expression>"` is what a field that is left out has instead of its zero value.

An enum is the name of its member and a union that of its variant, in lower snake case, or what the
line comment `// json:"name"` on the member or variant says. A union is `#no_nil`, and an object
of the variant's name and value; a variant of an empty struct is its name alone. With `tag = type`
the variants are structs, and the name is the member `type` before the variant's own. A variant is
a struct or `distinct` type `<Union>_<Variant>`, or any other type with a line comment.

# derive(Wire)

The binary encoding of `mln:wire`: a struct's fields in declaration order; a `distinct T`
as `T`; an enum or union as its variant index (`write_tag`) and then the variant's fields.
The index is an enum's declaration order, and a union's variant order, except that
`default_index = k` says that the first variant, the zero value, has the index k. A union variant
whose type is a struct `<Union>_<Variant>` (or
`<Union>_<Variant>(..)`, a polymorphic one) of this package writes its fields; a `distinct T` variant `<Union>_<Variant>` writes as `T`; any other
variant type is the payload itself. A `^T` variant marked `// Owned.` writes `T`, and a read
allocates the box (the union then needs `x_destroy`, which frees it, or the marker
`derive(Wire(arena))`, where the memory of a failed read is dropped whole). A
variant's line comment `// wire:"with=p"` writes and reads it with `p`, as the field tag does.
With `// wire:"when=FEATURE"` the variant is that of a feature, a constant of the package: a build
without it has none to write and refuses its index, and the other variants keep theirs. A
union without `#no_nil` writes a byte first: 0 for nil, 1 before a variant. A
polymorphic union's procs are polymorphic, as a struct's.

Per type `X` it writes `x_write :: proc(self: ^X, w: ^mln_wire.Writer)` and
`x_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == X`
(`$V: typeid/X($P..)` for a polymorphic type), which join the package's `wire_write` and
`wire_read` groups. A field is written by its type:

	[dynamic]T, []T      its length (`write_varint`) and its items
	[N]T                 its items
	Maybe(T)             a byte 0 or 1, then the value
	a type parameter     the package's `wire_write` / `wire_read` group
	bool, u8 .. i64, int, f32, f64, rune, string
	                     `mln_wire.<type>_write` / `_read` (isize: `wire:"with=mln_wire.isize"`)
	pkg.Name             `pkg.name_write` / `pkg.name_read` (another package's type)
	Name                 `name_write` / `name_read`; a local alias is followed to its type
	X(args)              X's procs (a polymorphic type)

A type that a union's impl covers (`# // impl(Trait)` below) is written with that impl. A pointer
or map field needs `with`. A `runtime.Allocator` (or `mem.Allocator`) field
without `with` isn't written and reads as `context.allocator`. When the package declares
`x_destroy`, a read that fails destroys what it read and returns the zero value. A
read starts from `x_default(..)` when that exists: its leading `$T: typeid` parameters take the
type's parameters (named alike when it takes more), and its parameters without a default value
become the read's own, after the reader (a read that needs them isn't reachable through
`wire_read`). From a default, a field whose struct type has proc fields (a container's drop
procs) keeps the default's procs: the read fills a fresh container, copies them,
and destroys the default's container. A generic
type's procs live with the type, so its items reach only the impls its own package's groups
list: a container whose items may be downstream types is written inline, as above.

# derive(PropertySet(paint | layout))

The struct has one parameter, the stage, `$S: <..>Stage = .Transitionable` for paint and
`= .Unevaluated` for layout; each field is
`intrinsics.type_field_type(<..>Of(T) | Map_Of(T) | Unevaluated(T) | Derived(T) | Color_Ramp, <..>STAGE[S])`
with a `default` tag and, optionally, a `property` tag (as style_codegen writes them):

	// derive(PropertySet(paint))
	Circle_Paint_Properties :: struct($S: Stage = .Transitionable) {
		circle_blur: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"0.0"`,
	}

It checks the kinds, options and defaults, and writes for the set:

	<SET>_DEFAULT_<FIELD>   a property's default value, a constant; one that can't be (it owns
	                        memory, or its expression calls a proc) is a proc `<set>_default_<field>`
	<set>_table             the properties' names and kinds, `@(rodata)`; `<set>_table_of(T)`
	                        returns its address to generic code, through the group `<scope>_set_table`
	<set>_field             the field of the property in a slot of the table, to read or to write
	<set>_<step>            `transitioned`, `untransitioned`, `has_transition`, `evaluate`,
	                        `evaluate_with_previous`, `dependencies`, `constants_mask`,
	                        `has_feature_transition` and `same_for_layout` (a paint set's) and
	                        `collect_{global_state,host_function}_refs`
	<set>_write, _read      the wire encoding of the first stage and of .Possibly_Evaluated
	<set>_equal, _clone, _destroy
	                        `clone` and `destroy` take the allocator of the copy last

A proc for several stages is one parametric proc over `S`. The `paint_set_*` / `layout_set_*`
groups hold the sets' procs.

A property's `interpolated` comes from its tag (style_codegen writes it on every property), else
from the `// impl(ValueConverter)` proc `<t>_interpolated` of its value type, whose body must be
`return true` or `return false`: this package's, or for `pkg.T` that package's; a name no local
impl covers (a primitive) also reads the imported packages'. An alias of the package is followed
to its type, `[N]T` reads T's, and a generic impl reads every type its key matches
(`$T: typeid/[dynamic]$E`). A value type with no such impl is an error naming the property.

# derive(UniformBlock)

A `struct #align(16)` whose members are `f32`, `i32`, `u32`, `[2]f32`, `[3]f32`, `[4]f32`,
`[4]u32`, `[16]f32` or `matrix[4, 4]f32`, or `[N][4]f32`. It writes `#assert`s that the shading languages
read each member where it is and that nothing is padding, and `<name>_block`, an `@(rodata)`
`mln_gfx.Block`: the name, size and members that the shader programs and the GPU backends go by.
The asserts are always written.

# derive(PaintPropertyBinders(<props type>[, rows | fixed_rows]))

The struct starts with `features: <..>Row_Features` and
`interleaved_vertex_buffer: <..>Interleaved_Vertex_Buffer`; each other field is a binder with an
`attributes` tag. It derives Wire and writes `make`, `repaint`, `replace_rows`, `vertices`,
`populate`, `write_row`, `feature_state`, `depends_on_feature_state`, `is_dynamic`, `step`,
`uniforms`, `paint`, `bind_paint`, `clone`, `destroy`, and the typed table `<binders>_type` (mln_engine's
`Paint_Binders_Type(B, P)`, `@(private, rodata)`) that generic code reaches them through.

With `rows`, `make` places the numeric and color fields in feature rows of whole texels, through
the binder type's `set_row_field`; where no expression is composite, a row holds one stop per
field, which the further procs `source_rows` and `source_rows_for` tell of the binders and of a
layer's paint values. With `fixed_rows`, `make` reserves both stops of every field
(`set_fixed_row_field`) where one is data-driven, for a layout that fits in a single texel. Either
also writes `row_uniforms`, the properties that a program reads from uniforms for a tile's rows.

# // impl(Trait)

On a proc that generic code calls for any of several types, through a group. The
group is `<trait_snake>_<method>`, or `<method>` when it equals the trait's snake name. The method
is the proc name after its type prefix (`color_interpolate` -> `interpolate`), where the type is
the first parameter's (`^` stripped) or, for a proc taking `$T: typeid` first, the `X` of its
`where T == X` clause or of `$T: typeid/X` (a polymorphic X: Odin matches no concrete type to a
concrete specialization); a `<type>_<trait>_<method>` name drops the trait too.

One proc for several types names them in a union: with

	// impl(Wire)
	style_enum_write :: proc(self: ^$E, w: ^mln_wire.Writer) where intrinsics.type_is_variant_of(Style_Enum, E)

each type of `Style_Enum` has the impl, and the proc is one member of the group.

`impl(Serialize)` names the group `to_json`, and `impl(Deserialize)` the group `from_json`. A group lists this package's impls and derived procs, then the public ones of the
packages its non-test files import (`mln:` or relative), so generic code here reaches upstream
impls; it is written only when this package has a member of its own. Members from `#+test`
files join the group only in test builds (`when ODIN_TEST`). Name the method
(`impl(Trait, method)`) when the prefix rule can't find it. Two impls of one group for one type,
and a declaration named like a group, are errors.

# Names the generated code calls

Generated code calls procs of the packages `mln_wire`, `mln_style`, `mln_engine`, `mln_gfx` and
`serde_json`
(unqualified inside the package itself; the
import path comes from the package's own imports, else `mln:<dir>`). `API_NAMES` in api.odin
lists every one; the packages that own them define them with those names.
*/
package mln_tools_derive_gen

import "core:flags"
import "core:fmt"
import "core:os"

main :: proc() {
	options: Options
	if err := flags.parse(&options, os.args[1:], .Unix); err != nil {
		flags.print_errors(Options, err, "derive_gen", .Unix)
		_, asked := err.(flags.Help_Request)
		os.exit(0 if asked else 2)
	}
	if len(options.overflow) == 0 {
		flags.write_usage(os.to_stream(os.stderr), Options, "derive_gen", .Unix)
		os.exit(2)
	}
	report := run(options.overflow[:], options)
	for d in report.diags {
		fmt.eprintln(diag_string(d))
	}
	for path in report.written {
		fmt.eprintln("* wrote", path)
	}
	for path in report.removed {
		fmt.eprintln("* removed", path)
	}
	for path in report.outdated {
		fmt.eprintln("* outdated:", path)
	}
	if len(report.diags) > 0 || len(report.outdated) > 0 || report.io_failed {
		os.exit(1)
	}
}
