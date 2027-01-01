#+test
#+private file
package mln_tools_derive_gen

// The fixtures' generated files are derive_gen's golden outputs, and they
// compile here (this package imports the fixtures) and round-trip; malformed
// markers and property sets are errors at their place.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import mln_builtins "testdata/builtins"
import mln_engine "testdata/engine"
import mln_gfx "testdata/gfx"
import mln_style "testdata/style"
import mln_wire "testdata/wire"

FIXTURES :: []string{"builtins", "engine", "gfx", "json", "style", "wire"}

// Runs `body` with every allocation in one arena, freed after it: the generator allocates
// freely and never frees (a run is one process).
in_arena :: proc(body: proc(data: ^$D), data: ^D) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	context.allocator = mem.dynamic_arena_allocator(&arena)
	context.temp_allocator = context.allocator
	body(data)
}

@(test)
port__derive_gen__fixtures_are_up_to_date :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			dirs: [dynamic]string
			for name in FIXTURES {
				append(&dirs, testkit.package_file(strings.concatenate({"testdata/", name})))
			}
			report := run(dirs[:], {check = true, all = true})
			for d in report.diags {
				testing.expectf(t, false, "%s", diag_string(d))
			}
			for path in report.outdated {
				testing.expectf(t, false, "outdated: %s (rerun derive_gen on the fixtures)", path)
			}
			testing.expect_value(t, report.io_failed, false)
		}, t)
}

@(test)
port__derive_gen__a_run_writes_the_same_bytes_each_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			dir := testkit.package_file("testdata/style")
			absolute, _ := absolute_path(dir)
			inputs, _, read_ok := read_package_inputs(absolute, &[dynamic]Diag{})
			testing.expect(t, read_ok)
			outputs: [2][]Output
			for &out in outputs {
				cache: map[string]^Package
				diags: [dynamic]Diag
				ok: bool
				out, ok = generate_package(absolute, inputs[:], "", &cache, &diags)
				testing.expect(t, ok)
			}
			testing.expect_value(t, len(outputs[0]), len(outputs[1]))
			for i in 0 ..< min(len(outputs[0]), len(outputs[1])) {
				testing.expect_value(t, outputs[0][i].path, outputs[1][i].path)
				testing.expect(t, outputs[0][i].content == outputs[1][i].content, outputs[0][i].path)
			}
		}, t)
}

@(test)
port__derive_gen__check_reports_what_a_run_would_write_and_remove :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	Ctx :: struct {
		t:   ^testing.T,
		dir: string,
	}
	ctx := Ctx{t, dir}
	in_arena(
		proc(ctx: ^Ctx) {
			t := ctx.t
			source := join(ctx.dir, "kinds.odin")
			derived := join(ctx.dir, "kinds_derived.odin")
			hand := join(ctx.dir, "hand_derived.odin")
			testing.expect(
				t,
				os.write_entire_file(source, "package mln_kinds\n\n// derive(Debug)\nKind :: enum {\n\tA,\n}\n") ==
				nil,
			)
			testing.expect(t, os.write_entire_file(hand, "package mln_kinds\n") == nil)

			report := run({ctx.dir}, {check = true, all = true})
			testing.expect_value(t, len(report.diags), 0)
			testing.expectf(
				t,
				len(report.outdated) == 1 && base_name(report.outdated[0]) == "kinds_derived.odin",
				"outdated: %v, diags: %v",
				report.outdated,
				report.diags,
			)
			testing.expect(t, !os.exists(derived))

			report = run({ctx.dir}, {all = true})
			testing.expect(t, len(report.written) == 1 && base_name(report.written[0]) == "kinds_derived.odin")
			report = run({ctx.dir}, {check = true, all = true})
			testing.expect_value(t, len(report.outdated), 0)

			testing.expect(t, os.write_entire_file(source, "package mln_kinds\n\nKind :: enum {\n\tA,\n}\n") == nil)
			report = run({ctx.dir}, {check = true, all = true})
			testing.expect(t, len(report.outdated) == 1 && base_name(report.outdated[0]) == "kinds_derived.odin")
			report = run({ctx.dir}, {all = true})
			testing.expect(t, len(report.removed) == 1 && base_name(report.removed[0]) == "kinds_derived.odin")
			testing.expect(t, !os.exists(derived))
			// A file of that name that this tool didn't write stays.
			testing.expect(t, os.exists(hand))
		},
		&ctx,
	)
}

@(test)
port__derive_gen__the_groups_file_is_named_for_the_package_directory :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	Ctx :: struct {
		t:   ^testing.T,
		dir: string,
	}
	ctx := Ctx{t, dir}
	in_arena(
		proc(ctx: ^Ctx) {
			t := ctx.t
			// A package whose clause (`mln_third_party_sizes`) is longer than its directory's name.
			pkg_dir := join(join(ctx.dir, "third_party"), "sizes")
			testing.expect(t, os.make_directory_all(pkg_dir) == nil)
			source := "package mln_third_party_sizes\n\n// impl(Sized)\nint_size :: proc(x: int) -> int {\n\treturn 8\n}\n"
			testing.expect(t, os.write_entire_file(join(pkg_dir, "sizes.odin"), source) == nil)

			report := run({pkg_dir}, {all = true})
			testing.expectf(t, len(report.diags) == 0, "diags: %v", report.diags)
			testing.expectf(
				t,
				len(report.written) == 1 && base_name(report.written[0]) == "sizes_traits_generated.odin",
				"written: %v",
				report.written,
			)
			report = run({pkg_dir}, {check = true, all = true})
			testing.expect_value(t, len(report.outdated), 0)
		},
		&ctx,
	)
}

@(test)
port__derive_gen__the_groups_file_imports_a_package_as_its_package_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	Ctx :: struct {
		t:   ^testing.T,
		dir: string,
	}
	ctx := Ctx{t, dir}
	in_arena(
		proc(ctx: ^Ctx) {
			t := ctx.t
			types := join(ctx.dir, "types")
			fonts := join(ctx.dir, "fonts")
			testing.expect(t, os.make_directory_all(types) == nil)
			testing.expect(t, os.make_directory_all(fonts) == nil)
			types_src := "package mln_types\n\nTag :: struct {}\n\n// impl(Serialize)\ntag_to_json :: proc(self: ^Tag, b: ^int) {}\n"
			testing.expect(t, os.write_entire_file(join(types, "types.odin"), types_src) == nil)
			// An alias that the import's path would give it anyway, named all the same.
			fonts_src := "package mln_fonts\n\nimport types \"../types\"\n\nGlyph :: struct {\n\ttag: types.Tag,\n}\n\n// impl(Serialize)\nglyph_to_json :: proc(self: ^Glyph, b: ^int) {}\n"
			testing.expect(t, os.write_entire_file(join(fonts, "fonts.odin"), fonts_src) == nil)

			report := run({fonts}, {all = true})
			testing.expectf(t, len(report.diags) == 0, "diags: %v", report.diags)
			content, read_err := os.read_entire_file(join(fonts, "fonts_traits_generated.odin"), context.allocator)
			testing.expect(t, read_err == nil)
			text := string(content)
			testing.expectf(t, strings.contains(text, "\nimport types \"../types\"\n"), "got:\n%s", text)
			testing.expectf(t, strings.contains(text, "\n\ttypes.tag_to_json,\n"), "got:\n%s", text)
		},
		&ctx,
	)
}

// The diagnostics of a package of one file, `/neg/neg.odin`, with `src`.
diagnose :: proc(src: string) -> []Diag {
	cache: map[string]^Package
	diags: [dynamic]Diag
	_, _ = generate_package("/neg", {{"/neg/neg.odin", src}}, "", &cache, &diags)
	return diags[:]
}

// The lines before each property set case: the names it uses.
SET_HEADER :: `package mln_style

import "base:intrinsics"

// impl(ValueConverter)
f32_interpolated :: proc($T: typeid) -> bool where T == f32 {
	return true
}
`

SET_HEADER_LINES :: 8

// Expects that `src` (after SET_HEADER when `set`) is an error at `line` of `src`, with
// `message`.
expect_error :: proc(t: ^testing.T, src: string, line: int, message: string, set := true, loc := #caller_location) {
	Ctx :: struct {
		t:       ^testing.T,
		src:     string,
		line:    int,
		message: string,
		loc:     ^runtime.Source_Code_Location,
	}
	caller := loc
	ctx := Ctx{t, src, set ? line + SET_HEADER_LINES : line, message, &caller}
	if set {
		ctx.src = strings.concatenate({SET_HEADER, src}, context.temp_allocator)
	}
	in_arena(proc(ctx: ^Ctx) {
			diags := diagnose(ctx.src)
			found := false
			for d in diags {
				found ||= d.path == "/neg/neg.odin" && d.line == ctx.line && d.message == ctx.message
			}
			if !found {
				got := strings.builder_make()
				for d in diags {
					fmt.sbprintf(&got, "\n\t%d: %s", d.line, d.message)
				}
				testing.expectf(
					ctx.t,
					false,
					"expected %d: %s; got:%s",
					ctx.line,
					ctx.message,
					strings.to_string(got),
					loc = ctx.loc^,
				)
			}
		}, &ctx)
}

PAINT_OPEN :: "// derive(PropertySet(paint))\nPaint :: struct($S: Stage = .Transitionable) {\n"

@(test)
port__derive_gen__a_derived_value_in_the_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\twidth: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"data_driven\" default:\"1.0\"`,\n\tfloor_width: intrinsics.type_field_type(Derived(f32), STAGE[S]) `property:\"integer_zoom,derived_from=width,name=floor-width\" default:\"1.0\"`,\n}\n",
		4,
		"a derived value isn't a style property: it has no `name`, `interpolated`, `tokens`, `overridable` or `elevation`",
	)
}

@(test)
port__derive_gen__a_stage_type_it_doesnt_know :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN + "\topacity: intrinsics.type_field_type(Other(f32), STAGE[S]) `default:\"1.0\"`,\n}\n",
		3,
		"expected `type_field_type(Of(T), STAGE[S])`, `Map_Of(T)`, `Unevaluated(T)`, `Color_Ramp` or `Derived(T)` in place of `Of(T)`",
	)
}

@(test)
port__derive_gen__color_ramp_not_a_color_ramp_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\tgradient: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"color_ramp\" default:\"0.0\"`,\n}\n",
		3,
		"a `color_ramp` property is a `Color_Ramp` field",
	)
}

@(test)
port__derive_gen__color_ramp_of_another_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\tgradient: intrinsics.type_field_type(Color_Ramp, STAGE[S]) `property:\"data_driven\" default:\"Color{}\"`,\n}\n",
		3,
		"a `Color_Ramp` field is a `color_ramp` property",
	)
}

@(test)
port__derive_gen__derived_from_a_derived_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\twidth: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"data_driven\" default:\"1.0\"`,\n\ta: intrinsics.type_field_type(Derived(f32), STAGE[S]) `property:\"derived_from=width\" default:\"1.0\"`,\n\tb: intrinsics.type_field_type(Derived(f32), STAGE[S]) `property:\"derived_from=a\" default:\"1.0\"`,\n}\n",
		5,
		"a value is derived from an `Of(T)` field",
	)
}

@(test)
port__derive_gen__derived_from_a_missing_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\twidth: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"data_driven\" default:\"1.0\"`,\n\tfloor_width: intrinsics.type_field_type(Derived(f32), STAGE[S]) `property:\"derived_from=widht\" default:\"1.0\"`,\n}\n",
		4,
		"no field `widht` in this set",
	)
}

@(test)
port__derive_gen__derived_from_another_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\tcolor: intrinsics.type_field_type(Of(Color), STAGE[S]) `property:\"data_driven,interpolated=true\" default:\"Color{}\"`,\n\tfloor_width: intrinsics.type_field_type(Derived(f32), STAGE[S]) `property:\"integer_zoom,derived_from=color\" default:\"1.0\"`,\n}\n",
		4,
		"`floor_width` is a `f32` derived from `color`, a `Color`: a derived value has its source's type",
	)
}

@(test)
port__derive_gen__derived_from_on_a_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\twidth: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"data_driven\" default:\"1.0\"`,\n\tother: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"derived_from=width\" default:\"1.0\"`,\n}\n",
		4,
		"only a `Derived(T)` field is derived from another",
	)
}

@(test)
port__derive_gen__derived_without_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\tfloor_width: intrinsics.type_field_type(Derived(f32), STAGE[S]) `property:\"integer_zoom\" default:\"1.0\"`,\n}\n",
		3,
		"a `Derived(T)` field needs `derived_from=..`",
	)
}

@(test)
port__derive_gen__field_not_a_stage :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN + "\topacity: f32 `default:\"1.0\"`,\n}\n",
		3,
		"expected `type_field_type(Of(T), STAGE[S])`, `Map_Of(T)`, `Unevaluated(T)`, `Color_Ramp` or `Derived(T)` in place of `Of(T)`",
	)
}

@(test)
port__derive_gen__interpolated_not_a_bool :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"interpolated=yes\" default:\"1.0\"`,\n}\n",
		3,
		"expected `interpolated=true` or `interpolated=false`",
	)
}

@(test)
port__derive_gen__layout_color_ramp :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(layout))\nLayout :: struct($S: Stage = .Unevaluated) {\n\tgradient: intrinsics.type_field_type(Color_Ramp, STAGE[S]) `default:\"Color{}\"`,\n}\n",
		3,
		"a layout set has no `Color_Ramp` field",
	)
}

@(test)
port__derive_gen__layout_derived :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(layout))\nLayout :: struct($S: Stage = .Unevaluated) {\n\tsort_key: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"0.0\"`,\n\tkey: intrinsics.type_field_type(Derived(f32), STAGE[S]) `property:\"derived_from=sort_key\" default:\"0.0\"`,\n}\n",
		4,
		"a layout set has no `Derived(T)` field",
	)
}

@(test)
port__derive_gen__missing_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN + "\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"data_driven\"`,\n}\n",
		3,
		"a property needs a `default` tag",
	)
}

@(test)
port__derive_gen__missing_scope :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet)\nPaint :: struct($S: Stage = .Transitionable) {\n\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\"`,\n}\n",
		2,
		"a property set needs `derive(PropertySet(paint))` or `derive(PropertySet(layout))`",
	)
}

@(test)
port__derive_gen__missing_stage_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(paint))\nPaint :: struct($S: Stage) {\n\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\"`,\n}\n",
		2,
		"a paint set's stage parameter needs a default: `($S: Stage = .Transitionable)`",
	)
}

@(test)
port__derive_gen__no_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(t, PAINT_OPEN + "}\n", 2, "a property set has at least one property")
}

@(test)
port__derive_gen__no_stage_parameter :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(paint))\nPaint :: struct {\n\topacity: f32 `default:\"1.0\"`,\n}\n",
		2,
		"a property set has one parameter, the stage: `($S: Stage = .Transitionable)` for paint or `($S: Stage = .Unevaluated)` for layout",
	)
}

@(test)
port__derive_gen__not_a_struct :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(t, "// derive(PropertySet(paint))\nPaint :: enum {\n\tA,\n}\n", 2, "a property set is a struct")
}

@(test)
port__derive_gen__of_without_a_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN + "\topacity: intrinsics.type_field_type(Of, STAGE[S]) `default:\"1.0\"`,\n}\n",
		3,
		"expected `type_field_type(Of(T), STAGE[S])`, `Map_Of(T)`, `Unevaluated(T)`, `Color_Ramp` or `Derived(T)` in place of `Of(T)`",
	)
}

@(test)
port__derive_gen__paint_unevaluated :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN + "\topacity: intrinsics.type_field_type(Unevaluated(f32), STAGE[S]) `default:\"1.0\"`,\n}\n",
		3,
		"a paint set has no `Unevaluated(T)` field",
	)
}

// `count` properties named `p<i>`, data-driven when `data_driven`.
many_properties :: proc(count: int, data_driven: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, PAINT_OPEN)
	for i in 0 ..< count {
		fmt.sbprintf(
			&b,
			"\tp%d: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"%s\" default:\"0.0\"`,\n",
			i,
			data_driven ? "data_driven" : "constant",
		)
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

@(test)
port__derive_gen__too_many_data_driven :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(t, many_properties(65, true), 3 + 64, "a property set has at most 64 data-driven properties")
}

@(test)
port__derive_gen__too_many_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(t, many_properties(257, false), 3 + 256, "a property set has at most 256 properties")
}

@(test)
port__derive_gen__transition_name_collision :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\twidth: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\"`,\n\twidth_transition: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\"`,\n}\n",
		4,
		"property `width-transition` collides with `width`'s transition",
	)
}

@(test)
port__derive_gen__two_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\" default:\"2.0\"`,\n}\n",
		3,
		"a second `default`",
	)
}

@(test)
port__derive_gen__two_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"tokens,overridable,tokens\" default:\"1.0\"`,\n}\n",
		3,
		"a second `tokens`",
	)
}

@(test)
port__derive_gen__two_kinds :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"data_driven,constant\" default:\"1.0\"`,\n}\n",
		3,
		"a second kind",
	)
}

@(test)
port__derive_gen__two_parameters :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(paint))\nPaint :: struct($S: Stage = .Transitionable, $T: typeid) {\n\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\"`,\n}\n",
		2,
		"a property set has one parameter, the stage: `($S: Stage = .Transitionable)` for paint or `($S: Stage = .Unevaluated)` for layout",
	)
}

@(test)
port__derive_gen__two_properties_named_alike :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\"`,\n\tother: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"name=opacity\" default:\"1.0\"`,\n}\n",
		4,
		"a second property named `opacity`",
	)
}

@(test)
port__derive_gen__two_scopes :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(paint, layout))\nPaint :: struct($S: Stage = .Transitionable) {\n\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\"`,\n}\n",
		1,
		"a second `paint` or `layout`",
	)
}

@(test)
port__derive_gen__unevaluated_data_driven :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(layout))\nLayout :: struct($S: Stage = .Unevaluated) {\n\tkey: intrinsics.type_field_type(Unevaluated(f32), STAGE[S]) `property:\"data_driven\" default:\"0.0\"`,\n}\n",
		3,
		"an `Unevaluated(T)` field is a `constant` property",
	)
}

@(test)
port__derive_gen__unknown_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN +
		"\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:\"data_drivn\" default:\"1.0\"`,\n}\n",
		3,
		"unknown property option `data_drivn`: expected `name=..`, `interpolated=..`, `derived_from=..`, `tokens`, `overridable`, `elevation` or a kind: `constant`, `data_driven`, `integer_zoom`, `cross_faded`, `cross_faded_data_driven`, `cross_faded_or_data_driven` or `color_ramp`",
	)
}

@(test)
port__derive_gen__unknown_set_attribute :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(paint, layer))\nPaint :: struct($S: Stage = .Transitionable) {\n\topacity: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"1.0\"`,\n}\n",
		1,
		"expected `paint` or `layout`, not `layer`",
	)
}

@(test)
port__derive_gen__wrong_stage_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"// derive(PropertySet(layout))\nLayout :: struct($S: Stage = .Transitionable) {\n\tkey: intrinsics.type_field_type(Of(f32), STAGE[S]) `default:\"0.0\"`,\n}\n",
		2,
		"a layout set's stage parameter defaults to `.Unevaluated`",
	)
}

@(test)
port__derive_gen__a_type_without_json_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := []struct {
		src:     string,
		line:    int,
		message: string,
	} {
		{
			"// derive(Json)\nX :: struct {\n\ta: map[string]int,\n}\n",
			3,
			"no JSON for `map[string]int`: use `json:\",with=<prefix>\"`",
		},
		{
			"// derive(Json)\nX :: struct {\n\ta: int `json:\"b,nullable\"`,\n}\n",
			3,
			"expected `json:\"<name>\"` with `optional`, `omitempty`, `path`, `flatten` or `with=<prefix>` after it, not `nullable`",
		},
		{
			"// derive(Json)\nX :: struct {\n\ta: int `json:\",omitempty\"`,\n}\n",
			3,
			"`omitempty` is for a `Maybe`, a bool, a string or a list",
		},
		{
			"// derive(Json)\nX :: struct {\n\ta: int `json:\",flatten\"`,\n}\n",
			3,
			"only a tagged union of this package is flattened",
		},
		{"// derive(Json(tag = type))\nX :: struct {\n\ta: int,\n}\n", 1, "`Json(tag = <name>)` is for a union"},
		{"// derive(Json)\nX :: distinct int\n", 1, "`derive(Json)` is for a struct, an enum or a union"},
		{
			"// derive(Json)\nX :: union {\n\tint, // json:\"n\"\n}\n",
			1,
			"a `derive(Json)` union is `#no_nil`, and not polymorphic",
		},
		{
			"// derive(Json)\nX :: union #no_nil {\n\tint,\n}\n",
			3,
			"name this variant with a line comment, `// json:\"name\"`",
		},
		{
			"// derive(Json(tag = type))\nX :: union #no_nil {\n\tint, // json:\"n\"\n}\n",
			1,
			"every variant of a tagged union is a struct with fields",
		},
		{
			"// derive(Json)\nX :: struct {\n\ta: int,\n}\n\n@(private = \"file\")\nx_destroy :: proc(self: ^X) {}\n",
			7,
			"the derived code of `X` calls `x_destroy`, which can't be `@(private = \"file\")`: use `@(private)`",
		},
	}
	for c in cases {
		src := strings.concatenate({"package p\n\n", c.src}, context.temp_allocator)
		expect_error(t, src, c.line + 2, c.message, set = false)
	}
}

@(test)
port__derive_gen__an_uninterpolatable_value_type_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		PAINT_OPEN + "\tanchor: intrinsics.type_field_type(Of(Anchor), STAGE[S]) `default:\".Map\"`,\n}\n",
		3,
		"can't tell whether `anchor` interpolates: no `// impl(ValueConverter)` proc `<t>_interpolated` of `Anchor` returns a constant here or in an imported package; give `interpolated=true` or `interpolated=false`",
	)
}

@(test)
port__derive_gen__a_marker_not_above_a_declaration_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\nf :: proc() {\n\t// derive(Wire)\n\tx := 1\n\t_ = x\n}\n",
		4,
		"`derive(Wire)` is a marker only in the comment block directly above a top-level declaration",
		set = false,
	)
}

@(test)
port__derive_gen__a_malformed_marker_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Wire\nX :: struct {}\n",
		3,
		"malformed marker `derive(Wire`: expected `derive(Name, ..)`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire, Serde)\nX :: struct {}\n",
		3,
		"unknown derive `Serde`: expected `Wire`, `PropertySet`, `Debug`, `UniformBlock` or `PaintPropertyBinders`",
		set = false,
	)
	expect_error(t, "package p\n\n// derive(Wire, Wire)\nX :: struct {}\n", 3, "a second `Wire`", set = false)
	expect_error(
		t,
		"package p\n\n// impl(Interpolate)\nf32_interpolate :: struct {}\n",
		3,
		"`impl(..)` marks a proc",
		set = false,
	)
}

@(test)
port__derive_gen__a_comment_that_goes_on_after_a_marker_is_prose :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			diags := diagnose("package p\n\n// derive(Wire): writes this type, as Rust's does.\nX :: struct {}\n")
			testing.expect_value(t, len(diags), 0)
		}, t)
}

@(test)
port__derive_gen__a_marker_in_a_when_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\nwhen ODIN_OS == .Darwin {\n\t// derive(Wire)\n\tX :: struct {}\n}\n",
		4,
		"a marker can't be inside a `when`: move the declaration to file scope (a gated file uses `#+build`)",
		set = false,
	)
}

@(test)
port__derive_gen__a_file_private_derived_type_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\n@(private = \"file\")\nX :: struct {}\n",
		5,
		"a derived type can't be `@(private = \"file\")`: the generated file must see it (use `@(private)`)",
		set = false,
	)
}

@(test)
port__derive_gen__a_field_without_a_wire_encoding_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct {\n\tnext: ^X,\n}\n",
		5,
		"a pointer field needs `wire:\"with=..\"`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct {\n\tby_name: map[string]int,\n}\n",
		5,
		"a map field needs `wire:\"with=..\"`, which says the order of its entries",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct {\n\tn: uint,\n}\n",
		5,
		"`uint` has no `Wire` encoding: use `wire:\"with=..\"`",
		set = false,
	)
}

@(test)
tests__field_attributes_without_an_effect_are_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		options, message: string,
	}
	with := "a skipped field isn't written `with` anything"
	default := "only a skipped field reads as a `default`"
	for c in ([]Case{{"with=a,skip", with}, {"skip,default=b,with=a", with}, {"default=b", default}, {"with=a,default=b", default}}) {
		expect_tag_error(t, fmt.tprintf("wire:\"%s\"", c.options), c.message)
	}
}

@(test)
tests__repeated_field_attributes_are_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tag_error(t, "wire:\"with=a,with=b\"", "a second `with` in a `wire` tag")
	expect_tag_error(t, "wire:\"skip,skip\"", "a second `skip` in a `wire` tag")
	expect_tag_error(t, "wire:\"skip,default=a,default=b\"", "a second `default` in a `wire` tag")
	expect_tag_error(t, "wire:\"with=a\" wire:\"with=b\"", "a second `wire` tag")
}

// Expects the error `message` for a field with `tag`.
expect_tag_error :: proc(t: ^testing.T, tag: string, message: string, loc := #caller_location) {
	src := fmt.tprintf("package p\n\n// derive(Wire)\nX :: struct {{\n\tn: int `%s`,\n}}\n", tag)
	expect_error(t, src, 5, message, set = false, loc = loc)
}

@(test)
port__derive_gen__a_bad_wire_tag_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct {\n\tn: int `wire:\"flatten\"`,\n}\n",
		5,
		"expected `wire:\"skip\"`, `wire:\"skip,default=<proc>\"` or `wire:\"with=<prefix>\"`, not `flatten`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct {\n\tn: int `wire:\"skip`,\n}\n",
		5,
		"malformed tag: `wire` has no closing quote",
		set = false,
	)
}

@(test)
port__derive_gen__a_union_default_index_past_its_variants_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Wire(default_index = 2))\nX :: union #no_nil {\n\tbool,\n\tf32,\n}\n",
		3,
		"`default_index = 2` but `X` has 2 variants",
		set = false,
	)
}

@(test)
port__derive_gen__a_bad_union_variant_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: union #no_nil {\n\t^f32,\n}\n\nx_destroy :: proc(x: ^X) {}\n",
		5,
		"a `^T` variant is owned, and marked `// Owned.`; a shared or a borrowed one needs `// wire:\"with=<prefix>\"`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: union #no_nil {\n\t^f32, // Owned.\n}\n",
		5,
		"a union with a `^T` variant needs `x_destroy`, which frees the box a failed read made",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: union #no_nil {\n\tf32, // wire:\"skip\"\n}\n",
		5,
		"a union variant takes `// wire:\"with=<prefix>\"` or `// wire:\"when=<FEATURE>\"`, not `wire:\"skip\"`",
		set = false,
	)
}

@(test)
port__derive_gen__a_union_read_into_an_arena_needs_no_destroy :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			diags := diagnose("package p\n\n// derive(Wire(arena))\nX :: union #no_nil {\n\t^f32, // Owned.\n}\n")
			testing.expect_value(t, len(diags), 0)
		}, t)
}

@(test)
port__derive_gen__a_default_that_a_read_cant_call_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct($T: typeid) {\n\tn: u32,\n}\n\nx_default :: proc() -> X(f32) {\n\treturn {}\n}\n",
		8,
		"`x_default` takes 0 type parameters, but the read of `X` passes its 1",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct {\n\tn: u32,\n}\n\nx_default :: proc($T, $U: typeid) -> X {\n\treturn {}\n}\n",
		8,
		"`x_default` takes 2 type parameters: the read of `X` passes only `T`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct($T: typeid) {\n\tn: u32,\n}\n\nx_default :: proc($U: typeid, drop: proc(u: ^U)) -> X(U) {\n\treturn {}\n}\n",
		8,
		"`x_default`'s type parameters are named `U` where `X` has `T`: name them alike, as the read takes `x_default`'s other parameters",
		set = false,
	)
}

@(test)
port__derive_gen__debug_of_a_struct_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Debug)\nX :: struct {}\n",
		3,
		"`derive(Debug)` is for an enum: a struct or union prints with `fmt`",
		set = false,
	)
}

@(test)
port__derive_gen__a_bad_uniform_block_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(UniformBlock)\nX :: struct {\n\tcolor: [4]f32,\n}\n",
		4,
		"a uniform block is `struct #align(16)`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(UniformBlock)\nX :: struct #align(16) {\n\tcolor: [4]f64,\n}\n",
		5,
		"`[4]f64` isn't a uniform block member type: `f32`, `i32`, `u32`, `[2]f32`, `[3]f32`, `[4]f32`, `[4]u32`, `[16]f32`, `matrix[4, 4]f32` or `[N][4]f32`",
		set = false,
	)
}

@(test)
port__derive_gen__a_bad_binders_struct_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(PaintPropertyBinders(Props))\nB :: struct {\n\tblur: Paint_Property_Binder(f32) `attributes:\"blur\"`,\n}\n",
		5,
		"the binders' first field is `features: Row_Features`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(PaintPropertyBinders(Props))\nB :: struct {\n\tfeatures: Row_Features,\n\tblur: Paint_Property_Binder(f32) `attributes:\"blur\"`,\n}\n",
		6,
		"the binders' second field is `interleaved_vertex_buffer: Interleaved_Vertex_Buffer`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(PaintPropertyBinders(Props))\nB :: struct {\n\tfeatures: Row_Features,\n\tinterleaved_vertex_buffer: Interleaved_Vertex_Buffer,\n\tblur: Paint_Property_Binder(f32),\n}\n",
		7,
		"a binder needs the attributes a program reads its values from: `attributes:\"a,b\"`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(PaintPropertyBinders(Props))\nB :: struct {\n\tfeatures: Row_Features,\n\tinterleaved_vertex_buffer: Interleaved_Vertex_Buffer,\n\tblur: Paint_Property_Binder(f32) `attributes:\"blur\" value:\"blur\"`,\n}\n",
		7,
		"expected `value:\"<proc>(<arguments>)\"`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\n// derive(PaintPropertyBinders(Props), Wire)\nB :: struct {}\n",
		3,
		"`PaintPropertyBinders` derives `Wire` itself",
		set = false,
	)
}

@(test)
port__derive_gen__a_derive_that_writes_a_declared_proc_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct {}\n\nx_write :: proc() {}\n",
		3,
		"the derive writes `x_write`, which neg.odin:6 declares too",
		set = false,
	)
}

@(test)
port__derive_gen__two_impls_of_a_method_for_a_type_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\n// impl(Interpolate)\nf32_interpolate :: proc(a, b: f32, t: f64) -> f32 {\n\treturn a\n}\n\n// impl(Interpolate, interpolate)\nlerp :: proc(a, b: f32, t: f64) -> f32 {\n\treturn b\n}\n",
		9,
		"`f32_interpolate` and `lerp` both implement `interpolate` for `f32`",
		set = false,
	)
}

@(test)
port__derive_gen__an_impl_of_a_serde_trait_is_a_json_proc :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(
		t,
		"package p\n\nSize :: struct {}\n\n// impl(Serialize)\nsize_serialize :: proc(self: ^Size, b: ^int) {}\n",
		5,
		"`impl(Serialize)` marks `<type>_to_json`, the group `to_json`, not `size_serialize`",
		set = false,
	)
	expect_error(
		t,
		"package p\n\nSize :: struct {}\n\n// impl(Deserialize)\nsize_to_json :: proc($T: typeid, text: string) -> T where T == Size {\n\treturn {}\n}\n",
		5,
		"`impl(Deserialize)` marks `<type>_from_json`, the group `from_json`, not `size_to_json`",
		set = false,
	)
}

// The text of a generated file of the one-file package `/one/one.odin` with `src`, by base
// name, and the run's diagnostics.
generate_one :: proc(src: string, name: string) -> (content: string, diags: [dynamic]Diag) {
	cache: map[string]^Package
	outputs, _ := generate_package("/one", {{"/one/one.odin", src}}, "", &cache, &diags)
	for out in outputs {
		if base_name(out.path) == name {
			return out.content, diags
		}
	}
	return
}

@(test)
port__derive_gen__a_run_writes_only_what_the_tree_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	Ctx :: struct {
		t:   ^testing.T,
		dir: string,
	}
	ctx := Ctx{t, dir}
	in_arena(
		proc(ctx: ^Ctx) {
			t := ctx.t
			// The root has a packages.json, where a run looks for the names.
			root := ctx.dir
			testing.expect(t, os.write_entire_file(join(root, "packages.json"), "[]\n") == nil)
			kinds, users := join(root, "kinds"), join(root, "users")
			testing.expect(t, os.make_directory_all(kinds) == nil && os.make_directory_all(users) == nil)
			kinds_src := "package mln_kinds\n\n// derive(Debug)\nUsed :: enum {\n\tA,\n}\n\n// derive(Debug)\nUnused :: enum {\n\tA,\n}\n\n// `quiet_debug_names` in a comment isn't a use.\n// derive(Debug)\nQuiet :: enum {\n\tA,\n}\n"
			testing.expect(t, os.write_entire_file(join(kinds, "kinds.odin"), kinds_src) == nil)
			users_src := "package mln_users\n\nimport names \"../kinds\"\n\nname :: proc() -> string {\n\treturn names.used_debug_names[.A]\n}\n\n// This package's own.\nunused_debug_names := 1\n"
			testing.expect(t, os.write_entire_file(join(users, "users.odin"), users_src) == nil)

			report := run({kinds}, {})
			testing.expectf(t, len(report.diags) == 0, "diags: %v", report.diags)
			content, read_err := os.read_entire_file(join(kinds, "kinds_derived.odin"), context.allocator)
			testing.expect(t, read_err == nil)
			text := string(content)
			testing.expectf(t, strings.contains(text, "\nused_debug_names := "), "got:\n%s", text)
			testing.expectf(t, !strings.contains(text, "unused_debug_names"), "got:\n%s", text)
			testing.expectf(t, !strings.contains(text, "quiet_debug_names"), "got:\n%s", text)

			// Without a use there is no file.
			testing.expect(t, os.write_entire_file(join(users, "users.odin"), "package mln_users\n") == nil)
			report = run({kinds}, {})
			testing.expectf(t, len(report.removed) == 1 && len(report.written) == 0, "report: %v", report)
		},
		&ctx,
	)
}

@(test)
port__derive_gen__an_impl_of_a_test_file_joins_its_group_in_test_builds :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			src := "package p\n\nSize :: struct {}\n\n// impl(Sized)\nsize_size :: proc(self: ^Size) -> int {\n\treturn 1\n}\n"
			test_src := "#+test\npackage p\n\nProbe :: struct {}\n\n// impl(Sized)\nprobe_size :: proc(self: ^Probe) -> int {\n\treturn 2\n}\n"
			cache: map[string]^Package
			diags: [dynamic]Diag
			outputs, _ := generate_package(
				"/one",
				{{"/one/one.odin", src}, {"/one/one_test.odin", test_src}},
				"",
				&cache,
				&diags,
			)
			testing.expectf(t, len(diags) == 0 && len(outputs) == 1, "diags: %v", diags)
			want := "\nwhen ODIN_TEST {\n\tsized_size :: proc {\n\t\tprobe_size,\n\t\tsize_size,\n\t}\n} else {\n\tsized_size :: proc {\n\t\tsize_size,\n\t}\n}\n"
			for out in outputs {
				testing.expectf(t, strings.contains(out.content, want), "got:\n%s", out.content)
			}
		}, t)
}

@(test)
port__derive_gen__an_impl_for_a_union_s_types_is_each_type_s :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			src := "package p\n\nimport \"base:intrinsics\"\nimport mln_wire \"mln:wire\"\n\nCap :: enum u8 {\n\tA,\n}\n\nJoin :: enum u8 {\n\tB,\n}\n\nShape :: union {\n\tCap,\n\tJoin,\n}\n\n// impl(Wire)\nshape_write :: proc(self: ^$E, w: ^mln_wire.Writer) where intrinsics.type_is_variant_of(Shape, E) {}\n\n// impl(Wire)\nshape_read :: proc($E: typeid, r: ^mln_wire.Reader) -> (value: E, ok: bool) where intrinsics.type_is_variant_of(Shape, E) {\n\treturn\n}\n\n// derive(Wire)\nLine :: struct {\n\tcaps: [2]Cap,\n\tjoin: Join,\n}\n"
			derived, diags := generate_one(src, "one_derived.odin")
			testing.expectf(t, len(diags) == 0, "diags: %v", diags)
			testing.expectf(t, strings.count(derived, "shape_write(&") == 2, "got:\n%s", derived)
			testing.expectf(t, strings.count(derived, "shape_read(") == 2, "got:\n%s", derived)
			groups, _ := generate_one(src, "one_traits_generated.odin")
			testing.expectf(
				t,
				strings.contains(groups, "\nwire_write :: proc {\n\tline_write,\n\tshape_write,\n}\n"),
				"got:\n%s",
				groups,
			)
		}, t)
}

@(test)
port__derive_gen__serde_impls_are_the_to_json_and_from_json_groups :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			src := "package p\n\nSize :: struct {}\n\n// impl(Serialize)\nsize_to_json :: proc(self: ^Size, b: ^int) {}\n\n// impl(Deserialize)\nsize_from_json :: proc($T: typeid, text: string) -> T where T == Size {\n\treturn {}\n}\n"
			content, diags := generate_one(src, "one_traits_generated.odin")
			testing.expectf(t, len(diags) == 0, "diags: %v", diags)
			testing.expectf(
				t,
				strings.contains(content, "\nfrom_json :: proc {\n\tsize_from_json,\n}\n"),
				"got:\n%s",
				content,
			)
			testing.expectf(
				t,
				strings.contains(content, "\nto_json :: proc {\n\tsize_to_json,\n}\n"),
				"got:\n%s",
				content,
			)
		}, t)

	// The fixture's groups, called from a generic proc.
	encode :: proc(value: ^$T) -> string {
		b := strings.builder_make()
		mln_style.to_json(value, &b)
		return strings.to_string(b)
	}
	size := mln_style.Size{2, 3}
	text := encode(&size)
	defer delete(text)
	testing.expect_value(t, text, "[2,3]")
	back, ok := mln_style.from_json(mln_style.Size, text)
	testing.expect(t, ok)
	testing.expect_value(t, back, size)
	fit := mln_style.Text_Fit.Stretch_Only
	fit_text := encode(&fit)
	defer delete(fit_text)
	testing.expect_value(t, fit_text, `"StretchOnly"`)
	fit_back, fit_ok := mln_style.from_json(mln_style.Text_Fit, fit_text)
	testing.expect(t, fit_ok)
	testing.expect_value(t, fit_back, fit)
}

// The text of the derived file of `/pkg/a.odin`, in a package with a second file, and the run's
// diagnostics.
generate_beside :: proc(a, b: string) -> (content: string, diags: [dynamic]Diag) {
	cache: map[string]^Package
	outputs, _ := generate_package("/pkg", {{"/pkg/a.odin", a}, {"/pkg/b.odin", b}}, "", &cache, &diags)
	for out in outputs {
		if base_name(out.path) == "a_derived.odin" {
			return out.content, diags
		}
	}
	return
}

// Another file's `Entry` and its private `entry_destroy` and `entry_default` are not this one's,
// whichever file comes first.
@(test)
port__derive_gen__another_file_s_private_procs_are_not_the_type_s :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(
		proc(t: ^testing.T) {
			entry := "package p\n\n// derive(Wire)\nEntry :: struct {\n\tn: u32,\n}\n"
			private := "package p\n\n@(private = \"file\")\nentry_destroy :: proc(p: rawptr) {}\n\n@(private = \"file\")\nentry_default :: proc() -> int {\n\treturn 0\n}\n"
			content, diags := generate_beside(entry, private)
			testing.expectf(t, len(diags) == 0, "diags: %v", diags)
			testing.expect(t, strings.contains(content, "entry_read :: proc"), content)
			testing.expect(t, !strings.contains(content, "entry_destroy"), content)
			testing.expect(t, !strings.contains(content, "entry_default"), content)

			// The package's own is found though a file-private one of its name comes first.
			own := "package p\n\nentry_destroy :: proc(p: ^Entry) {}\n"
			cache: map[string]^Package
			own_diags: [dynamic]Diag
			outputs, _ := generate_package(
				"/pkg",
				{{"/pkg/a.odin", private}, {"/pkg/b.odin", own}, {"/pkg/c.odin", entry}},
				"",
				&cache,
				&own_diags,
			)
			testing.expectf(t, len(own_diags) == 0, "diags: %v", own_diags)
			found := false
			for out in outputs {
				found = found || strings.contains(out.content, "entry_destroy(&value)")
			}
			testing.expect(t, found)
		},
		t,
	)
	expect_error(
		t,
		"package p\n\n// derive(Wire)\nX :: struct {\n\tn: u32,\n}\n\n@(private = \"file\")\nx_destroy :: proc(p: ^X) {}\n",
		9,
		"the derived code of `X` calls `x_destroy`, which can't be `@(private = \"file\")`: use `@(private)`",
		set = false,
	)
}

// An alias with a `_write` and a `_read` of its own is written by them; without, as what it names.
@(test)
port__derive_gen__an_alias_with_wire_procs_is_a_leaf :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			src := "package p\n\nImage :: ^int\n\nCount :: u32\n\n// impl(Wire)\nimage_write :: proc(self: ^Image, w: ^int) {}\n\n// impl(Wire)\nimage_read :: proc($T: typeid, r: ^int) -> (value: T, ok: bool) where T == Image {\n\treturn nil, false\n}\n\n// derive(Wire)\nX :: struct {\n\timage: Image,\n\tcount: Count,\n}\n"
			content, diags := generate_one(src, "one_derived.odin")
			testing.expectf(t, len(diags) == 0, "diags: %v", diags)
			testing.expect(t, strings.contains(content, "\timage_write(&self.image, w)\n"), content)
			testing.expect(t, strings.contains(content, "image_read(type_of(value.image), r)"), content)
			testing.expect(t, strings.contains(content, "u32_write(&self.count, w)"), content)
		}, t)
}

// A union's `case`s spell its variants, so the derived file imports a package that only a
// variant's type argument names.
@(test)
port__derive_gen__a_variant_s_type_argument_is_imported :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(proc(t: ^testing.T) {
			src := "package p\n\nimport mln_style \"mln:style\"\n\n// derive(Wire)\nX :: union #no_nil {\n\tu32,\n\tBinder(mln_style.Color),\n}\n"
			content, diags := generate_one(src, "one_derived.odin")
			testing.expectf(t, len(diags) == 0, "diags: %v", diags)
			testing.expect(t, strings.contains(content, "case Binder(mln_style.Color):"), content)
			testing.expect(t, strings.contains(content, "import mln_style \"mln:style\"\n"), content)
		}, t)
}

// A paint set over `Of(<type>)` fields `a`, `b`, .. with no `interpolated` tag, after `decls`.
LOOKUP_SET :: "\n// derive(PropertySet(paint))\nPaint :: struct($S: Stage = .Transitionable) {\n"

@(test)
port__derive_gen__interpolated_follows_aliases_and_generic_impls :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(
		proc(t: ^testing.T) {
			// `Pitch` is an alias of a type with an impl, `Distance` one of an
			// array of f32, and a generic impl covers every `[dynamic]T`.
			src := strings.concatenate(
				{
					SET_HEADER,
					"\nAnchor :: enum u8 {\n\tMap,\n}\n\nPitch :: Anchor\n\nOffset :: [2]f32\n\nDistance :: Offset\n",
					"\n// impl(ValueConverter)\nanchor_interpolated :: proc($T: typeid) -> bool where T == Anchor {\n\treturn false\n}\n",
					"\n// impl(ValueConverter)\ndynamic_interpolated :: proc($T: typeid/[dynamic]$E) -> bool {\n\treturn false\n}\n",
					LOOKUP_SET,
					"\tpitch: intrinsics.type_field_type(Of(Pitch), STAGE[S]) `default:\".Map\"`,\n",
					"\tdistance: intrinsics.type_field_type(Of(Distance), STAGE[S]) `default:\"{}\"`,\n",
					"\tdashes: intrinsics.type_field_type(Of([dynamic]f32), STAGE[S]) `default:\"{}\"`,\n",
					"\tnested: intrinsics.type_field_type(Of([2][dynamic]f32), STAGE[S]) `default:\"{}\"`,\n",
					"}\n",
				},
			)
			content, diags := generate_one(src, "one_derived.odin")
			testing.expectf(t, len(diags) == 0, "diags: %v", diags)
			testing.expectf(
				t,
				strings.contains(content, "\t\t{name = \"pitch\", scope = .Paint},\n"),
				"got:\n%s",
				content,
			)
			testing.expectf(
				t,
				strings.contains(content, "\t\t{name = \"distance\", scope = .Paint, interpolated = true},\n"),
				"got:\n%s",
				content,
			)
			testing.expectf(
				t,
				strings.contains(content, "\t\t{name = \"dashes\", scope = .Paint},\n"),
				"got:\n%s",
				content,
			)
			testing.expectf(
				t,
				strings.contains(content, "\t\t{name = \"nested\", scope = .Paint},\n"),
				"got:\n%s",
				content,
			)
		},
		t,
	)
}

@(test)
port__derive_gen__interpolated_follows_an_imported_package_s_aliases :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	Ctx :: struct {
		t:   ^testing.T,
		dir: string,
	}
	ctx := Ctx{t, dir}
	in_arena(
		proc(ctx: ^Ctx) {
			t := ctx.t
			style := join(ctx.dir, "style")
			layers := join(ctx.dir, "layers")
			testing.expect(t, os.make_directory_all(style) == nil)
			testing.expect(t, os.make_directory_all(layers) == nil)
			style_src := strings.concatenate(
				{
					SET_HEADER,
					"\nAnchor :: enum u8 {\n\tMap,\n}\n\nPitch :: Anchor\n\nOffset :: [2]f32\n",
					"\n// impl(ValueConverter)\nanchor_interpolated :: proc($T: typeid) -> bool where T == Anchor {\n\treturn false\n}\n",
					"\n// impl(ValueConverter)\ndynamic_interpolated :: proc($T: typeid/[dynamic]$E) -> bool {\n\treturn false\n}\n",
				},
			)
			testing.expect(t, os.write_entire_file(join(style, "style.odin"), style_src) == nil)
			layers_src := strings.concatenate(
				{
					"package mln_layers\n\nimport \"base:intrinsics\"\nimport mln_style \"../style\"\n",
					"\n// derive(PropertySet(paint))\nPaint :: struct($S: mln_style.Stage = .Transitionable) {\n",
					"\tpitch: intrinsics.type_field_type(mln_style.Of(mln_style.Pitch), mln_style.STAGE[S]) `default:\".Map\"`,\n",
					"\toffset: intrinsics.type_field_type(mln_style.Of(mln_style.Offset), mln_style.STAGE[S]) `default:\"{}\"`,\n",
					"\twidth: intrinsics.type_field_type(mln_style.Of(f32), mln_style.STAGE[S]) `default:\"1.0\"`,\n",
					"\tdashes: intrinsics.type_field_type(mln_style.Of([dynamic]f32), mln_style.STAGE[S]) `default:\"{}\"`,\n",
					"}\n",
				},
			)
			testing.expect(t, os.write_entire_file(join(layers, "layers.odin"), layers_src) == nil)

			report := run({layers}, {check = true, all = true})
			testing.expectf(t, len(report.diags) == 0, "diags: %v", report.diags)
			// The set's procs and the groups they join.
			testing.expectf(
				t,
				len(report.outdated) == 2 &&
				base_name(report.outdated[0]) == "layers_derived.odin" &&
				base_name(report.outdated[1]) == "layers_traits_generated.odin",
				"outdated: %v",
				report.outdated,
			)
			cache: map[string]^Package
			diags: [dynamic]Diag
			absolute, _ := absolute_path(layers)
			outputs, ok := generate_package(
				absolute,
				{{join(absolute, "layers.odin"), layers_src}},
				"",
				&cache,
				&diags,
			)
			testing.expect(t, ok)
			content := len(outputs) > 0 ? outputs[0].content : ""
			testing.expectf(
				t,
				strings.contains(content, "\t\t{name = \"pitch\", scope = .Paint},\n"),
				"got:\n%s",
				content,
			)
			testing.expectf(
				t,
				strings.contains(content, "\t\t{name = \"offset\", scope = .Paint, interpolated = true},\n"),
				"got:\n%s",
				content,
			)
			testing.expectf(
				t,
				strings.contains(content, "\t\t{name = \"width\", scope = .Paint, interpolated = true},\n"),
				"got:\n%s",
				content,
			)
			testing.expectf(
				t,
				strings.contains(content, "\t\t{name = \"dashes\", scope = .Paint},\n"),
				"got:\n%s",
				content,
			)
		},
		&ctx,
	)
}

@(test)
port__derive_gen__a_property_set_compares_field_by_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	a: mln_style.Circle_Paint_Properties(.Transitionable)
	defer mln_style.circle_paint_properties_destroy(&a)
	a.circle_radius.value = new_clone(mln_style.Expression{dependencies = {.Feature}})
	a.circle_opacity.value = f32(0.5)
	b := mln_style.circle_paint_properties_clone(&a)
	defer mln_style.circle_paint_properties_destroy(&b)
	testing.expect(t, mln_style.circle_paint_properties_equal(&a, &b))
	b.circle_pitch_scale.value = mln_style.Circle_Pitch_Scale_Type.Viewport
	testing.expect(t, !mln_style.circle_paint_properties_equal(&a, &b))
	b.circle_pitch_scale.value = nil
	b.circle_radius.transition.delay = 1
	testing.expect(t, !mln_style.circle_paint_properties_equal(&a, &b))

	evaluated := circle_evaluated()
	defer mln_style.circle_paint_properties_destroy(&evaluated)
	copy := mln_style.circle_paint_properties_clone(&evaluated)
	defer mln_style.circle_paint_properties_destroy(&copy)
	testing.expect(t, mln_style.circle_paint_properties_equal(&evaluated, &copy))
	copy.circle_blur.constant = 1
	testing.expect(t, !mln_style.circle_paint_properties_equal(&evaluated, &copy))

	// Every field type and stage: a derived value and a colour ramp compare once evaluated;
	// an `Unevaluated(T)` field only before.
	paint: mln_style.Every_Kind_Paint(.Transitionable)
	defer mln_style.every_kind_paint_destroy(&paint)
	paint.gradient.value.expression = new_clone(mln_style.Expression{dependencies = {.Zoom}})
	paint_copy := mln_style.every_kind_paint_clone(&paint)
	defer mln_style.every_kind_paint_destroy(&paint_copy)
	testing.expect(t, mln_style.every_kind_paint_equal(&paint, &paint_copy))
	paint_copy.gradient.value.expression.dependencies = {}
	testing.expect(t, !mln_style.every_kind_paint_equal(&paint, &paint_copy))
	transitioning := mln_style.every_kind_paint_untransitioned(&paint)
	defer mln_style.every_kind_paint_destroy(&transitioning)
	parameters := mln_style.Property_Evaluation_Parameters {
		z = 3,
	}
	paint_evaluated := mln_style.every_kind_paint_evaluate(&transitioning, &parameters)
	defer mln_style.every_kind_paint_destroy(&paint_evaluated)
	paint_evaluated_copy := mln_style.every_kind_paint_clone(&paint_evaluated)
	defer mln_style.every_kind_paint_destroy(&paint_evaluated_copy)
	testing.expect(t, mln_style.every_kind_paint_equal(&paint_evaluated, &paint_evaluated_copy))
	paint_evaluated_copy.floor_width.constant = 2
	testing.expect(t, !mln_style.every_kind_paint_equal(&paint_evaluated, &paint_evaluated_copy))

	layout: mln_style.Every_Kind_Layout(.Unevaluated)
	defer mln_style.every_kind_layout_destroy(&layout)
	layout_copy := mln_style.every_kind_layout_clone(&layout)
	defer mln_style.every_kind_layout_destroy(&layout_copy)
	testing.expect(t, mln_style.every_kind_layout_equal(&layout, &layout_copy))
	layout_copy.placement = mln_style.Alignment_Type.Auto
	testing.expect(t, !mln_style.every_kind_layout_equal(&layout, &layout_copy))
	layout_evaluated := mln_style.every_kind_layout_evaluate(&layout_copy, &parameters)
	defer mln_style.every_kind_layout_destroy(&layout_evaluated)
	layout_evaluated_copy := mln_style.every_kind_layout_clone(&layout_evaluated)
	defer mln_style.every_kind_layout_destroy(&layout_evaluated_copy)
	testing.expect(t, mln_style.every_kind_layout_equal(&layout_evaluated, &layout_evaluated_copy))
}

// The bytes of `value` written by its generated Wire procs.
wire_bytes :: proc(value: ^$T) -> []u8 {
	w: mln_wire.Writer
	w.bytes.allocator = context.temp_allocator
	mln_builtins.wire_write(value, &w)
	return w.bytes[:]
}

@(test)
port__derive_gen__a_derived_wire_writes_rust_s_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.Style_Image {
		id             = "a",
		source         = mln_style.Size{2, 3},
		pixel_ratio    = 1,
		sdf            = true,
		text_fit_width = .Proportional,
		keep_unused    = false,
	}
	append(&image.stretch_x, [2]f32{1, 2})
	defer delete(image.stretch_x)
	// The oracle's bytes: the id's length and bytes; `Dynamic`, the source's
	// variant 1, and its size; 1.0; true; one stretch of two floats; no
	// stretches; None; Some(Proportional), variant 2; None; false.
	want := []u8{1, 'a', 1, 2, 3, 0, 0, 0x80, 0x3f, 1, 1, 0, 0, 0x80, 0x3f, 0, 0, 0, 0x40, 0, 0, 1, 2, 0, 0}
	got := wire_bytes(&image)
	testing.expectf(t, slice_equal(got, want), "got %v", got)

	// The union's first variant, `Placement_Line`, has the wire index 1, and
	// `Placement_Point` 0.
	placements := []mln_style.Placement {
		nil,
		mln_style.Placement_Line{2, true},
		mln_style.Placement_Point{},
		mln_style.Placement_Center(1.5),
	}
	wants := [][]u8{{0}, {1, 1, 0, 0, 0, 0x40, 1}, {1, 0}, {1, 2, 0, 0, 0xc0, 0x3f}}
	for &placement, i in placements {
		got = wire_bytes(&placement)
		testing.expectf(t, slice_equal(got, wants[i]), "%v: got %v", placement, got)
		r := mln_wire.Reader {
			bytes = wants[i],
		}
		back, ok := mln_builtins.wire_read(mln_style.Placement, &r)
		testing.expect(t, ok && back == placement && len(r.bytes) == 0)
	}

	// An enum with explicit values still writes its declaration index.
	mode := mln_style.Text_Writing_Mode_Type.Vertical
	testing.expect(t, slice_equal(wire_bytes(&mode), []u8{1}))
}

slice_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for x, i in a {
		if x != b[i] {
			return false
		}
	}
	return true
}

@(test)
port__derive_gen__a_derived_wire_round_trips :: proc(t: ^testing.T) {
	testkit.begin(t)
	pixels := make([dynamic]u8, 8)
	defer delete(pixels)
	for &p, i in pixels {
		p = u8(i)
	}
	image := mln_style.Style_Image {
		id = "icon",
		source = mln_style.Premultiplied_Image{size = {2, 1}, data = pixels},
		pixel_ratio = 2,
		content = mln_style.Image_Content{1, 2, 3, 4},
		text_fit_height = .Stretch_Only,
		keep_unused = true,
	}
	w: mln_wire.Writer
	defer mln_wire.writer_destroy(&w)
	mln_builtins.wire_write(&image, &w)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	back, ok := mln_builtins.wire_read(mln_style.Style_Image, &r)
	defer mln_style.style_image_destroy(&back)
	testing.expect(t, ok)
	testing.expect_value(t, len(r.bytes), 0)
	testing.expect_value(t, back.id, "icon")
	source, is_image := back.source.(mln_style.Premultiplied_Image)
	testing.expect(t, is_image && source.size == mln_style.Size{2, 1} && slice_equal(source.data[:], pixels[:]))
	testing.expect_value(t, back.pixel_ratio, 2)
	testing.expect_value(t, back.content, image.content)
	testing.expect(t, back.text_fit_width == nil)
	testing.expect_value(t, back.text_fit_height, image.text_fit_height)
	testing.expect_value(t, back.keep_unused, true)

	// A read that fails partway frees what it read.
	truncated := mln_wire.Reader {
		bytes = w.bytes[:len(w.bytes) - 3],
	}
	_, truncated_ok := mln_builtins.wire_read(mln_style.Style_Image, &truncated)
	testing.expect(t, !truncated_ok)
	unknown := mln_wire.Reader {
		bytes = {7},
	}
	_, unknown_ok := mln_builtins.wire_read(mln_style.Style_Image_Source, &unknown)
	testing.expect(t, !unknown_ok)
	testing.expect_value(t, unknown.error, "unknown variant")

	labelled := mln_style.Labelled(f32) {
		label  = "x",
		values = make([dynamic]f32, 2),
		cached = 7,
	}
	defer delete(labelled.values)
	labelled.values[1] = 0.5
	w2: mln_wire.Writer
	defer mln_wire.writer_destroy(&w2)
	mln_builtins.wire_write(&labelled, &w2)
	r2 := mln_wire.Reader {
		bytes = w2.bytes[:],
	}
	labelled_back, labelled_ok := mln_builtins.wire_read(mln_style.Labelled(f32), &r2)
	defer delete(labelled_back.values)
	defer delete(labelled_back.label.? or_else "")
	testing.expect(t, labelled_ok)
	testing.expect_value(t, labelled_back.label, "x")
	testing.expect(t, len(labelled_back.values) == 2 && labelled_back.values[1] == 0.5)
	testing.expect_value(t, labelled_back.cached, -1)
}

@(test)
port__derive_gen__skipped_and_with_fields_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket: mln_builtins.Circle_Bucket
	defer mln_builtins.circle_bucket_destroy(&bucket)
	append(&bucket.centers, [2]i16{1, 2})
	append(&bucket.segments, mln_builtins.Segment_Base{vertex_offset = 4, index_length = 6, sort_key = 0.25})
	properties := circle_evaluated()
	defer mln_style.circle_paint_properties_destroy(&properties)
	bucket.binders = mln_builtins.circle_binders_make(&properties, 10)
	w: mln_wire.Writer
	defer mln_wire.writer_destroy(&w)
	mln_builtins.wire_write(&bucket, &w)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	back, ok := mln_builtins.wire_read(mln_builtins.Circle_Bucket, &r)
	defer mln_builtins.circle_bucket_destroy(&back)
	testing.expect(t, ok)
	testing.expect_value(t, len(back.centers), 0)
	testing.expect(t, len(back.segments) == 1 && back.segments[0] == bucket.segments[0])
	testing.expect_value(
		t,
		back.binders.interleaved_vertex_buffer.stride,
		bucket.binders.interleaved_vertex_buffer.stride,
	)
	testing.expect_value(t, back.binders.circle_radius.offset, bucket.binders.circle_radius.offset)
}

destroy_string :: proc(s: ^string) {
	delete(s^)
}

@(test)
port__derive_gen__a_read_starts_from_the_default_and_keeps_its_drop_procs :: proc(t: ^testing.T) {
	testkit.begin(t)
	keyed := mln_style.keyed_default(string, destroy_string)
	defer mln_style.keyed_destroy(&keyed)
	keyed.name = strings.clone("k")
	append(&keyed.entries.items, strings.clone("ab"), strings.clone("c"))
	keyed.count = 3
	// The oracle's bytes.
	want := []u8{1, 'k', 2, 2, 'a', 'b', 1, 'c', 3}
	got := wire_bytes(&keyed)
	testing.expectf(t, slice_equal(got, want), "got %v", got)

	r := mln_wire.Reader {
		bytes = want,
	}
	back, ok := mln_style.keyed_read(mln_style.Keyed(string), &r, destroy_string)
	// Frees the items through the `drop` the read kept: the memory check fails if it didn't.
	defer mln_style.keyed_destroy(&back)
	testing.expect(t, ok && len(r.bytes) == 0)
	testing.expect_value(t, back.name, "k")
	testing.expect(t, len(back.entries.items) == 2 && back.entries.items[0] == "ab" && back.entries.items[1] == "c")
	testing.expect(t, back.entries.drop == destroy_string)
	testing.expect_value(t, back.count, 3)
	testing.expect(t, back.allocator == context.allocator)

	// A read that fails after the items frees them, and returns the zero value.
	truncated := mln_wire.Reader {
		bytes = want[:len(want) - 1],
	}
	failed, failed_ok := mln_style.keyed_read(mln_style.Keyed(string), &truncated, destroy_string)
	testing.expect(t, !failed_ok)
	testing.expect(t, failed.name == "" && failed.entries.items == nil && failed.entries.drop == nil)
}

@(test)
port__derive_gen__a_boxed_variant_and_a_with_variant_write_rust_s_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	array := new(mln_style.Shape_Array)
	array^ = {
		item = mln_style.Shape_Tally(7),
		n    = 300,
	}
	shape: mln_style.Shape = array
	defer mln_style.shape_destroy(&shape)
	// The oracle's bytes, the tally written as one byte by its `with` procs.
	want := []u8{1, 2, 7, 172, 2}
	got := wire_bytes(&shape)
	testing.expectf(t, slice_equal(got, want), "got %v", got)

	r := mln_wire.Reader {
		bytes = want,
	}
	back, ok := mln_builtins.wire_read(mln_style.Shape, &r)
	defer mln_style.shape_destroy(&back)
	testing.expect(t, ok && len(r.bytes) == 0)
	back_array, is_array := back.(^mln_style.Shape_Array)
	testing.expect(t, is_array && back_array != array)
	if is_array {
		testing.expect_value(t, back_array.n, 300)
		tally, is_tally := back_array.item.(mln_style.Shape_Tally)
		testing.expect(t, is_tally && tally == 7)
	}

	// A read that fails inside the box frees it.
	truncated := mln_wire.Reader {
		bytes = want[:3],
	}
	_, truncated_ok := mln_builtins.wire_read(mln_style.Shape, &truncated)
	testing.expect(t, !truncated_ok)
}

// The variants after one that the build leaves out keep their indexes, and its own is
// one that no variant has.
@(test)
port__derive_gen__a_left_out_variant_keeps_the_others_indexes :: proc(t: ^testing.T) {
	testkit.begin(t)
	label: mln_style.Mark = mln_style.Mark_Label{5}
	testing.expect(t, slice_equal(wire_bytes(&label), []u8{1, 5}))
	number: mln_style.Mark = f32(1)
	got := wire_bytes(&number)
	testing.expectf(t, slice_equal(got, []u8{3, 0, 0, 128, 63}), "got %v", got)

	for bytes_ in ([][]u8{{1, 5}, {3, 0, 0, 128, 63}}) {
		r := mln_wire.Reader {
			bytes = bytes_,
		}
		_, ok := mln_style.mark_read(mln_style.Mark, &r)
		testing.expect(t, ok && len(r.bytes) == 0)
	}
	left_out := mln_wire.Reader {
		bytes = {2, 0, 1},
	}
	_, ok := mln_style.mark_read(mln_style.Mark, &left_out)
	testing.expect(t, !ok)
}

@(test)
port__derive_gen__a_polymorphic_union_writes_rust_s_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	items := make([dynamic]f32, 0, 2)
	append(&items, 1.5, 2)
	many: mln_style.Either(f32) = items
	defer mln_style.either_destroy(&many)
	one: mln_style.Either(f32) = f32(0.5)
	pair: mln_style.Either(f32) = mln_style.Either_Pair(f32){1, -2}
	// The oracle's bytes.
	values := []^mln_style.Either(f32){&many, &one, &pair}
	wants := [][]u8{{0, 2, 0, 0, 0xc0, 0x3f, 0, 0, 0, 0x40}, {1, 0, 0, 0, 0x3f}, {2, 0, 0, 0x80, 0x3f, 0, 0, 0, 0xc0}}
	for value, i in values {
		got := wire_bytes(value)
		testing.expectf(t, slice_equal(got, wants[i]), "%v: got %v", value^, got)
		r := mln_wire.Reader {
			bytes = wants[i],
		}
		back, ok := mln_builtins.wire_read(mln_style.Either(f32), &r)
		defer mln_style.either_destroy(&back)
		testing.expect(t, ok && len(r.bytes) == 0)
		got_back := wire_bytes(&back)
		testing.expectf(t, slice_equal(got_back, wants[i]), "%v: read back %v", value^, back)
	}

	// A read that fails partway through the items frees them.
	truncated := mln_wire.Reader {
		bytes = wants[0][:7],
	}
	_, truncated_ok := mln_builtins.wire_read(mln_style.Either(f32), &truncated)
	testing.expect(t, !truncated_ok)
}

// The circle paint properties evaluated, with `circle-radius` and `circle-color` per feature.
circle_evaluated :: proc() -> mln_style.Circle_Paint_Properties(.Possibly_Evaluated) {
	paint: mln_style.Circle_Paint_Properties(.Transitionable)
	defer mln_style.circle_paint_properties_destroy(&paint)
	paint.circle_radius.value = new_clone(mln_style.Expression{dependencies = {.Feature}})
	paint.circle_color.value = new_clone(mln_style.Expression{dependencies = {.Feature}})
	paint.circle_opacity.value = f32(0.5)
	transitioning := mln_style.circle_paint_properties_untransitioned(&paint)
	defer mln_style.circle_paint_properties_destroy(&transitioning)
	parameters := mln_style.Property_Evaluation_Parameters {
		z = 10,
	}
	return mln_style.circle_paint_properties_evaluate(&transitioning, &parameters)
}

@(test)
port__derive_gen__a_property_set_evaluates_through_its_stages :: proc(t: ^testing.T) {
	testkit.begin(t)
	evaluated := circle_evaluated()
	defer mln_style.circle_paint_properties_destroy(&evaluated)
	testing.expect_value(t, evaluated.circle_opacity.constant, 0.5)
	testing.expect_value(t, evaluated.circle_blur.constant, 0)
	testing.expect_value(t, evaluated.circle_radius.constant, 5)
	testing.expect_value(t, evaluated.circle_pitch_alignment.constant, mln_style.Alignment_Type.Viewport)
	// Data-driven in order: blur, color, opacity, radius, stroke color, opacity, width;
	// color and radius are per feature.
	testing.expect_value(t, mln_style.paint_set_constants_mask(&evaluated), 0b111_0101)
	testing.expect_value(t, mln_style.paint_set_evaluated_dependencies(&evaluated), mln_style.Dependencies{.Feature})

	w: mln_wire.Writer
	defer mln_wire.writer_destroy(&w)
	mln_style.wire_write(&evaluated, &w)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	back, ok := mln_style.wire_read(type_of(evaluated), &r)
	defer mln_style.circle_paint_properties_destroy(&back)
	testing.expect(t, ok && len(r.bytes) == 0)
	testing.expect_value(t, mln_style.paint_set_constants_mask(&back), 0b111_0101)
	testing.expect_value(t, back.circle_opacity.constant, 0.5)

	copy := mln_style.circle_paint_properties_clone(&evaluated)
	defer mln_style.circle_paint_properties_destroy(&copy)
	testing.expect(
		t,
		copy.circle_radius.expression != nil && copy.circle_radius.expression != evaluated.circle_radius.expression,
	)
}

@(test)
port__derive_gen__every_kind_of_property_and_its_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := mln_style.paint_set_table(mln_style.Every_Kind_Paint(.Transitionable))
	names := []string{"opacity", "width", "line-offset", "pattern", "fill-pattern", "dasharray", "gradient"}
	testing.expect_value(t, len(table.properties), len(names))
	for name, slot in names {
		if slot < len(table.properties) {
			testing.expect_value(t, table.properties[slot].name, name)
		}
	}
	info :: proc(table: ^mln_style.Set_Table, name: string) -> mln_style.Property_Info {
		slot, _ := mln_style.set_table_find(table, name)
		return table.properties[slot]
	}
	testing.expect_value(
		t,
		info(table, "opacity"),
		mln_style.Property_Info{name = "opacity", scope = .Paint, tokens = true, interpolated = true},
	)
	testing.expect_value(
		t,
		info(table, "width"),
		mln_style.Property_Info {
			name = "width",
			scope = .Paint,
			data_driven = true,
			overridable = true,
			elevation = true,
			interpolated = true,
		},
	)
	testing.expect_value(t, info(table, "pattern"), mln_style.Property_Info{name = "pattern", scope = .Paint})
	testing.expect_value(
		t,
		info(table, "fill-pattern"),
		mln_style.Property_Info {
			name = "fill-pattern",
			scope = .Paint,
			data_driven = true,
			cross_faded = true,
			interpolated = true,
		},
	)
	testing.expect_value(
		t,
		info(table, "gradient"),
		mln_style.Property_Info{name = "gradient", scope = .Paint, interpolated = true},
	)
	testing.expect(t, slice_equal(table.by_name, []u8{5, 4, 6, 2, 0, 3, 1}))

	circle := mln_style.paint_set_table(mln_style.Circle_Paint_Properties(.Transitionable))
	testing.expect_value(t, len(circle.properties), 11)
	testing.expect_value(
		t,
		info(circle, "circle-translate"),
		mln_style.Property_Info{name = "circle-translate", scope = .Paint, interpolated = true},
	)
	testing.expect_value(
		t,
		info(circle, "circle-pitch-scale"),
		mln_style.Property_Info{name = "circle-pitch-scale", scope = .Paint},
	)
	layout := mln_style.layout_set_table(mln_style.Circle_Layout_Properties(.Unevaluated))
	testing.expect_value(
		t,
		info(layout, "circle-sort-key"),
		mln_style.Property_Info{name = "circle-sort-key", scope = .Layout, data_driven = true},
	)

	paint: mln_style.Every_Kind_Paint(.Transitionable)
	defer mln_style.every_kind_paint_destroy(&paint)
	paint.width.value = f32(3)
	paint.width.transition.duration = 300
	paint.gradient.value.expression = new_clone(mln_style.Expression{dependencies = {.Zoom}})
	field, transition, found := mln_style.paint_set_field(&paint, 1)
	testing.expect(t, found && field.data == &paint.width.value && transition.duration == 300)
	_, _, past := mln_style.paint_set_field(&paint, 7)
	testing.expect(t, !past)

	prior := mln_style.paint_set_untransitioned(&paint)
	transitioning := mln_style.paint_set_transitioned(&paint, &mln_style.Transition_Parameters{}, prior)
	defer mln_style.every_kind_paint_destroy(&transitioning)
	testing.expect(t, mln_style.paint_set_has_transition(&transitioning))
	testing.expect_value(t, mln_style.paint_set_dependencies(&transitioning), mln_style.Dependencies{.Zoom})
	parameters := mln_style.Property_Evaluation_Parameters {
		z = 3,
	}
	evaluated := mln_style.every_kind_paint_evaluate(&transitioning, &parameters)
	defer mln_style.every_kind_paint_destroy(&evaluated)
	// The derived `floor_width` takes `width`'s value.
	testing.expect_value(t, evaluated.floor_width.constant, 3)
	testing.expect_value(t, evaluated.gradient.constant, mln_style.Color{})
	testing.expect_value(t, mln_style.paint_set_constants_mask(&evaluated), 0b1_1111)
	testing.expect(t, !mln_style.paint_set_has_feature_transition(&evaluated))
	again := mln_style.paint_set_evaluate_with_previous(&transitioning, &parameters, &evaluated)
	defer mln_style.every_kind_paint_destroy(&again)
	testing.expect_value(t, again.width.constant, 3)
	testing.expect(t, mln_style.paint_set_same_for_layout(&evaluated, &again))

	refs: mln_style.Sorted_Set(string)
	defer delete(refs.items)
	mln_style.paint_set_collect_evaluated_global_state_refs(&evaluated, &refs)
	testing.expect_value(t, len(refs.items), 0)

	layout_set: mln_style.Every_Kind_Layout(.Unevaluated)
	defer mln_style.every_kind_layout_destroy(&layout_set)
	layout_set.placement = mln_style.Alignment_Type.Auto
	layout_field, layout_found := mln_style.layout_set_field(&layout_set, 1)
	testing.expect(t, layout_found && layout_field.data == &layout_set.placement)
	layout_evaluated := mln_style.every_kind_layout_evaluate(&layout_set, &parameters)
	defer mln_style.every_kind_layout_destroy(&layout_evaluated)
	testing.expect_value(t, layout_evaluated.sort_key.constant, 0)
	w: mln_wire.Writer
	defer mln_wire.writer_destroy(&w)
	mln_style.wire_write(&layout_set, &w)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	layout_back, layout_ok := mln_style.wire_read(mln_style.Every_Kind_Layout(.Unevaluated), &r)
	defer mln_style.every_kind_layout_destroy(&layout_back)
	testing.expect(t, layout_ok)
	testing.expect_value(t, layout_back.placement, layout_set.placement)
}

@(test)
port__derive_gen__binders_bind_a_layer_s_paint_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := circle_evaluated()
	defer mln_style.circle_paint_properties_destroy(&properties)
	// Generic code reaches the binders through their typed table.
	table := mln_builtins.circle_binders_table()
	testing.expect(t, table.visit_vertices == nil)
	binders := table.new(&properties, 10)
	defer table.destroy(&binders)
	buffer := table.vertices(&binders)
	// Color (16 bytes) and radius (4 bytes) are per feature.
	testing.expect_value(t, buffer.stride, 20)
	testing.expect_value(t, binders.circle_radius.offset, 16)
	cx := mln_engine.Populate_Context {
		length = 4,
	}
	table.populate(&binders, &cx)
	testing.expect_value(t, buffer.vertex_count, 4)
	testing.expect_value(t, len(buffer.shared_vertex_vector.data), 80)
	testing.expect(t, !table.depends_on_feature_state(&binders) && !table.is_dynamic(&binders))
	table.feature_state(&binders, &mln_engine.Feature_States{}, &mln_engine.Tile_Layer{})

	uniforms := mln_builtins.circle_binders_uniforms(&properties)
	defer delete(uniforms.names)
	testing.expect_value(t, len(uniforms.names), 5)
	paint := mln_builtins.circle_binders_bind_paint(
		&binders,
		&mln_engine.Resources{},
		&mln_engine.Bucket_Geometry{},
		&properties,
	)
	defer mln_engine.paint_attributes_destroy(&paint)
	testing.expect(t, len(paint.read) == 2 && paint.read[0].name == "color" && paint.read[1].name == "radius")
	testing.expect_value(t, len(paint.uniforms.names), 5)
	testing.expect_value(t, paint.vertices, 80)

	copy := table.clone(&binders)
	defer table.destroy(&copy)
	testing.expect_value(t, len(copy.interleaved_vertex_buffer.shared_vertex_vector.data), 80)

	w: mln_wire.Writer
	defer mln_wire.writer_destroy(&w)
	table.write(&binders, &w)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	back, ok := table.read(&r)
	defer table.destroy(&back)
	testing.expect(t, ok && len(r.bytes) == 0)
	testing.expect_value(t, back.circle_radius.offset, binders.circle_radius.offset)
}

// A step takes each property's value, and the most that any binder needs.
@(test)
port__derive_gen__binders_step_to_a_layer_s_paint_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties: mln_style.Circle_Paint_Properties(.Possibly_Evaluated)
	properties.circle_radius.constant = 5
	table := mln_builtins.circle_binders_table()
	binders := table.new(&properties, 10)
	defer table.destroy(&binders)
	testing.expect_value(t, table.step(&binders, &properties), mln_engine.Paint_Step.Unchanged)
	properties.circle_radius.constant = 7
	testing.expect_value(t, table.step(&binders, &properties), mln_engine.Paint_Step.Updated)
	testing.expect_value(t, binders.circle_radius.value, 7)
	per_feature := circle_evaluated()
	defer mln_style.circle_paint_properties_destroy(&per_feature)
	testing.expect_value(t, table.step(&binders, &per_feature), mln_engine.Paint_Step.Rebuild)
}

@(test)
port__derive_gen__binders_make_feature_rows_of_whole_texels :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := circle_evaluated()
	defer mln_style.circle_paint_properties_destroy(&properties)
	rows := mln_builtins.circle_row_binders_make(&properties, 10)
	defer mln_builtins.circle_row_binders_destroy(&rows)
	// The stand-in's radius is composite, so each field has two stops.
	testing.expect(t, !mln_builtins.circle_row_binders_source_rows(&rows))
	testing.expect_value(t, rows.interleaved_vertex_buffer.stride, 48)
	testing.expect_value(t, rows.circle_radius.offset, 32)
	fixed := mln_builtins.circle_fixed_row_binders_make(&properties, 10)
	defer mln_builtins.circle_fixed_row_binders_destroy(&fixed)
	// The constant blur keeps its place.
	testing.expect_value(t, fixed.interleaved_vertex_buffer.stride, 16)
	testing.expect_value(t, fixed.circle_blur.offset, 8)

	cx := mln_engine.Populate_Context {
		length = 1,
	}
	mln_builtins.circle_fixed_row_binders_populate(&fixed, &cx)
	uniforms := mln_builtins.circle_fixed_row_binders_row_uniforms(&fixed, &properties)
	defer delete(uniforms.names)
	testing.expect(t, len(uniforms.names) == 1 && uniforms.names[0] == "blur")
}

@(test)
port__derive_gen__binders_repaint_the_rows_of_their_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := circle_evaluated()
	defer mln_style.circle_paint_properties_destroy(&properties)
	rows := mln_builtins.circle_row_binders_make(&properties, 10)
	defer mln_builtins.circle_row_binders_destroy(&rows)
	for index, row in ([?]int{4, 2}) {
		cx := mln_engine.Populate_Context {
			length = row + 1,
			index  = index,
		}
		mln_builtins.circle_row_binders_populate(&rows, &cx)
	}
	testing.expect(t, slice.equal(rows.features.indexes[:], []u32{4, 2}))

	unreadable := mln_engine.Repaint_Tile {
		zoom     = 10,
		features = 4,
	}
	_, ok := mln_builtins.circle_row_binders_repaint(&rows, &properties, &unreadable)
	testing.expect(t, !ok)

	properties.circle_radius.constant = 7
	tile := mln_engine.Repaint_Tile {
		zoom     = 10,
		features = 5,
	}
	next, repainted := mln_builtins.circle_row_binders_repaint(&rows, &properties, &tile)
	testing.expect(t, repainted && len(next.features.indexes) == 0)
	mln_builtins.circle_row_binders_replace_rows(&rows, next)
	testing.expect(t, slice.equal(rows.features.indexes[:], []u32{4, 2}))
	buffer := &rows.interleaved_vertex_buffer
	testing.expect_value(t, buffer.vertex_count, 2)
	for row in 0 ..< 2 {
		radius := buffer.shared_vertex_vector.data[row * buffer.stride + rows.circle_radius.offset:][:4]
		testing.expect_value(t, (^f32)(raw_data(radius))^, 7)
	}
}

@(test)
port__derive_gen__a_uniform_block_has_its_members_at_their_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	// block.rs's `a_block_has_its_members_at_their_offsets`.
	block := &mln_gfx.test_ubo_block
	testing.expect_value(t, block.name, "TestUBO")
	testing.expect_value(t, block.size, 144)
	Want :: struct {
		name:   string,
		ty:     mln_gfx.Member_Type,
		offset: int,
	}
	wants := []Want {
		{"matrix", mln_gfx.Member_Type_Mat4{}, 0},
		{"color", mln_gfx.Member_Type_Vec3{}, 64},
		{"flag", mln_gfx.Member_Type_Int{}, 76},
		{"lights", int(2), 80},
		{"scale", mln_gfx.Member_Type_Vec2{}, 112},
		{"count", mln_gfx.Member_Type_Uint{}, 120},
		{"pad1", mln_gfx.Member_Type_Float{}, 124},
		{"bits", mln_gfx.Member_Type_Uvec4{}, 128},
	}
	testing.expect_value(t, len(block.members), len(wants))
	for want, i in wants {
		if i < len(block.members) {
			m := block.members[i]
			testing.expect(t, m.name == want.name && m.ty == want.ty && m.offset == want.offset, want.name)
		}
	}
}

@(test)
port__derive_gen__a_uniform_block_is_its_own_draw_blocks :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Code without a context, such as a GPU backend's callback, reaches the layout.
	block_of :: proc "contextless" () -> ^mln_gfx.Block {
		return &mln_gfx.test_ubo_block
	}
	block := mln_gfx.uniform_block_block_of(mln_gfx.Test_UBO)
	testing.expect(t, block == block_of() && block.size == size_of(mln_gfx.Test_UBO))
}

@(test)
port__derive_gen__only_a_wide_flag_enum_names_its_members_with_a_switch :: proc(t: ^testing.T) {
	testkit.begin(t)
	in_arena(
		proc(t: ^testing.T) {
			// Opcodes as wide as a flag enum's bits keep the table, which code indexes.
			src := "package p\n\n// derive(Debug)\nOp :: enum u32 {\n\tRead = 0x0001,\n\tWrite = 0x0003,\n\tFlush = 0x8000,\n}\n\n// derive(Debug)\nBits :: enum u32 {\n\tLow = 1,\n\tHigh = 1 << 9,\n}\n"
			content, diags := generate_one(src, "one_derived.odin")
			testing.expectf(t, len(diags) == 0, "diags: %v", diags)
			testing.expectf(
				t,
				strings.contains(content, "\nop_debug_names := #sparse[Op]string {\n"),
				"got:\n%s",
				content,
			)
			testing.expectf(
				t,
				strings.contains(content, "\nbits_debug_name :: proc \"contextless\" (e: Bits) -> string {\n"),
				"got:\n%s",
				content,
			)
			testing.expect(t, !strings.contains(content, "bits_debug_names"))
		},
		t,
	)
}

@(test)
port__derive_gen__debug_names_are_rust_s :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, mln_style.text_fit_debug_names[.Stretch_Or_Shrink], "StretchOrShrink")
	testing.expect_value(t, mln_style.alignment_type_debug_names[.Viewport], "Viewport")
	testing.expect_value(t, mln_style.text_writing_mode_type_debug_names[.Vertical], "VerticalMode")
	// An enum whose values span too far for a table names its members with a switch.
	testing.expect_value(t, mln_style.look_debug_name(.Start), "Start")
	testing.expect_value(t, mln_style.look_debug_name(.Word_Unicode), "WordUnicode")
	testing.expect_value(t, mln_style.look_debug_name(mln_style.Look(4)), "")
	testing.expect_value(t, mln_style.interpolate(f32(1), 3, 0.5), 2)
}
