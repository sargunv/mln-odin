#+test
#+private file
package mln_engine

// Re-evaluation of `mln_style.Dependency.Camera` and
// `mln_style.Dependency.Host` custom expression functions across camera updates
// and targeted host invalidation.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// derive(PropertySet(paint))
@(private = "package")
Probe_Paint :: struct($S: mln_style.Stage = .Transitionable) {
	probe_value: intrinsics.type_field_type(
		mln_style.Of(f32),
		mln_style.STAGE[S],
	) `property:"interpolated=true" default:"0.0"`,
}

Probe_Style :: struct {
	layout:        mln_style.No_Properties,
	paint:         Probe_Paint(.Transitionable),
	transitioning: Probe_Paint(.Transitioning),
	evaluated:     Probe_Paint(.Possibly_Evaluated),
	extra:         struct{},
}

PROBE_STYLE_INFO :: mln_style.Layer_Type_Info {
	name      = "test.expr-probe",
	source    = .None,
	from_json = true,
}

// Not written after start.
probe_style_style_layer_type := mln_style.Style_Layer_Type_Type(Probe_Style) {
	INFO = PROBE_STYLE_INFO,
	clone_paint = probe_paint_clone,
	destroy_paint = probe_paint_destroy,
	paint_set = {
		table = &probe_paint_table,
		field = probe_paint_field,
		untransitioned = probe_paint_untransitioned,
		transitioned = probe_paint_transitioned,
		evaluate_with_previous = probe_paint_evaluate_with_previous,
		has_transition = probe_paint_has_transition,
		dependencies = probe_paint_dependencies,
		evaluated_dependencies = probe_paint_dependencies,
		constants_mask = probe_paint_constants_mask,
		has_feature_transition = probe_paint_has_feature_transition,
		same_for_layout = probe_paint_same_for_layout,
		equal_evaluated = probe_paint_equal,
		collect_evaluated_global_state_refs = probe_paint_collect_global_state_refs,
		collect_evaluated_host_function_refs = probe_paint_collect_host_function_refs,
		write = probe_paint_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Probe_Paint(.Transitionable), ok: bool) {
			return probe_paint_read(Probe_Paint(.Transitionable), r)
		},
		clone_transitioning = probe_paint_clone,
		destroy_transitioning = probe_paint_destroy,
		clone_evaluated = probe_paint_clone,
		destroy_evaluated = probe_paint_destroy,
		write_evaluated = probe_paint_write,
		read_evaluated = proc(r: ^mln_wire.Reader) -> (value: Probe_Paint(.Possibly_Evaluated), ok: bool) {
			return probe_paint_read(Probe_Paint(.Possibly_Evaluated), r)
		},
	},
}

// Free it with `recorded_destroy`.
Recorded :: struct {
	values: [dynamic]Recorded_Value, // Owned.
}

Recorded_Value :: struct {
	layer_id:  string, // Owned.
	evaluated: f32,
}

// The strings of the values come from the array's allocator.
recorded_destroy :: proc(self: ^Recorded) {
	for value in self.values {
		delete(value.layer_id, self.values.allocator)
	}
	delete(self.values)
	self^ = {}
}

// What the layers of `Probe_Style` evaluated. Only one
// test's registry has the layer type, so only that test reaches it. Its memory
// comes from `support.process_allocator()`.
probe_recorded: struct {
	mutex:    sync.Mutex,
	recorded: Recorded, // guarded by mutex
}

// Takes what was recorded, which leaves nothing. Free it with
// `recorded_destroy`.
@(require_results)
take_recorded :: proc() -> Recorded {
	recorded := &probe_recorded
	sync.mutex_guard(&recorded.mutex)
	taken := recorded.recorded
	recorded.recorded = Recorded {
		values = make([dynamic]Recorded_Value, support.process_allocator()),
	}
	return taken
}

Probe_Layer :: struct {
	id:        string, // Owned.
	allocator: runtime.Allocator, // What `id` is from.
}

probe_layer_make :: proc(values: ^Layer_Values(Probe_Style), allocator: runtime.Allocator) -> Probe_Layer {
	return {id = strings.clone(values.style.id, allocator), allocator = allocator}
}

probe_layer_destroy :: proc(self: ^Probe_Layer) {
	delete(self.id, self.allocator)
	self^ = {}
}

probe_layer_evaluate :: proc(self: ^Probe_Layer, cx: Evaluate_Cx(Probe_Style)) -> Evaluation {
	val := mln_style.evaluated_uniform(&cx.evaluated.paint.probe_value)
	recorded := &probe_recorded
	sync.mutex_guard(&recorded.mutex)
	append(&recorded.recorded.values, Recorded_Value{strings.clone(self.id, recorded.recorded.values.allocator), val})
	return EVALUATION_TRANSLUCENT
}

probe_layer_prepare :: proc(
	self: ^Probe_Layer,
	_cx: ^Render_Layer_Prepare_Cx(Probe_Style, struct {}),
	_tiles: []Frame_Tile(No_Tiles),
	_draws: ^Draws,
) {
}

probe_layer_type := Layer_Type(Probe_Layer, Probe_Style, No_Tiles, struct {}) {
	style    = &probe_style_style_layer_type,
	new      = probe_layer_make,
	evaluate = probe_layer_evaluate,
	prepare  = probe_layer_prepare,
	destroy  = probe_layer_destroy,
}

// The bits of an `f64`.
Shared_Atomic_U64 :: struct {
	using arc:  support.Arc,
	atomic_u64: u64, // atomic
}

@(require_results)
shared_bits :: proc(value: f64) -> ^Shared_Atomic_U64 {
	return support.arc_create(Shared_Atomic_U64{atomic_u64 = transmute(u64)value})
}

store_bits :: proc(bits_: ^Shared_Atomic_U64, value: f64) {
	sync.atomic_store_explicit(&bits_.atomic_u64, transmute(u64)value, .Relaxed)
}

@(require_results)
shared_calls :: proc() -> ^Shared_Atomic_Usize {
	return support.arc_create(Shared_Atomic_Usize{})
}

load_calls :: proc(calls: ^Shared_Atomic_Usize) -> int {
	return sync.atomic_load_explicit(&calls.atomic_usize, .Relaxed)
}

Pitch_Expr :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: mln_style.Dynamic_Evaluator,
	calls:             ^Shared_Atomic_Usize, // Strong.
}

@(rodata)
pitch_expr_vtable := mln_style.Dynamic_Evaluator_VTable {
	evaluate = pitch_expr_evaluate,
}

// Returns a strong reference. Takes ownership of `calls`.
@(require_results)
pitch_expr_create :: proc(calls: ^Shared_Atomic_Usize) -> ^mln_style.Dynamic_Evaluator {
	self := support.arc_create(Pitch_Expr{calls = calls}, pitch_expr_destroy)
	self.dynamic_evaluator = {
		owner  = &self.arc,
		vtable = &pitch_expr_vtable,
	}
	return &self.dynamic_evaluator
}

pitch_expr_destroy :: proc(self: ^Pitch_Expr) {
	support.arc_release(self.calls)
}

pitch_expr_evaluate :: proc(
	de: ^mln_style.Dynamic_Evaluator,
	_args: []mln_style.Expr,
	cx: ^mln_style.Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: mln_style.Expression_Value,
	err: mln_style.Evaluation_Error,
) {
	self := container_of(de, Pitch_Expr, "dynamic_evaluator")
	sync.atomic_add_explicit(&self.calls.atomic_usize, 1, .Relaxed)
	pitch := 0.0
	if camera, ok := cx.camera.?; ok {
		pitch = camera.pitch
	}
	return pitch, nil
}

Host_Value_Expr :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: mln_style.Dynamic_Evaluator,
	bits:              ^Shared_Atomic_U64, // Strong.
	calls:             ^Shared_Atomic_Usize, // Strong.
}

@(rodata)
host_value_expr_vtable := mln_style.Dynamic_Evaluator_VTable {
	evaluate = host_value_expr_evaluate,
}

// Returns a strong reference. Takes ownership of `bits_` and `calls`.
@(require_results)
host_value_expr_create :: proc(
	bits_: ^Shared_Atomic_U64,
	calls: ^Shared_Atomic_Usize,
) -> ^mln_style.Dynamic_Evaluator {
	self := support.arc_create(Host_Value_Expr{bits = bits_, calls = calls}, host_value_expr_destroy)
	self.dynamic_evaluator = {
		owner  = &self.arc,
		vtable = &host_value_expr_vtable,
	}
	return &self.dynamic_evaluator
}

host_value_expr_destroy :: proc(self: ^Host_Value_Expr) {
	support.arc_release(self.bits)
	support.arc_release(self.calls)
}

host_value_expr_evaluate :: proc(
	de: ^mln_style.Dynamic_Evaluator,
	_args: []mln_style.Expr,
	_cx: ^mln_style.Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: mln_style.Expression_Value,
	err: mln_style.Evaluation_Error,
) {
	self := container_of(de, Host_Value_Expr, "dynamic_evaluator")
	sync.atomic_add_explicit(&self.calls.atomic_usize, 1, .Relaxed)
	return transmute(f64)sync.atomic_load_explicit(&self.bits.atomic_u64, .Relaxed), nil
}

// Free it with `view_destroy`.
@(require_results)
view_with_pitch :: proc(pitch_deg: f64) -> View {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	limits_err := transform_set_limits(&transform, camera_limits_fixed())
	fmt.assertf(limits_err == nil, "takes the limits: %v", limits_err)
	resize_err := transform_resize(&transform, {256, 256})
	fmt.assertf(resize_err == nil, "resizes: %v", resize_err)
	transform_jump_to(&transform, &Camera_Options{zoom = 5.0, pitch = pitch_deg})
	return view_clone(&transform.state.view)
}

// Adds a function without parameters whose result is a number; an error ends
// the test. Takes ownership of `eval`, a strong reference.
add_number :: proc(
	functions: ^mln_style.Functions,
	name: string,
	dependencies: mln_style.Dependencies,
	eval: ^mln_style.Dynamic_Evaluator,
) {
	allocator := functions.contents_allocator
	overloads := make([dynamic]mln_style.Dynamic_Overload, allocator)
	append(
		&overloads,
		mln_style.Dynamic_Overload {
			result = mln_style.Type_Number{},
			params = make([dynamic]mln_style.Type, allocator),
			dependencies = dependencies,
			eval = eval,
		},
	)
	err := mln_style.functions_add_dynamic(functions, name, overloads)
	fmt.assertf(err == nil, "%s registers: %v", name, err)
}

// Draws a frame of `params`. Takes ownership of `params`.
draw_frame :: proc(renderer: ^Test_Renderer, params: Update_Parameters) {
	update := support.arc_create(params, update_parameters_destroy)
	defer support.arc_release(update)
	test_renderer_events_destroy(test_renderer_frame(renderer, update))
}

set_pitch :: proc(params: ^Update_Parameters, pitch_deg: f64) {
	view_destroy(&params.view)
	params.view = view_with_pitch(pitch_deg)
}

// Replaces the epochs of `params`. Takes ownership of `epochs`.
set_epochs :: proc(params: ^Update_Parameters, epochs: Host_Expression_Epochs) {
	support.arc_release(params.host_expression_epochs)
	params.host_expression_epochs = support.arc_create(epochs, host_expression_epochs_destroy)
}

// Copies `name`.
insert_epoch :: proc(epochs: ^Host_Expression_Epochs, name: string, epoch: u64) {
	mln_style.sorted_map_insert(&epochs.by_name, strings.clone(name, epochs.by_name.allocator), epoch)
}

// Whether `recorded` contains `(id, value)`.
contains :: proc(recorded: ^Recorded, id: string, value: f32) -> bool {
	for entry in recorded.values {
		if entry.layer_id == id && entry.evaluated == value {
			return true
		}
	}
	return false
}

expect_recorded :: proc(t: ^testing.T, recorded: ^Recorded, expected: []Recorded_Value, loc := #caller_location) {
	testing.expectf(
		t,
		slice.equal(recorded.values[:], expected),
		"the layers evaluated %v, not %v",
		recorded.values,
		expected,
		loc = loc,
	)
}

@(test)
render__tests__expression_invalidation__camera_and_host_expression_layers_reevaluate_only_when_their_inputs_change :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitch_calls := shared_calls()
	defer support.arc_release(pitch_calls)
	font_bits := shared_bits(1.0)
	defer support.arc_release(font_bits)
	font_calls := shared_calls()
	defer support.arc_release(font_calls)
	other_bits := shared_bits(10.0)
	defer support.arc_release(other_bits)
	other_calls := shared_calls()
	defer support.arc_release(other_calls)

	builder := registry_builder_make()
	functions := &builder.functions
	builtins_err := mln_style.register_builtin_functions(functions)
	testing.expectf(t, builtins_err == nil, "the builtins register: %v", builtins_err)
	layer_err := registry_builder_add_layer_type(&builder, &probe_layer_type)
	testing.expectf(t, layer_err == nil, "the layer registers: %v", layer_err)
	add_number(functions, "test:pitch", {.Camera}, pitch_expr_create(support.arc_clone(pitch_calls)))
	add_number(
		functions,
		"test:font-scale",
		{.Host},
		host_value_expr_create(support.arc_clone(font_bits), support.arc_clone(font_calls)),
	)
	add_number(
		functions,
		"test:other-host",
		{.Host},
		host_value_expr_create(support.arc_clone(other_bits), support.arc_clone(other_calls)),
	)

	registry := registry_builder_build(builder)
	parsed, parse_err := mln_style.style_from_json(
		registry.style,
		`{
                "version": 8,
                "sources": {},
                "layers": [
                    {"id": "cam", "type": "test.expr-probe", "paint": {"probe-value": ["test:pitch"]}},
                    {"id": "font", "type": "test.expr-probe", "paint": {"probe-value": ["test:font-scale"]}},
                    {"id": "other", "type": "test.expr-probe", "paint": {"probe-value": ["test:other-host"]}}
                ]
            }`,
	)
	testing.expectf(t, parse_err == nil, "the style parses: %v", parse_err)
	style := mln_style.shared_style_create(parsed)
	defer support.arc_release(style)

	// Forgets what was recorded.
	cleared := take_recorded()
	recorded_destroy(&cleared)
	pool_ := pool()
	renderer := test_renderer_with_registry({256, 256}, registry, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)

	// Frame 1: initial evaluation at pitch = 15 deg, font-scale = 1.0, other-host = 10.0.
	params := update_parameters(support.arc_clone(style), view_with_pitch(15.0), .Continuous)
	draw_frame(&renderer, update_parameters_clone(&params))
	initial := take_recorded()
	defer recorded_destroy(&initial)
	expect_recorded(t, &initial, {{"cam", 15.0}, {"font", 1.0}, {"other", 10.0}})

	// Frame 2: pitch changes to 45 deg. Only `cam` re-evaluates; host expressions are untouched.
	font_before := load_calls(font_calls)
	other_before := load_calls(other_calls)
	set_pitch(&params, 45.0)
	draw_frame(&renderer, update_parameters_clone(&params))
	after_pitch := take_recorded()
	defer recorded_destroy(&after_pitch)
	expect_recorded(t, &after_pitch, {{"cam", 45.0}})
	testing.expect_value(t, load_calls(font_calls), font_before)
	testing.expect_value(t, load_calls(other_calls), other_before)

	// Frame 3: targeted host invalidation of `test:font-scale` only.
	store_bits(font_bits, 1.75)
	epochs := host_expression_epochs_default()
	insert_epoch(&epochs, "test:font-scale", 1)
	set_epochs(&params, host_expression_epochs_clone(&epochs))
	draw_frame(&renderer, update_parameters_clone(&params))
	after_font := take_recorded()
	defer recorded_destroy(&after_font)
	// `font` re-evaluates to 1.75; `other` is NOT called again even though its layer has HOST dep.
	testing.expectf(t, contains(&after_font, "font", 1.75), "%v", after_font.values)
	testing.expect_value(t, load_calls(other_calls), other_before)

	// Frame 4: wildcard invalidation bumps `all` -> both host expressions re-evaluate.
	store_bits(other_bits, 22.0)
	epochs.all = 1
	set_epochs(&params, epochs)
	draw_frame(&renderer, params)
	after_all := take_recorded()
	defer recorded_destroy(&after_all)
	testing.expectf(t, contains(&after_all, "other", 22.0), "%v", after_all.values)
}

@(test)
render__tests__expression_invalidation__light_and_sky_respect_targeted_host_and_camera_invalidation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	light_bits := shared_bits(0.4)
	defer support.arc_release(light_bits)
	light_calls := shared_calls()
	defer support.arc_release(light_calls)
	sky_bits := shared_bits(0.2)
	defer support.arc_release(sky_bits)
	sky_calls := shared_calls()
	defer support.arc_release(sky_calls)

	builder := registry_builder_make()
	functions := &builder.functions
	add_number(
		functions,
		"test:light-host",
		{.Host},
		host_value_expr_create(support.arc_clone(light_bits), support.arc_clone(light_calls)),
	)
	add_number(
		functions,
		"test:sky-host",
		{.Host},
		host_value_expr_create(support.arc_clone(sky_bits), support.arc_clone(sky_calls)),
	)
	registry := registry_builder_build(builder)
	parsed, parse_err := mln_style.style_from_json(
		registry.style,
		`{
                "version": 8,
                "sources": {},
                "light": { "intensity": ["test:light-host"] },
                "sky": { "atmosphere-blend": ["test:sky-host"] },
                "layers": []
            }`,
	)
	testing.expectf(t, parse_err == nil, "the style parses: %v", parse_err)
	style := mln_style.shared_style_create(parsed)
	defer support.arc_release(style)

	pool_ := pool()
	renderer := test_renderer_with_registry({64, 64}, registry, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)

	// Frame 1: initial evaluation runs both light and sky HOST expressions.
	params := update_parameters(support.arc_clone(style), view_with_pitch(10.0), .Continuous)
	draw_frame(&renderer, update_parameters_clone(&params))
	light_after_init := load_calls(light_calls)
	sky_after_init := load_calls(sky_calls)
	testing.expect(t, light_after_init >= 1)
	testing.expect(t, sky_after_init >= 1)

	// Frame 2: pitch-only camera change does not re-evaluate unrelated HOST light/sky properties.
	set_pitch(&params, 40.0)
	draw_frame(&renderer, update_parameters_clone(&params))
	testing.expect_value(t, load_calls(light_calls), light_after_init)
	testing.expect_value(t, load_calls(sky_calls), sky_after_init)

	// Frame 3: invalidating `test:sky-host` re-evaluates sky without touching `test:light-host`.
	store_bits(sky_bits, 0.8)
	epochs := host_expression_epochs_default()
	insert_epoch(&epochs, "test:sky-host", 1)
	set_epochs(&params, host_expression_epochs_clone(&epochs))
	draw_frame(&renderer, update_parameters_clone(&params))
	testing.expect(t, load_calls(sky_calls) > sky_after_init)
	testing.expect_value(t, load_calls(light_calls), light_after_init)

	// Frame 4: invalidating `test:light-host` re-evaluates light without touching `test:sky-host`.
	sky_after_sky := load_calls(sky_calls)
	store_bits(light_bits, 0.9)
	insert_epoch(&epochs, "test:light-host", 1)
	set_epochs(&params, epochs)
	draw_frame(&renderer, params)
	testing.expect(t, load_calls(light_calls) > light_after_init)
	testing.expect_value(t, load_calls(sky_calls), sky_after_sky)
}
