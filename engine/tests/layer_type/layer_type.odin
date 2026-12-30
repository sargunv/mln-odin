#+test
#+private file
// Package mln_engine_tests_layer_type declares a layer type outside the engine,
// and registers and draws it through the public layer contract alone.
package mln_engine_tests_layer_type

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// The style half of the layer type: its fields' types are its property sets,
// and the stages that its paint set goes through in the renderer.
Dot :: struct {
	layout:        Dot_Layout(.Unevaluated),
	paint:         Dot_Paint(.Transitionable),
	transitioning: Dot_Paint(.Transitioning),
	evaluated:     Dot_Paint(.Possibly_Evaluated),
	extra:         struct{},
}

// derive(PropertySet(paint))
@(private = "package")
Dot_Paint :: struct($S: mln_style.Stage = .Transitionable) {
	dot_radius: intrinsics.type_field_type(
		mln_style.Of(f32),
		mln_style.STAGE[S],
	) `property:"data_driven,interpolated=true" default:"4.0"`,
}

// derive(PropertySet(layout))
@(private = "package")
Dot_Layout :: struct($S: mln_style.Stage = .Unevaluated) {
	dot_sort_key: intrinsics.type_field_type(
		mln_style.Of(f32),
		mln_style.STAGE[S],
	) `property:"data_driven,interpolated=true" default:"0.0"`,
}

DOT_INFO :: mln_style.Layer_Type_Info {
	name      = "org.example.dot",
	source    = .None,
	from_json = true,
}

// Not written after start.
dot_style_layer_type := mln_style.Style_Layer_Type_Type(Dot) {
	INFO = DOT_INFO,
	clone_layout = dot_layout_clone,
	destroy_layout = dot_layout_destroy,
	clone_paint = dot_paint_clone,
	destroy_paint = dot_paint_destroy,
	layout_set = {
		table = &dot_layout_table,
		field = dot_layout_field,
		dependencies = dot_layout_dependencies,
		collect_global_state_refs = dot_layout_collect_global_state_refs,
		collect_host_function_refs = dot_layout_collect_host_function_refs,
		write = dot_layout_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Dot_Layout(.Unevaluated), ok: bool) {
			return dot_layout_read(Dot_Layout(.Unevaluated), r)
		},
	},
	paint_set = {
		table = &dot_paint_table,
		field = dot_paint_field,
		untransitioned = dot_paint_untransitioned,
		transitioned = dot_paint_transitioned,
		evaluate_with_previous = dot_paint_evaluate_with_previous,
		has_transition = dot_paint_has_transition,
		dependencies = dot_paint_dependencies,
		evaluated_dependencies = dot_paint_dependencies,
		constants_mask = dot_paint_constants_mask,
		has_feature_transition = dot_paint_has_feature_transition,
		same_for_layout = dot_paint_same_for_layout,
		equal_evaluated = dot_paint_equal,
		collect_evaluated_global_state_refs = dot_paint_collect_global_state_refs,
		collect_evaluated_host_function_refs = dot_paint_collect_host_function_refs,
		write = dot_paint_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Dot_Paint(.Transitionable), ok: bool) {
			return dot_paint_read(Dot_Paint(.Transitionable), r)
		},
		clone_transitioning = dot_paint_clone,
		destroy_transitioning = dot_paint_destroy,
		clone_evaluated = dot_paint_clone,
		destroy_evaluated = dot_paint_destroy,
		write_evaluated = dot_paint_write,
		read_evaluated = proc(r: ^mln_wire.Reader) -> (value: Dot_Paint(.Possibly_Evaluated), ok: bool) {
			return dot_paint_read(Dot_Paint(.Possibly_Evaluated), r)
		},
	},
}

Dot_Layer :: struct {
	lent: int,
}

dot_layer_make :: proc(values: ^mln_engine.Layer_Values(Dot), allocator: runtime.Allocator) -> Dot_Layer {
	return {}
}

dot_layer_prepare :: proc(
	self: ^Dot_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(Dot, struct {}),
	tiles: []mln_engine.Frame_Tile(mln_engine.No_Tiles),
	out: ^mln_engine.Draws,
) {
	mln_engine.draws_lend(out, .Pass)
}

dot_layer_lend :: proc(self: ^Dot_Layer, at: mln_engine.Lend_At, lent: mln_engine.Lent) {
	assert(lent.frame.renderable_size.width > 0)
	self.lent += 1
}

dot_layer_type := mln_engine.Layer_Type(Dot_Layer, Dot, mln_engine.No_Tiles, struct {}) {
	style   = &dot_style_layer_type,
	new     = dot_layer_make,
	prepare = dot_layer_prepare,
	lend    = dot_layer_lend,
}

@(test)
a_layer_type_of_another_crate_registers_and_parses :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_style.register_builtin_functions(&builder.functions)
	if !testing.expectf(t, builtins_err == nil, "builtins: %v", builtins_err) do return
	add_err := mln_engine.registry_builder_add_layer_type(&builder, &dot_layer_type)
	if !testing.expectf(t, add_err == nil, "add: %v", add_err) do return
	again_err := mln_engine.registry_builder_add_layer_type(&builder, &dot_layer_type)
	testing.expectf(
		t,
		mln_style.register_error_equal(again_err, mln_style.Register_Error_Duplicate("org.example.dot")),
		"add again: %v",
		again_err,
	)
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	layer_type := mln_style.style_registry_layer_type(registry.style, "org.example.dot")
	defer mln_style.erased_style_layer_type_release(layer_type)
	testing.expect(t, layer_type != nil)

	json_ := `{"version": 8, "sources": {}, "layers": [{"id": "dots", "type": "org.example.dot"}]}`
	style, style_err := mln_style.style_from_json(registry.style, json_)
	defer mln_style.style_destroy(&style)
	if !testing.expectf(t, style_err == nil, "style: %v", style_err) do return
	layer := mln_style.style_layer(&style, "dots")
	if !testing.expect(t, layer != nil, "the layer") do return
	dots := mln_style.layer_style_recover(Dot, layer.style)
	if !testing.expect(t, dots != nil) do return
	mln_style.erased_layer_style_release(&dots.erased_layer_style)
}

@(test)
a_layer_type_of_another_crate_has_its_own_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_style.register_builtin_functions(&builder.functions)
	if !testing.expectf(t, builtins_err == nil, "builtins: %v", builtins_err) do return
	add_err := mln_engine.registry_builder_add_layer_type(&builder, &dot_layer_type)
	if !testing.expectf(t, add_err == nil, "add: %v", add_err) do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	json_ := `{"version": 8, "sources": {}, "layers": [
        {"id": "dots", "type": "org.example.dot", "paint": {"dot-radius": 3}}
    ]}`
	style, style_err := mln_style.style_from_json(registry.style, json_)
	defer mln_style.style_destroy(&style)
	if !testing.expectf(t, style_err == nil, "style: %v", style_err) do return
	layer := mln_style.style_layer(&style, "dots")
	if !testing.expect(t, layer != nil, "the layer") do return
	dots := mln_style.layer_style_recover(Dot, layer.style)
	if !testing.expect(t, dots != nil, "a dot layer") do return
	defer mln_style.erased_layer_style_release(&dots.erased_layer_style)
	constant := mln_style.property_value_as_constant(&dots.paint.dot_radius.value)
	testing.expect(t, constant != nil && constant^ == 3.0)
	testing.expect_value(t, DOT_PAINT_DEFAULT_DOT_RADIUS, 4.0)

	expression_err := mln_style.style_set_layer_property_json(&style, "dots", "dot-radius", `["get", "size"]`)
	if !testing.expectf(t, expression_err == nil, "expression: %v", expression_err) do return
	transition_err := mln_style.style_set_layer_property_json(
		&style,
		"dots",
		"dot-radius-transition",
		`{"duration": 100}`,
	)
	if !testing.expectf(t, transition_err == nil, "transition: %v", transition_err) do return
	radius, radius_err := mln_style.style_layer_property_json(&style, "dots", "dot-radius", context.temp_allocator)
	if !testing.expectf(t, radius_err == nil, "read the radius: %v", radius_err) do return
	testing.expect_value(t, radius, `["number",["get","size"]]`)
	transition, read_err := mln_style.style_layer_property_json(
		&style,
		"dots",
		"dot-radius-transition",
		context.temp_allocator,
	)
	if !testing.expectf(t, read_err == nil, "read the transition: %v", read_err) do return
	testing.expect(t, transition != nil)
	testing.expect(t, mln_style.style_set_layer_property_json(&style, "dots", "dot-size", "1") != nil)
	testing.expect(t, mln_style.style_set_layer_property_json(&style, "dots", "dot-radius", `"big"`) != nil)
}

@(test)
a_layer_type_of_another_crate_sets_its_layout_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_style.register_builtin_functions(&builder.functions)
	if !testing.expectf(t, builtins_err == nil, "builtins: %v", builtins_err) do return
	add_err := mln_engine.registry_builder_add_layer_type(&builder, &dot_layer_type)
	if !testing.expectf(t, add_err == nil, "add: %v", add_err) do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	json_ := `{"version": 8, "sources": {}, "layers": [{"id": "dots", "type": "org.example.dot"}]}`
	style, style_err := mln_style.style_from_json(registry.style, json_)
	defer mln_style.style_destroy(&style)
	if !testing.expectf(t, style_err == nil, "style: %v", style_err) do return

	set_err := mln_style.style_set_layer_property_json(&style, "dots", "dot-sort-key", "2")
	if !testing.expectf(t, set_err == nil, "set: %v", set_err) do return

	sort_key, read_err := mln_style.style_layer_property_json(&style, "dots", "dot-sort-key", context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "read: %v", read_err) do return
	testing.expect_value(t, sort_key, "2.0")
}

@(test)
a_layout_property_of_another_crate_s_layer_type_has_no_transition :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_style.register_builtin_functions(&builder.functions)
	if !testing.expectf(t, builtins_err == nil, "builtins: %v", builtins_err) do return
	add_err := mln_engine.registry_builder_add_layer_type(&builder, &dot_layer_type)
	if !testing.expectf(t, add_err == nil, "add: %v", add_err) do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	json_ := `{"version": 8, "sources": {}, "layers": [{"id": "dots", "type": "org.example.dot"}]}`
	style, style_err := mln_style.style_from_json(registry.style, json_)
	defer mln_style.style_destroy(&style)
	if !testing.expectf(t, style_err == nil, "style: %v", style_err) do return

	set_err := mln_style.style_set_layer_property_json(&style, "dots", "dot-sort-key-transition", "{}")

	testing.expect(t, set_err != nil)
}

// Tests of the hooks of `dot_style_layer_type` and `dot_layer_type` that
// parsing and registering never reach.

// A registry with the dot layer type: a strong reference.
dot_registry :: proc(t: ^testing.T) -> ^mln_engine.Registry {
	builder := mln_engine.registry_builder_make()
	testing.expect(t, mln_style.register_builtin_functions(&builder.functions) == nil)
	testing.expect(t, mln_engine.registry_builder_add_layer_type(&builder, &dot_layer_type) == nil)
	return mln_engine.registry_builder_build(builder)
}

@(test)
port__layer_type__its_layers_cross_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := dot_registry(t)
	defer support.arc_release(registry)
	json_ := `{"version": 8, "sources": {}, "layers": [{
		"id": "dots",
		"type": "org.example.dot",
		"layout": {"dot-sort-key": ["+", ["get", "rank"], ["global-state", "order"]]},
		"paint": {"dot-radius": 3, "dot-radius-transition": {"duration": 100}}
	}]}`
	style, style_err := mln_style.style_from_json(registry.style, json_)
	defer mln_style.style_destroy(&style)
	if !testing.expectf(t, style_err == nil, "style: %v", style_err) do return
	erased := mln_style.style_layer(&style, "dots").style

	// What the layout reads, which only its half of the table says.
	testing.expect_value(
		t,
		mln_style.erased_layer_style_layout_dependencies(erased),
		mln_style.Dependencies{.Feature, .Global_State},
	)
	keys := mln_style.sorted_set_make(string, proc(s: ^string) {delete(s^)})
	defer mln_style.sorted_set_destroy(&keys)
	mln_style.erased_layer_style_collect_layout_global_state_refs(erased, &keys)
	testing.expect_value(t, len(mln_style.sorted_set_iter(&keys)), 1)
	testing.expect(t, mln_style.sorted_set_contains(&keys, "order"))
	names := mln_style.sorted_set_make(string, proc(s: ^string) {delete(s^)})
	defer mln_style.sorted_set_destroy(&names)
	mln_style.erased_layer_style_collect_layout_host_function_refs(erased, &names)
	testing.expect_value(t, len(mln_style.sorted_set_iter(&names)), 0)

	w := mln_wire.writer_make()
	mln_style.erased_layer_style_write(erased, &w)
	encoded, write_err := mln_wire.writer_finish(w)
	defer delete(encoded)
	testing.expect(t, write_err == nil)

	type := mln_style.erased_layer_style_layer_type(erased)
	defer mln_style.erased_style_layer_type_release(type)
	parts := mln_style.style_registry_parts(registry.style)
	r := mln_wire.Reader {
		bytes    = encoded[:],
		context_ = parts[:],
	}
	read, ok := mln_style.erased_style_layer_type_read_style(type, &r)
	defer mln_style.erased_layer_style_release(read)
	if !testing.expect(t, ok, "reads the layer") do return
	testing.expect_value(t, len(r.bytes), 0)
	dots, read_dots := mln_style.layer_style_recover_ref(Dot, erased), mln_style.layer_style_recover_ref(Dot, read)
	if !testing.expect(t, dots != nil && read_dots != nil, "dot layers") do return
	testing.expect(t, dot_layout_equal(&dots.layout, &read_dots.layout))
	testing.expect(t, dot_paint_equal(&dots.paint, &read_dots.paint))
	default: Dot_Paint(.Transitionable)
	testing.expect(t, !dot_paint_equal(&default, &read_dots.paint))

	for cut in 0 ..< len(encoded) {
		r = {
			bytes    = encoded[:cut],
			context_ = parts[:],
		}
		_, cut_ok := mln_style.erased_style_layer_type_read_style(type, &r)
		testing.expect(t, !cut_ok)
	}
}

@(test)
port__layer_type__its_paint_transitions_and_evaluates :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := dot_registry(t)
	defer support.arc_release(registry)
	json_ := `{"version": 8, "sources": {}, "layers": [
		{"id": "default", "type": "org.example.dot"},
		{"id": "small", "type": "org.example.dot", "paint": {"dot-radius": 3}},
		{"id": "large", "type": "org.example.dot", "paint": {
			"dot-radius": 7, "dot-radius-transition": {"duration": 100}
		}},
		{"id": "read", "type": "org.example.dot", "paint": {
			"dot-radius": ["+", ["get", "size"], ["global-state", "scale"]]
		}}
	]}`
	style, style_err := mln_style.style_from_json(registry.style, json_)
	defer mln_style.style_destroy(&style)
	if !testing.expectf(t, style_err == nil, "style: %v", style_err) do return
	paint :: proc(style: ^mln_style.Style, id: string) -> ^Dot_Paint(.Transitionable) {
		return &mln_style.layer_style_recover_ref(Dot, mln_style.style_layer(style, id).style).paint
	}
	set := &dot_style_layer_type.paint_set
	previous: Dot_Paint(.Possibly_Evaluated)
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)

	// A property the style leaves out evaluates to the set's default.
	defaults := set.untransitioned(paint(&style, "default"))
	defer set.destroy_transitioning(&defaults)
	default := set.evaluate_with_previous(&defaults, &parameters, &previous)
	defer set.destroy_evaluated(&default)
	radius := mln_style.evaluated_uniform(&default.dot_radius)
	testing.expect(t, radius == 4.0)

	// Halfway from 3 to 7, and there once the transition ends.
	start := time.Tick{1_000_000_000}
	transition := mln_style.Transition_Parameters {
		now        = start,
		transition = {},
	}
	small := set.untransitioned(paint(&style, "small"))
	testing.expect(t, !set.has_transition(&small))
	large := set.transitioned(paint(&style, "large"), &transition, small)
	defer set.destroy_transitioning(&large)
	testing.expect(t, set.has_transition(&large))
	copy_ := set.clone_transitioning(&large)
	defer set.destroy_transitioning(&copy_)
	parameters.now = time.Tick{start._nsec + 50_000_000}
	halfway := set.evaluate_with_previous(&large, &parameters, &previous)
	defer set.destroy_evaluated(&halfway)
	radius = mln_style.evaluated_uniform(&halfway.dot_radius)
	testing.expect(t, radius > 3.0 && radius < 7.0)
	parameters.now = time.Tick{start._nsec + 100_000_000}
	ended := set.evaluate_with_previous(&large, &parameters, &previous)
	defer set.destroy_evaluated(&ended)
	radius = mln_style.evaluated_uniform(&ended.dot_radius)
	testing.expect(t, radius == 7.0)
	testing.expect(t, !set.has_transition(&large) && set.has_transition(&copy_))
	testing.expect_value(t, set.constants_mask(&ended), 1)

	// A value that differs by feature stays an expression, which says what it
	// reads.
	reads := set.untransitioned(paint(&style, "read"))
	defer set.destroy_transitioning(&reads)
	per_feature := set.evaluate_with_previous(&reads, &parameters, &previous)
	defer set.destroy_evaluated(&per_feature)
	READS :: mln_style.Dependencies{.Feature, .Global_State}
	testing.expect_value(t, set.dependencies(&reads), READS)
	testing.expect_value(t, set.evaluated_dependencies(&per_feature), READS)
	testing.expect_value(t, set.evaluated_dependencies(&ended), mln_style.Dependencies{})
	testing.expect_value(t, set.constants_mask(&per_feature), 0)
	// A derived set adds the names that its expressions own, not copies.
	keys := mln_style.sorted_set_make(string, nil)
	defer mln_style.sorted_set_destroy(&keys)
	set.collect_evaluated_global_state_refs(&per_feature, &keys)
	testing.expect(t, len(mln_style.sorted_set_iter(&keys)) == 1 && mln_style.sorted_set_contains(&keys, "scale"))
	names := mln_style.sorted_set_make(string, nil)
	defer mln_style.sorted_set_destroy(&names)
	set.collect_evaluated_host_function_refs(&per_feature, &names)
	testing.expect_value(t, len(mln_style.sorted_set_iter(&names)), 0)

	// Evaluated values cross the wire and copy.
	parts := mln_style.style_registry_parts(registry.style)
	for value in ([?]^Dot_Paint(.Possibly_Evaluated){&ended, &per_feature}) {
		w := mln_wire.writer_make()
		set.write_evaluated(value, &w)
		encoded, write_err := mln_wire.writer_finish(w)
		defer delete(encoded)
		testing.expect(t, write_err == nil)
		r := mln_wire.Reader {
			bytes    = encoded[:],
			context_ = parts[:],
		}
		read, ok := set.read_evaluated(&r)
		defer set.destroy_evaluated(&read)
		testing.expect(t, ok && len(r.bytes) == 0)
		testing.expect(t, dot_paint_equal(value, &read))
		cloned := set.clone_evaluated(value)
		defer set.destroy_evaluated(&cloned)
		testing.expect(t, dot_paint_equal(value, &cloned))
	}
}

@(test)
port__layer_type__its_layer_draws_with_the_pass_it_is_lent :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := dot_layer_type.new(nil, context.allocator)
	testing.expect_value(t, layer.lent, 0)
	draws := mln_engine.draws_default()
	defer mln_engine.draws_destroy(&draws)
	dot_layer_type.prepare(&layer, nil, nil, &draws)
	testing.expect_value(t, draws.lends, [mln_engine.Lend_At]bool{.Before_Passes = false, .Pass = true})

	frame := mln_engine.Layer_Frame {
		renderable_size = {width = 1, height = 1},
	}
	dot_layer_type.lend(&layer, .Pass, {frame = &frame})
	testing.expect_value(t, layer.lent, 1)
}
