#+test
#+private file
package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// What changes of a layer lay its tiles out again, per layer type.

// Whether setting each `(name, json)` of `changes` on a copy of `layer`
// lays its tiles out again. Takes ownership of `layer`.
relayouts :: proc(t: ^testing.T, layer: Layer, changes: [][2]string) -> bool {
	layer := layer
	defer layer_destroy(&layer)
	before := erased_layer_style_retain(layer.style)
	defer erased_layer_style_release(before)
	for change in changes {
		name, json := change[0], change[1]
		value := parse_json(json)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		error := layer_set_property(&layer, name, &convertible, nil)
		testing.expectf(t, error == nil, "%s: %v", name, error)
	}
	return erased_layer_style_layout_difference(before, layer.style)
}

FILTER :: [2]string{"filter", `["==", "class", "road"]`}
HIDDEN :: [2]string{"visibility", `"none"`}

@(test)
layer__type___tests__geometry_types_relayout_on_the_filter_and_visibility :: proc(t: ^testing.T) {
	testkit.begin(t)
	for kind in ([]string{"circle", "fill", "fill-extrusion", "heatmap", "line", "symbol"}) {
		testing.expectf(t, relayouts(t, new_layer(kind, "l", "s"), {FILTER}), "%s", kind)
		testing.expectf(t, relayouts(t, new_layer(kind, "l", "s"), {HIDDEN}), "%s", kind)
	}
}

@(test)
layer__type___tests__geometry_types_relayout_on_the_source_and_source_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	for kind in ([]string{"circle", "fill", "fill-extrusion", "heatmap", "line", "symbol"}) {
		testing.expectf(t, relayouts(t, new_layer(kind, "l", "s"), {{"source", `"other"`}}), "%s", kind)
		testing.expectf(t, relayouts(t, new_layer(kind, "l", "s"), {{"source-layer", `"water"`}}), "%s", kind)
	}
}

@(test)
layer__type___tests__types_without_geometry_never_relayout :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]struct {
		kind:   string,
		change: [2]string,
	} {
		{"background", {"background-opacity", "0.5"}},
		{"color-relief", {"color-relief-opacity", "0.5"}},
		{"hillshade", {"hillshade-exaggeration", "0.1"}},
		{"raster", {"raster-opacity", "0.5"}},
	}
	for l in layers {
		testing.expectf(t, !relayouts(t, new_layer(l.kind, "l", "s"), {HIDDEN, l.change}), "%s", l.kind)
	}
}

@(test)
layer__type___tests__layout_properties_relayout :: proc(t: ^testing.T) {
	testkit.begin(t)
	changes := [?]struct {
		kind:   string,
		change: [2]string,
	} {
		{"circle", {"circle-sort-key", "1"}},
		{"fill", {"fill-sort-key", "1"}},
		{"fill-extrusion", {"fill-extrusion-rounded-corner-distance", "2"}},
		{"line", {"line-cap", `"round"`}},
		{"symbol", {"text-size", "20"}},
	}
	for c in changes {
		testing.expectf(t, relayouts(t, new_layer(c.kind, "l", "s"), {c.change}), "%s", c.kind)
	}
}

@(test)
layer__type___tests__data_driven_paint_values_relayout_and_constants_dont :: proc(t: ^testing.T) {
	testkit.begin(t)
	changes := [?][2]string {
		{"circle", "circle-color"},
		{"fill", "fill-color"},
		{"fill-extrusion", "fill-extrusion-color"},
		{"heatmap", "heatmap-weight"},
		{"line", "line-color"},
		{"symbol", "text-color"},
	}
	for c in changes {
		kind, name := c[0], c[1]
		constant := strings.has_suffix(name, "-color") ? `"#ff0000"` : "2"
		testing.expectf(t, !relayouts(t, new_layer(kind, "l", "s"), {{name, constant}}), "%s %s", kind, name)
		data_driven := strings.has_suffix(name, "-color") ? `["get", "color"]` : `["get", "weight"]`
		testing.expectf(t, relayouts(t, new_layer(kind, "l", "s"), {{name, data_driven}}), "%s %s", kind, name)
	}
}

// The spec's `cross-faded-data-driven` properties: their values are
// dependencies of the layout. Each is `(kind, name, constant, expression)`.
CROSS_FADED :: [4][4]string {
	{"fill", "fill-pattern", `"dots"`, `["get", "pattern"]`},
	{"fill-extrusion", "fill-extrusion-pattern", `"dots"`, `["get", "pattern"]`},
	{"line", "line-pattern", `"dots"`, `["get", "pattern"]`},
	{"line", "line-dasharray", "[2, 1]", `["get", "dashes"]`},
}

@(test)
layer__type___tests__cross_faded_properties_relayout_on_a_constant_or_an_expression :: proc(t: ^testing.T) {
	testkit.begin(t)
	cross_faded := CROSS_FADED
	for c in cross_faded {
		kind, name, constant, expression := c[0], c[1], c[2], c[3]
		testing.expectf(t, relayouts(t, new_layer(kind, "l", "s"), {{name, constant}}), "%s %s", name, constant)
		testing.expectf(t, relayouts(t, new_layer(kind, "l", "s"), {{name, expression}}), "%s %s", name, expression)
	}
}

@(test)
layer__type___tests__a_change_between_two_constant_patterns_relayouts :: proc(t: ^testing.T) {
	testkit.begin(t)
	cross_faded := CROSS_FADED
	for c in cross_faded {
		kind, name, constant := c[0], c[1], c[2]
		layer := new_layer(kind, "l", "s")
		value := parse_json(constant)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		testing.expect(t, layer_set_property(&layer, name, &convertible, nil) == nil)
		other := name == "line-dasharray" ? "[3, 1]" : `"stripes"`
		testing.expectf(t, relayouts(t, layer, {{name, other}}), "%s", name)
	}
}

@(test)
layer__type___tests__a_background_pattern_never_relayouts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !relayouts(t, new_layer("background", "l", "s"), {{"background-pattern", `"dots"`}}))
}

// A symbol layer with the `text-field` `text_field` and a green
// `text-color`. Free it with `layer_destroy`.
green_symbol :: proc(t: ^testing.T, text_field: string) -> Layer {
	layer := new_layer("symbol", "l", "s")
	for property in ([][2]string{{"text-field", text_field}, {"text-color", `"green"`}}) {
		name, json := property[0], property[1]
		value := parse_json(json)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		testing.expect(t, layer_set_property(&layer, name, &convertible, nil) == nil)
	}
	return layer
}

@(test)
layer__type___tests__a_constant_text_color_relayouts_while_a_section_overrides_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	overriding := green_symbol(t, `["format", "a", {"text-color": "blue"}]`)
	testing.expect(t, relayouts(t, overriding, {{"text-color", `"#ff0000"`}}))
	plain := green_symbol(t, `"a"`)
	testing.expect(t, !relayouts(t, plain, {{"text-color", `"#ff0000"`}}))
}

@(test)
layer__type___tests__fill_rounded_corners_relayout_only_when_they_turn_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	name :: "fill-rounded-corner-distance"
	zoom_function :: `["interpolate", ["linear"], ["zoom"], 10, 0, 16, 20]`
	rounded :: proc(t: ^testing.T, json_: string) -> Layer {
		layer := new_layer("fill", "l", "s")
		value := parse_json(json_)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		testing.expect(t, layer_set_property(&layer, name, &convertible, nil) == nil)
		return layer
	}
	// (from, to, whether the change lays the tiles out again)
	cases := [?]struct {
		from:     Maybe(string),
		to:       string,
		expected: bool,
	} {
		{nil, "0", false},
		{nil, "5", true},
		{nil, zoom_function, true},
		{"5", "10", false},
		{"5", zoom_function, false},
		// Rounded tiles draw sharp corners at 0, and keep the arcs that a
		// transition down to 0 moves along.
		{"5", "0", false},
		{zoom_function, "0", false},
	}
	for c in cases {
		from, has_from := c.from.?
		layer := has_from ? rounded(t, from) : new_layer("fill", "l", "s")
		got := relayouts(t, layer, {{name, c.to}})
		testing.expectf(t, got == c.expected, "%v -> %s: %v != %v", c.from, c.to, got, c.expected)
	}
}

@(test)
layer__type___tests__fill_outlines_relayout_only_when_they_turn_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	aa :: "fill-antialias"
	outline :: "fill-outline-color"
	pattern :: "fill-pattern"
	zoom_aa :: `["step", ["zoom"], false, 10, true]`
	with_props :: proc(t: ^testing.T, props: [][2]string) -> Layer {
		layer := new_layer("fill", "l", "s")
		for prop in props {
			name, json := prop[0], prop[1]
			value := parse_json(json)
			defer serde_json.value_destroy(&value)
			convertible := convertible_from_t(&value)
			testing.expect(t, layer_set_property(&layer, name, &convertible, nil) == nil)
		}
		return layer
	}
	// Default fill-antialias is true: disabling it doesn't relayout, enabling it from false does.
	testing.expect(t, !relayouts(t, with_props(t, {}), {{aa, "false"}}))
	testing.expect(t, !relayouts(t, with_props(t, {}), {{aa, "true"}}))
	testing.expect(t, !relayouts(t, with_props(t, {}), {{aa, zoom_aa}}))
	testing.expect(t, relayouts(t, with_props(t, {{aa, "false"}}), {{aa, "true"}}))
	testing.expect(t, relayouts(t, with_props(t, {{aa, "false"}}), {{aa, zoom_aa}}))
	testing.expect(t, relayouts(t, with_props(t, {{aa, "false"}}), {{aa, "null"}}))
	// Setting a constant fill-outline-color while antialias is false still doesn't draw outlines.
	testing.expect(t, !relayouts(t, with_props(t, {{aa, "false"}}), {{outline, `"#ff0000"`}}))
	// Pattern + constant fill-outline-color suppresses outlines; removing outline-color re-enables them.
	testing.expect(t, !relayouts(t, with_props(t, {{pattern, `"dots"`}}), {{outline, `"#ff0000"`}}))
	testing.expect(t, relayouts(t, with_props(t, {{pattern, `"dots"`}, {outline, `"#ff0000"`}}), {{outline, "null"}}))
}

@(test)
layer__type___tests__fill_extrusion_wall_occlusion_relayouts_only_when_it_turns_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	intensity :: "fill-extrusion-ambient-occlusion-wall-intensity"
	radius :: "fill-extrusion-ambient-occlusion-wall-radius"
	zoom_fn :: `["interpolate", ["linear"], ["zoom"], 10, 0, 16, 0.5]`
	with_props :: proc(t: ^testing.T, props: [][2]string) -> Layer {
		layer := new_layer("fill-extrusion", "l", "s")
		for prop in props {
			name, json := prop[0], prop[1]
			value := parse_json(json)
			defer serde_json.value_destroy(&value)
			convertible := convertible_from_t(&value)
			testing.expect(t, layer_set_property(&layer, name, &convertible, nil) == nil)
		}
		return layer
	}
	testing.expect(t, !relayouts(t, with_props(t, {}), {{intensity, "0"}}))
	testing.expect(t, relayouts(t, with_props(t, {}), {{intensity, "0.5"}}))
	testing.expect(t, relayouts(t, with_props(t, {}), {{intensity, zoom_fn}}))
	testing.expect(t, !relayouts(t, with_props(t, {{intensity, "0.5"}}), {{intensity, "0.8"}}))
	testing.expect(t, !relayouts(t, with_props(t, {{intensity, "0.5"}}), {{intensity, "0"}}))
	testing.expect(t, !relayouts(t, with_props(t, {{intensity, "0.5"}, {radius, "0"}}), {{intensity, "0.8"}}))
	testing.expect(t, relayouts(t, with_props(t, {{intensity, "0.5"}, {radius, "0"}}), {{radius, "3"}}))
}

// Style data reads back as it was written, and what a truncated message holds
// is dropped, wherever it ends.
@(test)
port__layer__type___a_truncated_style_reads_nothing_and_frees_what_it_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	layer := new_layer("symbol", "l", "s")
	defer layer_destroy(&layer)
	properties := [][2]string {
		FILTER,
		{"text-field", `["get", "name"]`},
		{"text-font", `["a", "b"]`},
		{"text-color", `["get", "color"]`},
		{"visibility", `["global-state", "shown"]`},
	}
	for property in properties {
		value := parse_json(property[1])
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		testing.expect(t, layer_set_property(&layer, property[0], &convertible, nil) == nil)
	}
	style := layer.style
	w := mln_wire.writer_make()
	erased_layer_style_write(style, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect(t, write_err == nil)

	layer_type := layer_type_entry_instance(&symbol_style_layer_type)
	testing.expect_value(t, erased_style_layer_type_name(&layer_type.erased_style_layer_type), "symbol")
	testing.expect(t, erased_style_layer_type_filter_reads_camera(&layer_type.erased_style_layer_type))
	for n in 0 ..= len(bytes_) {
		parts := style_registry_parts(registry)
		r := mln_wire.Reader {
			bytes    = bytes_[:n],
			context_ = parts[:],
		}
		read, ok := erased_style_layer_type_read_style(&layer_type.erased_style_layer_type, &r)
		defer erased_layer_style_release(read)
		testing.expectf(t, ok == (n == len(bytes_)), "%d of %d bytes", n, len(bytes_))
		if ok {
			testing.expect(t, !erased_layer_style_layout_difference(style, read))
			testing.expect(t, layer_style_recover_ref(Fill, read) == nil)
			recovered := layer_style_recover(Symbol, read)
			testing.expect_value(t, recovered.id, "l")
			support.arc_release(recovered)
		}
	}
}

// ---------------------------------------------------------------------------
// Golden tests
//
// testdata/style-layer-01/README.md describes the scripts and the oracle that
// writes their golden output.

// What a script's commands print, as the oracle prints it.
Golden :: struct {
	out: strings.Builder, // Temp memory.
}

// Writes a log event as the oracle's subscriber prints it.
golden_event :: proc(data: rawptr, event: ^support.Event) {
	b := &(^Golden)(data).out
	level := event.level == .Warn ? "WARN" : fmt.tprint(event.level)
	fmt.sbprintf(b, "  log %s %s %s", level, event.target, event.message)
	for field in event.fields {
		fmt.sbprintf(b, " %s=%v", field.name, field.value)
	}
	strings.write_byte(b, '\n')
}

golden_file :: proc(t: ^testing.T, name: string) -> string {
	path := testkit.package_file(strings.concatenate({"testdata/style-layer-01/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, err == nil, "%s: %v", path, err)
	return string(data)
}

// Expects what `run` printed to be the golden file `name`, line by line.
expect_golden :: proc(t: ^testing.T, run: ^Golden, name: string) {
	expected := strings.split_lines(golden_file(t, name), context.temp_allocator)
	actual := strings.split_lines(strings.to_string(run.out), context.temp_allocator)
	testing.expect_value(t, len(actual), len(expected))
	step: string
	failures := 0
	for i in 0 ..< min(len(actual), len(expected)) {
		if strings.has_prefix(expected[i], "# ") {
			step = expected[i]
		}
		if actual[i] != expected[i] {
			testing.expectf(t, false, "step %s, line %d:\n%s\nnot Rust's\n%s", step, i + 1, actual[i], expected[i])
			if failures += 1; failures == 5 {
				break
			}
		}
	}
}

// `value` as JSON. Takes ownership of `value`.
golden_json :: proc(value: Feature_Value) -> string {
	value := value
	defer feature_value_destroy(&value)
	json := value_to_json(&value)
	defer serde_json.value_destroy(&json)
	return serde_json.to_string(json, context.temp_allocator)
}

// `property`'s kind and value. Takes ownership of `property`.
golden_property :: proc(property: Style_Property) -> string {
	property := property
	defer style_property_destroy(&property)
	json := value_to_json(&property.value)
	defer serde_json.value_destroy(&json)
	kinds := [Kind]string {
		.Undefined  = "Undefined",
		.Constant   = "Constant",
		.Expression = "Expression",
		.Transition = "Transition",
	}
	return fmt.tprintf("%s %s", kinds[property.kind], serde_json.to_string(json, context.temp_allocator))
}

golden_dependency :: proc(dependency: Dependencies) -> string {
	b := strings.builder_make(context.temp_allocator)
	dependencies_format(&b, dependency)
	return strings.to_string(b)
}

// The bytes that `w` holds, in hexadecimal. Uses `w` up.
golden_hex :: proc(t: ^testing.T, w: mln_wire.Writer) -> string {
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect(t, err == nil)
	b := strings.builder_make(context.temp_allocator)
	for byte_ in bytes_ {
		fmt.sbprintf(&b, "%02x", byte_)
	}
	return strings.to_string(b)
}

// The items of a set that `collect` fills, joined.
golden_refs :: proc(set: ^Sorted_Set(string)) -> string {
	return strings.join(sorted_set_iter(set), ",", context.temp_allocator)
}

// `["test:host"]`, a number that only the host knows.
Host :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: Dynamic_Evaluator,
}

@(rodata)
host_vtable := Dynamic_Evaluator_VTable {
	evaluate = proc(
		_: ^Dynamic_Evaluator,
		_: []Expr,
		_: ^Evaluation_Context,
		_: runtime.Allocator,
	) -> (
		value: Expression_Value,
		err: Evaluation_Error,
	) {
		return 2.5, nil
	},
}

// The built-in functions and `test:host`: a strong reference.
golden_functions :: proc(t: ^testing.T) -> ^Functions {
	functions := functions_make()
	testing.expect(t, register_builtin_functions(&functions) == nil)
	host := support.arc_create(Host{})
	host.dynamic_evaluator = {
		owner  = &host.arc,
		vtable = &host_vtable,
	}
	overloads := make([dynamic]Dynamic_Overload)
	append(
		&overloads,
		Dynamic_Overload {
			result = Type_Number{},
			params = make([dynamic]Type),
			dependencies = {.Host},
			eval = &host.dynamic_evaluator,
		},
	)
	testing.expect(t, functions_add_dynamic(&functions, "test:host", overloads) == nil)
	return support.arc_create(functions, functions_destroy)
}

// A registry of `layer_types`, whose references it takes over: a strong
// reference.
golden_registry :: proc(
	t: ^testing.T,
	layer_types: []^Erased_Style_Layer_Type,
	experimental := false,
) -> ^Style_Registry {
	registry := style_registry_make(golden_functions(t), layer_types, {}, {}, {map_projection_mercator()})
	if experimental {
		style_registry_enable_experimental_style(&registry)
	}
	return support.arc_create(registry, style_registry_destroy)
}

// The global state `json_` describes.
golden_state :: proc(json_: string) -> Global_State_Map {
	json := parse_json(json_)
	defer serde_json.value_destroy(&json)
	convertible := convertible_from_t(&json)
	state, _ := feature_value_into_object(convertible_clone_value(&convertible))
	return state
}

// What tile workers, the tile store and the map read of a layer.
golden_layer :: proc(t: ^testing.T, b: ^strings.Builder, layer: ^Layer, registry: ^Style_Registry) {
	style := layer.style
	info := layer_info(layer)
	strings.write_string(b, "  ")
	layer_debug_format(b, layer)
	strings.write_byte(b, ' ')
	erased_layer_style_debug_format(b, style)
	source_kinds, visibilities := source_kind_debug_names, visibility_type_debug_names
	fmt.sbprintf(
		b,
		" LayerTypeInfo {{ name: %q, source: %s, from_json: %v }} %s\n",
		info.name,
		source_kinds[info.source],
		info.from_json,
		visibilities[layer_visibility(layer)],
	)
	fmt.sbprintf(b, "  json %s\n  zooms ", golden_json(layer_serialize(layer)))
	support.write_rust_debug_f64(b, layer_min_zoom(layer))
	strings.write_byte(b, ' ')
	support.write_rust_debug_f64(b, layer_max_zoom(layer))
	fmt.sbprintf(b, "\n  visibility %s\n", golden_json(layer_visibility_expression(layer)))
	fmt.sbprintf(b, "  layout %s\n", golden_dependency(erased_layer_style_layout_dependencies(style)))
	keys := sorted_set_make(string, value_object_destroy_key)
	defer sorted_set_destroy(&keys)
	erased_layer_style_collect_layout_global_state_refs(style, &keys)
	names := sorted_set_make(string, value_object_destroy_key)
	defer sorted_set_destroy(&names)
	erased_layer_style_collect_layout_host_function_refs(style, &names)
	fmt.sbprintf(b, "  state %s host %s\n", golden_refs(&keys), golden_refs(&names))
	stacks := font_stacks({style})
	defer sorted_set_destroy(&stacks)
	strings.write_string(b, "  fonts [")
	for stack, i in sorted_set_iter(&stacks) {
		strings.write_string(b, "[" if i == 0 else ", [")
		for name, j in stack {
			fmt.sbprintf(b, "%q" if j == 0 else ", %q", name)
		}
		strings.write_byte(b, ']')
	}
	urls := resource_urls({style})
	defer sorted_set_destroy(&urls)
	fmt.sbprintf(b, "]\n  urls %s\n", golden_refs(&urls))
	elevation := erased_layer_style_content_elevation(style)
	fmt.sbprintf(
		b,
		"  elevation %s %v\n",
		golden_property(property_value_style_property(elevation)) if elevation != nil else "none",
		erased_layer_style_reports_bucket_elevation(style),
	)
	groups := erased_layer_style_collision_groups(style)
	fmt.sbprintf(
		b,
		"  groups %s\n",
		golden_property(property_value_style_property(groups)) if groups != nil else "none",
	)

	w := mln_wire.writer_make()
	erased_layer_style_write(style, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect(t, write_err == nil)
	strings.write_string(b, "  wire ")
	for byte_ in bytes_ {
		fmt.sbprintf(b, "%02x", byte_)
	}
	layer_type := erased_layer_style_layer_type(style)
	defer erased_style_layer_type_release(layer_type)
	parts := style_registry_parts(registry)
	r := mln_wire.Reader {
		bytes    = bytes_[:],
		context_ = parts[:],
	}
	read, ok := erased_style_layer_type_read_style(layer_type, &r)
	defer erased_layer_style_release(read)
	if !testing.expect(t, ok) {
		return
	}
	w = mln_wire.writer_make()
	erased_layer_style_write(read, &w)
	again, again_err := mln_wire.writer_finish(w)
	defer delete(again)
	testing.expect(t, again_err == nil)
	fmt.sbprintf(
		b,
		"\n  read %d %v %v\n",
		len(r.bytes),
		slice.equal(again[:], bytes_[:]),
		erased_layer_style_layout_difference(style, read),
	)
	copy_ := layer_clone_ref(layer, "copy")
	defer layer_destroy(&copy_)
	fmt.sbprintf(b, "  copy %s\n", golden_json(layer_serialize(&copy_)))
}

// The paint of `layer`, a `T` layer, evaluated for a frame without a
// transition; not ok for another type's. Free it with the type's
// `destroy_evaluated`.
golden_evaluated :: proc(
	t: ^testing.T,
	b: ^strings.Builder,
	type: ^Style_Layer_Type_Type($T),
	layer: ^Layer,
) -> (
	evaluated: intrinsics.type_field_type(T, "evaluated"),
	ok: bool,
) {
	style := layer_style_recover_ref(T, layer.style)
	if style == nil {
		return
	}
	set := &type.paint_set
	parameters := property_evaluation_parameters_make(3.25)
	defer property_evaluation_parameters_destroy(&parameters)
	parameters.global_state = shared_state(`{"width": 3, "name": "blue"}`)
	transitioning := set.untransitioned(&style.paint)
	defer set.destroy_transitioning(&transitioning)
	previous: intrinsics.type_field_type(T, "evaluated")
	evaluated = set.evaluate_with_previous(&transitioning, &parameters, &previous)
	// A derived set adds the names its expressions own, not copies.
	keys := sorted_set_make(string, nil, allocator = context.temp_allocator)
	set.collect_evaluated_global_state_refs(&evaluated, &keys)
	names := sorted_set_make(string, nil, allocator = context.temp_allocator)
	set.collect_evaluated_host_function_refs(&evaluated, &names)
	blends := layer_blend_type_debug_names
	fmt.sbprintf(
		b,
		"  evaluated %s %s %s mask %b state %s host %s\n",
		blends[type.layer_blend(&evaluated) if type.layer_blend != nil else .Normal],
		golden_dependency(set.dependencies(&transitioning)),
		golden_dependency(set.evaluated_dependencies(&evaluated)),
		set.constants_mask(&evaluated),
		golden_refs(&keys),
		golden_refs(&names),
	)
	w := mln_wire.writer_make()
	set.write_evaluated(&evaluated, &w)
	fmt.sbprintf(b, "  paint %s\n", golden_hex(t, w))
	return evaluated, true
}

shared_state :: proc(json_: string) -> ^Shared_Global_State_Map {
	return support.arc_create(
		Shared_Global_State_Map{global_state_map = golden_state(json_)},
		shared_global_state_map_destroy,
	)
}

golden_paint :: proc(t: ^testing.T, b: ^strings.Builder, layer: ^Layer) {
	destroy :: proc(t: ^testing.T, b: ^strings.Builder, type: ^Style_Layer_Type_Type($T), layer: ^Layer) {
		evaluated, ok := golden_evaluated(t, b, type, layer)
		if ok {
			type.paint_set.destroy_evaluated(&evaluated)
		}
	}
	destroy(t, b, &fill_style_layer_type, layer)
	destroy(t, b, &line_style_layer_type, layer)
	destroy(t, b, &circle_style_layer_type, layer)
	destroy(t, b, &raster_style_layer_type, layer)
	destroy(t, b, &background_style_layer_type, layer)
	destroy(t, b, &hillshade_style_layer_type, layer)
	destroy(t, b, &color_relief_style_layer_type, layer)
	destroy(t, b, &fill_extrusion_style_layer_type, layer)
	destroy(t, b, &heatmap_style_layer_type, layer)
	symbol, is_symbol := golden_evaluated(t, b, &symbol_style_layer_type, layer)
	if !is_symbol {
		return
	}
	defer symbol_paint_properties_destroy(&symbol)
	style := layer_style_recover_ref(Symbol, layer.style)
	// The paint with the overrides of the text's sections, if it has any.
	paint, changed := symbol_paint_for_evaluation(style)
	defer symbol_paint_properties_destroy(&paint)
	state := shared_state(`{"width": 3, "name": "blue"}`)
	defer support.arc_release(state)
	for global_state in ([]^Shared_Global_State_Map{nil, state}) {
		parameters := property_evaluation_parameters_make(3.25)
		defer property_evaluation_parameters_destroy(&parameters)
		parameters.global_state = support.arc_clone(global_state)
		transitioning := symbol_paint_properties_untransitioned(&paint if changed else &style.paint)
		defer symbol_paint_properties_destroy(&transitioning)
		previous: Symbol_Paint_Properties(.Possibly_Evaluated)
		overridden := symbol_paint_properties_evaluate_with_previous(&transitioning, &parameters, &previous)
		defer symbol_paint_properties_destroy(&overridden)
		w := mln_wire.writer_make()
		symbol_paint_properties_write(&overridden, &w)
		fmt.sbprintf(b, "  overrides %s\n", golden_hex(t, w))
	}
}

// Whether going from each of `before` to `layer`, and back, changes the
// layout.
golden_differences :: proc(b: ^strings.Builder, layer: ^Layer, before: []Layer) {
	strings.write_string(b, "  differs ")
	for &other in before {
		bits := 0
		bits |= 1 if erased_layer_style_layout_difference(other.style, layer.style) else 0
		bits |= 2 if erased_layer_style_layout_difference(layer.style, other.style) else 0
		strings.write_int(b, bits)
	}
	strings.write_byte(b, '\n')
}

// Sets the property that `args`, `<name>\t<scope>\t<json>`, says.
golden_set :: proc(b: ^strings.Builder, layer: ^Layer, args: string) {
	fields := strings.split(args, "\t", context.temp_allocator)
	scope: Maybe(Property_Scope)
	switch fields[1] {
	case "paint":
		scope = .Paint
	case "layout":
		scope = .Layout
	}
	value := parse_json(fields[2])
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	before := layer_clone(layer)
	defer layer_destroy(&before)
	error, failed := layer_set_property(layer, fields[0], &convertible, scope).?
	fmt.sbprintf(
		b,
		"  %s%s new %v property %s differs %v\n",
		"err " if failed else "ok",
		error.message,
		before.style != layer.style,
		golden_property(layer_property(layer, fields[0])),
		erased_layer_style_layout_difference(before.style, layer.style),
	)
}

// Each built-in layer type's layers are made, changed, compared, evaluated and
// encoded as in the golden file.
@(test)
port__layer__type___layers_are_as_rust_makes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	types :: proc() -> [10]^Erased_Style_Layer_Type {
		return {
			style_entry(&fill_style_layer_type),
			style_entry(&line_style_layer_type),
			style_entry(&circle_style_layer_type),
			style_entry(&symbol_style_layer_type),
			style_entry(&raster_style_layer_type),
			style_entry(&background_style_layer_type),
			style_entry(&hillshade_style_layer_type),
			style_entry(&color_relief_style_layer_type),
			style_entry(&fill_extrusion_style_layer_type),
			style_entry(&heatmap_style_layer_type),
		}
	}
	plain_types, experimental_types := types(), types()
	plain := golden_registry(t, plain_types[:])
	defer support.arc_release(plain)
	experimental := golden_registry(t, experimental_types[:], true)
	defer support.arc_release(experimental)
	layers: [dynamic]Layer
	defer {
		support.destroy_list(&layers, layer_destroy)
	}

	run := Golden{strings.builder_make(context.temp_allocator)}
	b := &run.out
	{
		subscriber := support.Subscriber {
			data        = &run,
			event       = golden_event,
			text_logger = context.logger,
		}
		context.logger = support.subscriber_logger(&subscriber)
		script := strings.trim_suffix(golden_file(t, "layers.txt"), "\n")
		for line, i in strings.split_lines(script, context.temp_allocator) {
			fmt.sbprintf(b, "# %d\n", i + 1)
			switch line[0] {
			case 'L', 'X':
				registry := experimental if line[0] == 'X' else plain
				document := parse_json(line[2:])
				defer serde_json.value_destroy(&document)
				convertible := convertible_from_t(&document)
				error: Convertible_Error
				defer convertible_error_destroy(&error)
				layer, ok := convert_layer(registry, &convertible, &error)
				if !ok {
					fmt.sbprintf(b, "  err %s\n", error.message)
					continue
				}
				golden_layer(t, b, &layer, registry)
				golden_paint(t, b, &layer)
				golden_differences(b, &layer, layers[:])
				append(&layers, layer)
			case 'S':
				golden_set(b, &layers[len(layers) - 1], line[2:])
			case 'V':
				layer := &layers[len(layers) - 1]
				state := golden_state(line[2:])
				defer sorted_map_destroy(&state)
				layer_reevaluate_visibility(layer, &state)
				visibilities := visibility_type_debug_names
				fmt.sbprintf(
					b,
					"  %s %s\n",
					visibilities[layer_visibility(layer)],
					golden_json(layer_serialize(layer)),
				)
			}
		}
	}
	expect_golden(t, &run, "layers.golden.txt")
}

// The style data of layers of each built-in type prints as in the golden file,
// its filter and its property sets included.
@(test)
port__layer__type___style_data_prints_as_rust_prints_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	types := [10]^Erased_Style_Layer_Type {
		style_entry(&fill_style_layer_type),
		style_entry(&line_style_layer_type),
		style_entry(&circle_style_layer_type),
		style_entry(&symbol_style_layer_type),
		style_entry(&raster_style_layer_type),
		style_entry(&background_style_layer_type),
		style_entry(&hillshade_style_layer_type),
		style_entry(&color_relief_style_layer_type),
		style_entry(&fill_extrusion_style_layer_type),
		style_entry(&heatmap_style_layer_type),
	}
	registry := golden_registry(t, types[:], true)
	defer support.arc_release(registry)
	show :: proc(b: ^strings.Builder, $T: typeid, layer: ^Layer) {
		if style := layer_style_recover_ref(T, layer.style); style != nil {
			strings.write_string(b, "  ")
			layer_style_debug_format(b, style)
			strings.write_byte(b, '\n')
		}
	}

	run := Golden{strings.builder_make(context.temp_allocator)}
	b := &run.out
	last: Layer
	defer layer_destroy(&last)
	{
		subscriber := support.Subscriber {
			data        = &run,
			event       = golden_event,
			text_logger = context.logger,
		}
		context.logger = support.subscriber_logger(&subscriber)
		script := strings.trim_suffix(golden_file(t, "debug.txt"), "\n")
		for line, i in strings.split_lines(script, context.temp_allocator) {
			fmt.sbprintf(b, "# %d\n", i + 1)
			if line[0] == 'L' {
				document := parse_json(line[2:])
				defer serde_json.value_destroy(&document)
				convertible := convertible_from_t(&document)
				error: Convertible_Error
				defer convertible_error_destroy(&error)
				layer, ok := convert_layer(registry, &convertible, &error)
				if !testing.expect(t, ok, error.message) {
					continue
				}
				layer_destroy(&last)
				last = layer
			} else {
				filter := &erased_layer_style_base(last.style).filter
				_, _ = filter_property_keys(filter)
				_ = filter_expression_hash(filter)
				_, _ = filter_equality(filter)
				_ = filter_tile_filter(filter)
			}
			show(b, Fill, &last)
			show(b, Line, &last)
			show(b, Circle, &last)
			show(b, Symbol, &last)
			show(b, Raster, &last)
			show(b, Background, &last)
			show(b, Hillshade, &last)
			show(b, Color_Relief, &last)
			show(b, Fill_Extrusion, &last)
			show(b, Heatmap, &last)
		}
	}
	expect_golden(t, &run, "debug.golden.txt")
}

// One property of a dynamic layer type: the letters of `flags` say what it
// is. `d` data-driven, `l` laid out by, `t` transitions, `r`/`R` a resource
// that drawing/layout reads. Takes ownership of `default`.
golden_prop :: proc(
	name: string,
	scope: Property_Scope,
	flags: string,
	default: Dynamic_Default,
) -> Dynamic_Property_Desc {
	usage: Resource_Use
	if strings.contains(flags, "r") {
		usage |= {.Draw}
	}
	if strings.contains(flags, "R") {
		usage |= {.Layout}
	}
	resource: Maybe(Resource_Spec)
	if usage != {} {
		resource = Resource_Spec{usage, 3}
	}
	return Dynamic_Property_Desc {
		name = strings.clone(name),
		scope = scope,
		data_driven = strings.contains(flags, "d"),
		default = default,
		paint_lays_out = strings.contains(flags, "l"),
		resource = resource,
		transitions = strings.contains(flags, "t"),
	}
}

golden_kinds :: proc() -> [8]struct {
		name:    string,
		default: Dynamic_Default,
	} {
	variants := make([dynamic]string)
	append(&variants, strings.clone("flat"), strings.clone("lit"), strings.clone("raised"))
	return {
		{"float", f32(4.0)},
		{"bool", true},
		{"color", COLOR_RED},
		{"vec2", [2]f32{1.0, 2.0}},
		{"latlng", Lat_Lng{10.0, 20.0}},
		{"rotation", rotation_make(30.0)},
		{"string", strings.clone("hi")},
		{"enum", Dynamic_Default_Enum{variants, 1}},
	}
}

golden_dynamic_types :: proc(t: ^testing.T) -> [4]^Dynamic_Style_Layer_Type {
	all, map_: [dynamic]Dynamic_Property_Desc
	kinds := golden_kinds()
	for &kind in kinds {
		name :: proc(prefix, name: string) -> string {
			return strings.concatenate({prefix, name}, context.temp_allocator)
		}
		append(&all, golden_prop(name("z-", kind.name), .Paint, "dt", dynamic_default_clone(&kind.default)))
		append(&all, golden_prop(name("a-", kind.name), .Layout, "d", dynamic_default_clone(&kind.default)))
		append(&all, golden_prop(name("l-", kind.name), .Paint, "l", dynamic_default_clone(&kind.default)))
		append(&map_, golden_prop(name("m-", kind.name), .Paint, "dt", new_clone(kind.default)))
	}
	append(&map_, golden_prop("clear", .Paint, "t", new_clone(Dynamic_Default(COLOR_NONE))))
	files, raster: [dynamic]Dynamic_Property_Desc
	append(
		&files,
		golden_prop("layout-file", .Layout, "dR", strings.clone("default.glb")),
		golden_prop("both-file", .Layout, "drR", strings.clone("")),
		golden_prop("plain", .Layout, "", strings.clone("not a file")),
		golden_prop("paint-file", .Paint, "r", strings.clone("paint.glb")),
		golden_prop("paint-plain", .Paint, "t", strings.clone("not a file")),
	)
	append(&raster, golden_prop("x", .Layout, "", f32(1.0)))
	make_type :: proc(
		t: ^testing.T,
		name: string,
		source: Source_Kind,
		properties: [dynamic]Dynamic_Property_Desc,
		reports_content_elevation: bool,
	) -> ^Dynamic_Style_Layer_Type {
		type, err := dynamic_style_layer_type_create(
			{
				info = Layer_Type_Info{name = name, source = source, from_json = true},
				properties = properties,
				reports_content_elevation = reports_content_elevation,
			},
		)
		testing.expect(t, err == nil, name)
		return type
	}
	return {
		make_type(t, "test:all", .Geometry, all, false),
		make_type(t, "test:map", .Geometry, map_, true),
		make_type(t, "test:files", .Geometry, files, true),
		make_type(t, "test:raster", .Raster, raster, false),
	}
}

golden_color :: proc(t: ^testing.T, color: Color) -> string {
	color := color
	w := mln_wire.writer_make()
	color_write(&color, &w)
	return golden_hex(t, w)
}

// `value` by each of its getters.
golden_getters :: proc(
	t: ^testing.T,
	b: ^strings.Builder,
	value: ^Dynamic_Evaluated,
	feature: ^Geometry_Tile_Feature,
) {
	maybe_float :: proc(value: f32, ok: bool) -> string {
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_debug_maybe(&b, Maybe(f32)(value) if ok else nil, support.write_rust_debug_f32)
		return strings.to_string(b)
	}
	floats :: proc(values: ..f64) -> string {
		b := strings.builder_make(context.temp_allocator)
		for value, i in values {
			strings.write_string(&b, " " if i > 0 else "")
			support.write_rust_debug_f64(&b, value)
		}
		return strings.to_string(b)
	}
	maybe_index :: proc(index: u32, ok: bool) -> string {
		return fmt.tprintf("Some(%d)", index) if ok else "None"
	}
	context_ := Evaluation_Context {
		zoom    = 3.25,
		feature = feature,
	}
	variants := []string{"raised", "lit"}
	keys := sorted_set_make(string, value_object_destroy_key)
	defer sorted_set_destroy(&keys)
	dynamic_evaluated_collect_global_state_refs(value, &keys)
	names := sorted_set_make(string, value_object_destroy_key)
	defer sorted_set_destroy(&names)
	dynamic_evaluated_collect_host_function_refs(value, &names)
	fmt.sbprintf(
		b,
		"    %v %s state %s host %s",
		dynamic_evaluated_is_constant(value),
		golden_dependency(dynamic_evaluated_dependencies(value)),
		golden_refs(&keys),
		golden_refs(&names),
	)
	w := mln_wire.writer_make()
	dynamic_value_write(value, &w)
	fmt.sbprintf(b, " wire %s", golden_hex(t, w))
	if _, ok := dynamic_value_uniform_float(value); ok {
		uniform := maybe_float(dynamic_value_uniform_float(value))
		or_default := maybe_float(dynamic_evaluated_constant_or_float(value, 9.0), true)
		fmt.sbprintf(
			b,
			" float %s %s %s %s",
			uniform[len("Some("):len(uniform) - 1],
			maybe_float(dynamic_value_evaluate_float(value, &context_)),
			maybe_float(dynamic_evaluated_constant_float(value)),
			or_default[len("Some("):len(or_default) - 1],
		)
	}
	if v, ok := dynamic_value_uniform_bool(value); ok {
		fmt.sbprintf(b, " bool %v Some(%v)", v, dynamic_value_evaluate_bool(value, &context_) or_else !v)
	}
	if v, ok := dynamic_value_uniform_color(value); ok {
		evaluated, _ := dynamic_value_evaluate_color(value, &context_)
		_, is_constant := dynamic_evaluated_constant_color(value)
		fmt.sbprintf(
			b,
			" color %s %s %v %s",
			golden_color(t, v),
			golden_color(t, evaluated),
			is_constant,
			golden_color(t, dynamic_evaluated_constant_or_color(value, COLOR_BLUE)),
		)
	}
	if v, ok := dynamic_value_uniform_vec2(value); ok {
		strings.write_string(b, " vec2")
		evaluated, _ := dynamic_value_evaluate_vec2(value, &context_)
		for pair in ([][2]f32{v, evaluated}) {
			strings.write_string(b, " [")
			support.write_rust_debug_f32(b, pair.x)
			strings.write_string(b, ", ")
			support.write_rust_debug_f32(b, pair.y)
			strings.write_byte(b, ']')
		}
	}
	if v, ok := dynamic_value_uniform_lat_lng(value); ok {
		e, _ := dynamic_value_evaluate_lat_lng(value, &context_)
		fmt.sbprintf(b, " latlng %s", floats(v.lat, v.lon, e.lat, e.lon))
	}
	if v, ok := dynamic_value_uniform_rotation(value); ok {
		e, _ := dynamic_value_evaluate_rotation(value, &context_)
		fmt.sbprintf(b, " rotation %s", floats(v.angle, e.angle))
	}
	if v, ok := dynamic_evaluated_uniform_str(value); ok {
		evaluated, _ := dynamic_evaluated_evaluate_string(value, &context_, context.temp_allocator)
		fmt.sbprintf(
			b,
			" string %q %q %v %v index %s %s",
			v,
			evaluated,
			dynamic_evaluated_as_string(value) != nil,
			dynamic_evaluated_as_enum(value) != nil,
			maybe_index(dynamic_evaluated_enum_index(value, variants, 5)),
			maybe_index(dynamic_evaluated_evaluate_enum_index(value, &context_, variants, 5)),
		)
	}
	fmt.sbprintf(b, " key %v", dynamic_evaluated_map_is_constant(value, "a"))
	if m := dynamic_evaluated_as_map(value); m != nil {
		for key in dynamic_map_value_keys(m, context.temp_allocator) {
			color, has_color := dynamic_map_value_constant_color(m, key)
			text, has_text := dynamic_map_value_constant_str(m, key)
			fmt.sbprintf(
				b,
				" %s=%v/%s/%s/%s",
				key,
				dynamic_map_value_is_key_constant(m, key),
				maybe_float(dynamic_map_value_constant_float(m, key)),
				golden_color(t, color) if has_color else "None",
				fmt.tprintf("Some(%q)", text) if has_text else "None",
			)
		}
	}
	strings.write_byte(b, '\n')
}

golden_dynamic_paint :: proc(
	t: ^testing.T,
	b: ^strings.Builder,
	registry: ^Style_Registry,
	paint: ^Dynamic_Evaluated_Paint,
	layer_type: ^Dynamic_Style_Layer_Type,
	before: ^Dynamic_Evaluated_Paint,
	feature: ^Geometry_Tile_Feature,
) {
	keys := sorted_set_make(string, value_object_destroy_key)
	defer sorted_set_destroy(&keys)
	dynamic_evaluated_paint_collect_global_state_refs(paint, &keys)
	names := sorted_set_make(string, value_object_destroy_key)
	defer sorted_set_destroy(&names)
	dynamic_evaluated_paint_collect_host_function_refs(paint, &names)
	w := mln_wire.writer_make()
	dynamic_evaluated_paint_write(paint, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect(t, write_err == nil)
	parts := style_registry_parts(registry)
	r := mln_wire.Reader {
		bytes    = bytes_[:],
		context_ = parts[:],
	}
	read, read_ok := dynamic_evaluated_paint_read(Dynamic_Evaluated_Paint, &r)
	defer dynamic_evaluated_paint_destroy(&read)
	fmt.sbprintf(
		b,
		"   paint mask %b %s state %s host %s same %v %v wire %v\n",
		dynamic_evaluated_paint_constants_mask(paint, layer_type),
		golden_dependency(dynamic_evaluated_paint_dependencies(paint)),
		golden_refs(&keys),
		golden_refs(&names),
		dynamic_evaluated_paint_has_same_constants(paint, layer_type, before),
		dynamic_evaluated_paint_equal(paint, before),
		read_ok && dynamic_evaluated_paint_equal(&read, paint),
	)
	for i in 0 ..< len(paint.values) {
		golden_getters(t, b, dynamic_evaluated_paint_get(paint, i), feature)
	}
}

// The frames of `before`'s paint and of its transition to `after`'s.
golden_frames :: proc(
	t: ^testing.T,
	b: ^strings.Builder,
	registry: ^Style_Registry,
	before, after: ^Dynamic_Layer_Style,
	feature: ^Geometry_Tile_Feature,
) {
	Frame :: struct {
		milliseconds: int,
		zoom:         f64,
		state:        int,
	}
	frame :: proc(start: time.Tick, f: Frame) -> Property_Evaluation_Parameters {
		parameters := property_evaluation_parameters_make(f.zoom)
		parameters.now = time.tick_add(start, time.Duration(f.milliseconds) * time.Millisecond)
		parameters.global_state = shared_state(
			`{"w":6,"name":"lime","mode":"raised"}` if f.state == 1 else `{"w":2,"name":"blue","mode":"flat"}`,
		)
		return parameters
	}
	layer_type := after.layer_type
	start := start()
	untransitioned := dynamic_layer_style_untransitioned_paint(before)
	default := dynamic_style_layer_type_default_evaluated_paint(layer_type)
	defer dynamic_evaluated_paint_destroy(&default)
	first := frame(start, {0, 3.25, 0})
	defer property_evaluation_parameters_destroy(&first)
	last := dynamic_transitioning_paint_evaluate_with_previous(&untransitioned, layer_type, &first, &default)
	defer dynamic_evaluated_paint_destroy(&last)
	fmt.sbprintf(
		b,
		"  frame before %v %s\n",
		dynamic_transitioning_paint_has_transition(&untransitioned),
		golden_dependency(dynamic_transitioning_paint_dependencies(&untransitioned)),
	)
	golden_dynamic_paint(t, b, registry, &last, layer_type, &default, feature)
	transition := Transition_Parameters {
		now = start,
		transition = {duration = 1000 * time.Millisecond, delay = 100 * time.Millisecond},
	}
	transitioning := dynamic_layer_style_transitioned_paint(after, &transition, untransitioned)
	defer dynamic_transitioning_paint_destroy(&transitioning)
	for f in ([]Frame{{0, 3.25, 0}, {600, 3.25, 0}, {850, 4.5, 0}, {1100, 4.5, 0}, {1200, 4.5, 1}}) {
		parameters := frame(start, f)
		defer property_evaluation_parameters_destroy(&parameters)
		parameters.global_state_changed = f.state == 1
		changed := Shared_Sorted_Set(string) {
			sorted_set = sorted_set_make(string, value_object_destroy_key),
		}
		sorted_set_insert(&changed.sorted_set, strings.clone("w"))
		sorted_set_insert(&changed.sorted_set, strings.clone("name"))
		parameters.changed_global_state_keys = support.arc_create(changed, shared_sorted_set_destroy)
		evaluated := dynamic_transitioning_paint_evaluate_with_previous(&transitioning, layer_type, &parameters, &last)
		fmt.sbprintf(
			b,
			"  frame %d %v %s\n",
			f.milliseconds,
			dynamic_transitioning_paint_has_transition(&transitioning),
			golden_dependency(dynamic_transitioning_paint_dependencies(&transitioning)),
		)
		golden_dynamic_paint(t, b, registry, &evaluated, layer_type, &last, feature)
		dynamic_evaluated_paint_destroy(&last)
		last = evaluated
	}
}

// Layers of dynamic types, whose properties are of every kind, are made,
// changed, compared, encoded and evaluated as in the golden file, between
// transitions too.
@(test)
port__layer__type___dynamic_layers_are_as_rust_makes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	types := golden_dynamic_types(t)
	defer for type in types {
		support.arc_release(type)
	}
	erased: [4]^Erased_Style_Layer_Type
	for type, i in types {
		erased[i] = erased_style_layer_type_retain(&type.erased_style_layer_type)
	}
	registry := golden_registry(t, erased[:])
	defer support.arc_release(registry)
	feature := stub_geometry_tile_feature_make(
		golden_state(`{"n":7.5,"b":false,"c":"lime","v":[3,4],"s":"lit","u":"none"}`),
	)
	defer stub_geometry_tile_feature_destroy(&feature)
	layers: [dynamic]Layer
	defer {
		support.destroy_list(&layers, layer_destroy)
	}

	run := Golden{strings.builder_make(context.temp_allocator)}
	b := &run.out
	for type in types {
		fmt.sbprintln(b, type.info.name, dynamic_style_layer_type_lays_out_resources(type))
	}
	kinds := golden_kinds()
	for &kind in kinds {
		map_ := Dynamic_Default(new_clone(kind.default))
		fmt.sbprintln(
			b,
			kind.name,
			dynamic_default_is_interpolated(&kind.default),
			dynamic_default_supports_paint_binder(&kind.default),
			dynamic_default_default_transitions(&kind.default),
			"map",
			dynamic_default_is_interpolated(&map_),
			dynamic_default_supports_paint_binder(&map_),
			dynamic_default_default_transitions(&map_),
		)
		dynamic_default_destroy(&map_)
	}
	for bits in u32(0) ..= 4 {
		usage, ok := resource_use_from_bits(bits)
		if !ok {
			fmt.sbprintln(b, "use", bits, "none")
			continue
		}
		fmt.sbprintln(
			b,
			"use",
			bits,
			transmute(u32)usage,
			.Draw in usage,
			.Layout in usage,
			RESOURCE_USE_ALL <= usage,
			usage == {},
		)
	}
	script := strings.trim_suffix(golden_file(t, "dynamic.txt"), "\n")
	for line, i in strings.split_lines(script, context.temp_allocator) {
		fmt.sbprintf(b, "# %d\n", i + 1)
		if line[0] == 'S' {
			golden_set(b, &layers[len(layers) - 1], line[2:])
			continue
		}
		document := parse_json(line[2:])
		defer serde_json.value_destroy(&document)
		convertible := convertible_from_t(&document)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		layer, ok := convert_layer(registry, &convertible, &error)
		if !ok {
			fmt.sbprintf(b, "  err %s\n", error.message)
			continue
		}
		golden_layer(t, b, &layer, registry)
		style := dynamic_layer_style_recover(layer.style)
		defer support.arc_release(style)
		origins := url_origin_debug_names
		for &value in style.layout {
			fmt.sbprintf(
				b,
				"  layout %s %v %v\n",
				origins[dynamic_property_value_url_origin(&value)],
				dynamic_property_value_is_undefined(&value),
				dynamic_property_value_is_data_driven(&value),
			)
		}
		golden_differences(b, &layer, layers[:])
		if len(layers) > 0 {
			before := dynamic_layer_style_recover_ref(layers[len(layers) - 1].style)
			if before.layer_type == style.layer_type {
				changed :: proc(b: ^strings.Builder, before, after: ^Dynamic_Layer_Style) {
					for &value, slot in before.layout {
						differs := dynamic_property_value_has_data_driven_property_difference(
							&value,
							&after.layout[slot],
						)
						strings.write_byte(b, '1' if differs else '0')
					}
					for &value, slot in before.paint {
						other := &after.paint[slot]
						differs :=
							dynamic_transitionable_has_data_driven_property_difference(&value, other) ||
							(dynamic_transitionable_value_differs(&value, other) && dynamic_value_equal(&value, other))
						strings.write_byte(b, '1' if differs else '0')
					}
				}
				strings.write_string(b, "  changed ")
				changed(b, before, style)
				strings.write_byte(b, ' ')
				changed(b, style, before)
				strings.write_byte(b, '\n')
				golden_frames(t, b, registry, before, style, &feature.geometry_tile_feature)
			}
		}
		append(&layers, layer)
	}
	expect_golden(t, &run, "dynamic.golden.txt")
}

// ---------------------------------------------------------------------------
// Memory

// A layer type whose layers carry a note, and which style JSON can't create.
Noted :: struct {
	layout:        No_Properties,
	paint:         No_Properties,
	transitioning: No_Properties,
	evaluated:     No_Properties,
	extra:         Note,
}

Note :: struct {
	text: string, // Owned.
}

// Not written after start.
noted_style_layer_type := Style_Layer_Type_Type(Noted) {
	INFO = {name = "test:noted", source = .Geometry, from_json = false},
	clone_extra = proc(
		extra: ^Note,
		allocator := context.allocator,
	) -> Note {return {strings.clone(extra.text, allocator)}},
	destroy_extra = proc(extra: ^Note, allocator := context.allocator) {delete(extra.text, allocator)},
}

// Sets the property `name` of `layer` from style JSON.
set_json :: proc(t: ^testing.T, layer: ^Layer, name, json_: string, loc := #caller_location) {
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	error, failed := layer_set_property(layer, name, &convertible, nil).?
	testing.expectf(t, !failed, "%s: %s", name, error.message, loc = loc)
}

// The style data of a layer that another allocator made is changed, copied and
// freed with that allocator, whatever `context.allocator` is by then, as a
// thread that drops a style's version did not make its layers.
@(test)
port__layer__type___style_data_keeps_to_its_blocks_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	// The runner sees a bad free of its own allocator, this one of `other`.
	tracking.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
	defer mem.tracking_allocator_destroy(&tracking)
	other := mem.tracking_allocator(&tracking)
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)

	types := golden_dynamic_types(t)
	defer for type in types {
		support.arc_release(type)
	}
	dynamic_registry := golden_registry(
		t,
		{
			erased_style_layer_type_retain(&types[0].erased_style_layer_type),
			erased_style_layer_type_retain(&types[1].erased_style_layer_type),
			style_entry(&noted_style_layer_type),
		},
	)
	defer support.arc_release(dynamic_registry)

	Case :: struct {
		registry:   ^Style_Registry,
		kind:       string,
		properties: [][2]string,
	}
	cases := []Case {
		{
			registry,
			"symbol",
			{
				{"text-field", `["format", ["get", "name"], {"text-color": "red"}]`},
				{"text-font", `["A", "B"]`},
				{"text-color", `["get", "color"]`},
				{"text-color", `["to-color", ["global-state", "color"]]`},
			},
		},
		{
			dynamic_registry,
			"test:all",
			{
				{"a-string", `["get", "name"]`},
				{"a-string", `"text"`},
				{"z-string", `"text"`},
				{"z-string", `["global-state", "text"]`},
				{"z-string-transition", `{"duration": 3}`},
			},
		},
		{dynamic_registry, "test:map", {{"m-string", `{"a": "text", "b": ["get", "c"]}`}, {"m-string", `{"d": "e"}`}}},
	}
	for c in cases {
		layer, err := layer_make(c.registry, c.kind, "layer", "source", other)
		testing.expect(t, err == nil, c.kind)
		for shared in ([]bool{false, true}) {
			held := layer_clone(&layer) if shared else Layer{}
			defer layer_destroy(&held)
			set_json(t, &layer, "filter", `["==", ["get", "class"], "road"]` if shared else `["has", "class"]`)
			layer_set_source_layer(&layer, "roads" if shared else "water")
			set_json(t, &layer, "visibility", `["global-state", "shown"]`)
			set_json(t, &layer, "visibility", `["global-state", "seen"]`)
			layer_set_member(&layer, "test:note", nil)
			for property in c.properties {
				set_json(t, &layer, property[0], property[1])
			}
			for property in c.properties {
				if shared {
					set_json(t, &layer, property[0], `{}` if strings.has_prefix(property[0], "m-") else property[1])
				}
			}
			testing.expect(t, layer.style.owner.allocator == other, c.kind)
		}
		json := layer_serialize(&layer, other)
		feature_value_destroy(&json, other)
		copy_ := layer_clone_ref(&layer, "copy", other)
		layer_destroy(&copy_)
		layer_destroy(&layer)
	}

	// The data that isn't a property is copied and freed with the rest.
	noted := layer_style_create(
		&noted_style_layer_type,
		strings.clone("layer", other),
		strings.clone("source", other),
		other,
	)
	noted.extra.text = strings.clone("note", other)
	style := &noted.erased_layer_style
	held := layer_style_recover(Noted, style)
	testing.expect(t, held == noted && support.arc_strong_count(noted) == 2)
	testing.expect(t, layer_style_recover(Symbol, style) == nil)
	clone := layer_style_clone(noted)
	testing.expect(t, clone.id == "layer" && clone.extra.text == "note" && clone.arc.allocator == other)
	support.arc_release(clone)
	type := erased_layer_style_layer_type(style)
	defer erased_style_layer_type_release(type)
	base := erased_style_layer_type_make_base_unique(type, &style)
	delete(base.source, other)
	base.source = strings.clone("moved", other)
	testing.expect(t, style != &held.erased_layer_style && support.arc_strong_count(held) == 1)
	copy_ := erased_layer_style_copy_without_paint(style, "copy", other)
	for changed in ([]^Erased_Layer_Style{style, copy_}) {
		recovered := layer_style_recover_ref(Noted, changed)
		testing.expect_value(t, recovered.extra.text, "note")
		testing.expect_value(t, recovered.source, "moved")
	}
	testing.expect_value(t, held.source, "source")
	support.arc_release(held)
	erased_layer_style_release(style)
	erased_layer_style_release(copy_)

	testing.expectf(t, len(tracking.allocation_map) == 0, "leaks: %v", tracking.allocation_map)
	testing.expectf(t, len(tracking.bad_free_array) == 0, "bad frees: %v", tracking.bad_free_array)
}

// A layer type is made by name only if style JSON can create it.
@(test)
port__layer__type___a_layer_is_made_only_of_a_type_that_json_can_create :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := golden_registry(t, {style_entry(&noted_style_layer_type), style_entry(&fill_style_layer_type)})
	defer support.arc_release(registry)
	cases := [][2]string {
		{"test:noted", "layer type 'test:noted' can't be created by name"},
		{"test:none", "unknown layer type 'test:none'"},
	}
	for c in cases {
		_, err := layer_make(registry, c[0], "layer", "source")
		if testing.expect(t, err != nil, c[0]) {
			testing.expect_value(t, err.message, c[1])
			testing.expect_value(t, err.kind, Error_Kind.Invalid_Argument)
		}
	}
	fill, err := layer_make(registry, "fill", "layer", "source")
	defer layer_destroy(&fill)
	testing.expect(t, err == nil && layer_id(&fill) == "layer" && layer_source_id(&fill) == "source")
}

// The property set of a layer type without properties crosses as nothing.
@(test)
port__layer__type___no_properties_take_no_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	none: No_Properties
	w := mln_wire.writer_make()
	no_properties_write(&none, &w)
	bytes, err := mln_wire.writer_finish(w)
	defer delete(bytes)
	testing.expect(t, err == nil && len(bytes) == 0)
	r := mln_wire.Reader {
		bytes = bytes[:],
	}
	_, ok := no_properties_read(No_Properties, &r)
	testing.expect(t, ok)
}
