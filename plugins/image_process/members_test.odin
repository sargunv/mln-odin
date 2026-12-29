#+test
#+private file
package mln_plugins_image_process

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A style of `layers` with the built-ins and the package's members. Free it
// with `mln_style.style_destroy`.
style :: proc(t: ^testing.T, layers: string, loc := #caller_location) -> mln_style.Style {
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&text, err)
		testing.fail_now(t, strings.to_string(text), loc)
	}
	if err := register(&builder.plugin_registrar); err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&text, err)
		testing.fail_now(t, strings.to_string(text), loc)
	}
	json_ := strings.concatenate({`{"version":8,"sources":{},"layers":[`, layers, `]}`}, context.temp_allocator)
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	style, err := mln_style.style_from_json(registry.style, json_)
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
	return style
}

@(test)
members__tests__registering_the_plugin_does_not_enable_shared_targets :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_ := style(t, PROCESS)
	defer mln_style.style_destroy(&style_)
	root_err := mln_style.style_set_root_property_json(&style_, "org.maplibre.mlnrs:targets", "[]")
	testing.expect(t, root_err != nil && strings.contains(root_err.message, "experimental"))
	layer_err := mln_style.style_set_layer_property_json(
		&style_,
		"process",
		"org.maplibre.mlnrs:destination-target",
		`"t"`,
	)
	testing.expect(t, layer_err != nil && strings.contains(layer_err.message, "experimental"))
}

PROCESS :: `{"id":"process","type":"org.maplibre.mlnrs.plugin.image-process"}`

// The message of the error of setting an image-process layer's member
// `name` to `json_`, in temp memory.
layer_refusal :: proc(t: ^testing.T, name: string, json_: string, loc := #caller_location) -> string {
	style_ := style(t, PROCESS, loc)
	defer mln_style.style_destroy(&style_)
	error := mln_style.style_set_layer_property_json(&style_, "process", name, json_)
	if error == nil {
		testing.fail_now(t, fmt.tprintf("%s took %s", name, json_), loc)
	}
	testing.expectf(
		t,
		error.kind == .Invalid_Argument,
		"%s: expected %v, got %v",
		error.message,
		mln_style.Error_Kind.Invalid_Argument,
		error.kind,
		loc = loc,
	)
	return error.message
}

assert_refused :: proc(t: ^testing.T, message: string, says: string, loc := #caller_location) {
	testing.expectf(t, strings.contains(message, says), "%q doesn't say %q", message, says, loc = loc)
}

@(test)
members__tests__the_target_names_refuse_what_isnt_a_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_refused(t, layer_refusal(t, SOURCE_MEMBER, `["a"]`), "expected a target's id")
}

@(test)
members__tests__the_operations_refuse_unknown_operations_members_and_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	operations := OPERATIONS_MEMBER
	cases := [?][2]string {
		{`{"type":"blur"}`, "expected an array of operations"},
		{`[{"size":2}]`, "[0]: expected an operation's type"},
		{`[{"type":"ripple"}]`, `[0]: no operation "ripple"`},
		{`[{"type":"color","color":"red"},{"type":"blur","size":2,"x":1}]`, `[1]: no member "x"`},
		{`[{"type":"color"}]`, "[0]: expected a color"},
		{`[{"type":"color","value":"red"}]`, `[0]: no member "value"`},
		{`[{"type":"select","value":"red"}]`, `[0]: no operation "select"`},
		{`[{"type":"split","red":[1,0]}]`, `[0]: no operation "split"`},
		{`[{"type":"blur"}]`, "[0]: expected a size"},
		{`[{"type":"opacity","value":"half"}]`, "[0]: value: "},
		{`[{"type":"blur","size":["get","size"]}]`, "[0]: size: data expressions not supported"},
		{`[{"type":"combine"}]`, "[0]: expected a target"},
		{
			`[{"type":"combine","target":"a","mode":"screen"}]`,
			"[0]: expected a mode of multiply, subtract, max, min, over or under",
		},
		{`[{"type":"invert","value":1}]`, `[0]: no member "value"`},
		{`[{"type":"luminance","value":1}]`, `[0]: no member "value"`},
		{`[{"type":"sharpen"}]`, "[0]: expected a size"},
		{`[{"type":"high-pass"}]`, "[0]: expected a size"},
		{`[{"type":"convolve"}]`, "[0]: expected a kernel"},
		{`[{"type":"convolve","kernel":[1,2,3,4]}]`, "[0]: kernel: expected 9, 25, or 49 weights"},
		{`[{"type":"convolve","kernel":["a",0,0,0,0,0,0,0,0]}]`, "[0]: kernel: [0]: expected a number"},
		{`[{"type":"dilate"}]`, "[0]: expected a size"},
		{`[{"type":"erode"}]`, "[0]: expected a size"},
		{`[{"type":"offset"}]`, "[0]: expected a translate"},
		{`[{"type":"offset","translate":[1]}]`, "[0]: translate: "},
		{`[{"type":"offset","translate":["get","off"]}]`, "[0]: translate: data expressions not supported"},
		{`[{"type":"ramp"}]`, "[0]: expected stops"},
		{`[{"type":"ramp","stops":[]}]`, "[0]: stops: expected 1 to 8 stops"},
		{`[{"type":"ramp","stops":[[0]]}]`, "[0]: stops: [0]: expected a [coverage, color] pair"},
		{
			`[{"type":"ramp","stops":[[0,"#000"],[0.1,"#111"],[0.2,"#222"],[0.3,"#333"],[0.4,"#444"],[0.5,"#555"],[0.6,"#666"],[0.7,"#777"],[1,"#fff"]]}]`,
			"[0]: stops: expected 1 to 8 stops",
		},
		{`[{"type":"bands"}]`, "[0]: expected a count"},
		{`[{"type":"gradient","kind":"conic"}]`, `[0]: expected a kind of "linear" or "radial"`},
		{`[{"type":"gradient","kind":"linear","radius":50}]`, `[0]: no member "radius"`},
		{`[{"type":"gradient","kind":"radial","angle":45}]`, `[0]: no member "angle"`},
		{`[{"type":"gradient","kind":"radial","length":50}]`, `[0]: no member "length"`},
		{`[{"type":"noise","amount":0.5}]`, "[0]: expected a size"},
		{`[{"type":"noise","size":16}]`, "[0]: expected an amount"},
		{`[{"type":"noise","size":16,"amount":0.5,"anchor":"world"}]`, `[0]: expected an anchor`},
		{
			`[{"type":"noise","size":16,"amount":0.5,"anchor":"map"}]`,
			`[0]: expected a reference-zoom when anchor is "map"`,
		},
		{
			`[{"type":"noise","size":16,"amount":0.5,"anchor":"adaptive","reference-zoom":10}]`,
			`[0]: reference-zoom is only valid when anchor is "map"`,
		},
		{
			`[{"type":"noise","size":16,"amount":0.5,"anchor":"viewport","reference-zoom":10}]`,
			`[0]: reference-zoom is only valid when anchor is "map"`,
		},
	}
	for case_ in cases {
		json_, expected := case_[0], case_[1]
		assert_refused(t, layer_refusal(t, operations, json_), expected)
	}
}

@(test)
members__tests__all_seventeen_operations_parse_with_defaults_and_expressions :: proc(t: ^testing.T) {
	testkit.begin(t)
	ops_json := `[
            {"type":"blur","size":["interpolate",["linear"],["zoom"],0,1,10,8]},
            {"type":"noise","size":16,"amount":0.4},
            {"type":"noise","size":12,"amount":0.3,"speed":4,"anchor":"map","reference-zoom":8},
            {"type":"noise","size":8,"amount":0.2,"anchor":"viewport"},
            {"type":"threshold"},
            {"type":"invert"},
            {"type":"sharpen","size":3,"amount":1.5},
            {"type":"high-pass","size":4},
            {"type":"convolve","kernel":[0,-1,0,-1,5,-1,0,-1,0]},
            {"type":"offset","translate":["interpolate",["linear"],["zoom"],0,["literal",[0,0]],10,["literal",[8,-4]]]},
            {"type":"dilate","size":2},
            {"type":"erode","size":1},
            {"type":"combine","target":"mask","mode":"subtract"},
            {"type":"opacity","value":0.75},
            {"type":"color","color":"#108880"},
            {"type":"luminance"},
            {"type":"ramp","stops":[[0,"rgba(0,0,0,0)"],[0.5,"#4080ff"],[1,"#ffffff"]]},
            {"type":"gradient","kind":"linear","angle":45,"center":[10,-5],"length":100},
            {"type":"gradient","kind":"radial","center":[0,0],"radius":60},
            {"type":"bands","count":6,"width":0.4}
        ]`
	s := style(t, PROCESS)
	defer mln_style.style_destroy(&s)
	set_err := mln_style.style_set_layer_property_json(&s, "process", OPERATIONS_MEMBER, ops_json)
	if set_err != nil {
		testing.fail_now(t, set_err.message)
	}
	layer := mln_style.style_layer(&s, "process")
	if !testing.expect(t, layer != nil, "the layer") do return
	parsed := mln_style.members_get_by_name(mln_style.layer_members(layer), Operations, OPERATIONS_MEMBER)
	if !testing.expect(t, parsed != nil, "the operations") do return
	if !testing.expect_value(t, len(parsed.steps), 20) do return

	adaptive, adaptive_ok := &parsed.steps[1].(Operation_Noise)
	testing.expect(t, adaptive_ok && adaptive.anchor == Noise_Anchor(Noise_Anchor_Adaptive{}))
	map_, map_ok := &parsed.steps[2].(Operation_Noise)
	testing.expect(t, map_ok && map_.anchor == Noise_Anchor(Noise_Anchor_Map{reference_zoom = 8.0}))
	viewport, viewport_ok := &parsed.steps[3].(Operation_Noise)
	testing.expect(t, viewport_ok && viewport.anchor == Noise_Anchor(Noise_Anchor_Viewport{}))
	if gradient, ok := &parsed.steps[17].(Operation_Gradient); testing.expect(t, ok) {
		linear, is_linear := &gradient.kind.(Gradient_Kind_Linear)
		testing.expect(t, is_linear && linear.length != nil)
	}
	if gradient, ok := &parsed.steps[18].(Operation_Gradient); testing.expect(t, ok) {
		radial, is_radial := &gradient.kind.(Gradient_Kind_Radial)
		testing.expect(t, is_radial && radial.radius != nil)
	}
}

@(test)
members__tests__a_style_writes_back_the_members_it_parsed :: proc(t: ^testing.T) {
	testkit.begin(t)
	// In the order the style writes members out: by name.
	OPERATIONS_JSON :: `[{"size":{"stops":[[0,1],[10,4]]},"type":"blur"},{"type":"threshold"},{"color":"#108880","type":"color"},{"type":"opacity","value":0.5},{"mode":"over","target":"shapes","type":"combine"}]`
	process :=
		`{"id":"process","org.maplibre.mlnrs.plugin:operations":` +
		OPERATIONS_JSON +
		`,"org.maplibre.mlnrs.plugin:source-target":"shapes","type":"org.maplibre.mlnrs.plugin.image-process"}`
	style_ := style(t, process)
	defer mln_style.style_destroy(&style_)
	layer_json, has_layer_json := mln_style.style_layer_json(&style_, "process", context.temp_allocator)
	if !testing.expect(t, has_layer_json, "the layer's JSON") do return
	testing.expect_value(t, layer_json, process)

	// A layer's JSON adds back as the same layer.
	copy_ := style(t, "")
	defer mln_style.style_destroy(&copy_)
	add_err := mln_style.style_add_layer_json(&copy_, layer_json, nil)
	if add_err != nil {
		testing.fail_now(t, add_err.message)
	}
	layer := mln_style.style_layer(&style_, "process")
	if !testing.expect(t, layer != nil, "the layer") do return
	copied := mln_style.style_layer(&copy_, "process")
	if !testing.expect(t, copied != nil, "the copied layer") do return
	testing.expect(t, mln_style.members_equal(mln_style.layer_members(layer), mln_style.layer_members(copied)))
	parsed := mln_style.members_get_by_name(mln_style.layer_members(copied), Operations, OPERATIONS_MEMBER)
	if !testing.expect(t, parsed != nil, "the copied operations") do return
	mode: Maybe(Combine)
	for &op in parsed.steps {
		if combine, ok := &op.(Operation_Combine); ok {
			mode = combine.mode
			break
		}
	}
	testing.expect_value(t, mode, Combine.Over)
}
