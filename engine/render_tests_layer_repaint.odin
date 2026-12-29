#+test
#+private file
package mln_engine

// Frame clock propagation to `Layer_Type.evaluate` and `Layer_Type.prepare`,
// and continuous / scheduled layer repaint signaling (`Evaluation.repaint`).

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// What the test layer's `evaluate` returns next, based on the frame's time.
Repaint_Plan :: union #no_nil {
	// Default `EVALUATION_TRANSLUCENT` with no repaint requested.
	Repaint_Plan_Idle,
	// Requests `Repaint_Now` while `time_point < until`, then stops.
	Repaint_Plan_Continuous_Until,
	// Requests `Repaint_At(at)` while `time_point < at`, then stops.
	Repaint_Plan_Scheduled_At,
	// Always returns the given `Evaluation`.
	Evaluation,
}

Repaint_Plan_Idle :: struct {}

Repaint_Plan_Continuous_Until :: distinct time.Tick

Repaint_Plan_Scheduled_At :: distinct time.Tick

// What the copies of a `Probe_Handle` share.
Probe_State :: struct {
	using arc:      support.Arc,
	mutex:          sync.Mutex,
	plan:           Repaint_Plan, // guarded by mutex
	evaluate_times: [dynamic]Maybe(time.Tick), // guarded by mutex. Owned.
	prepare_times:  [dynamic]Maybe(time.Tick), // guarded by mutex. Owned.
}

probe_state_destroy :: proc(self: ^Probe_State) {
	delete(self.evaluate_times)
	delete(self.prepare_times)
}

// One that never asks for a repaint is
// `probe_handle_make(Repaint_Plan_Idle{})`.
Probe_Handle :: struct {
	state: ^Probe_State, // Strong.
}

// Returns memory from `allocator`; free it with `probe_handle_destroy`.
@(require_results)
probe_handle_make :: proc(plan: Repaint_Plan, allocator := context.allocator) -> Probe_Handle {
	state := Probe_State {
		plan           = plan,
		evaluate_times = make([dynamic]Maybe(time.Tick), allocator),
		prepare_times  = make([dynamic]Maybe(time.Tick), allocator),
	}
	return {support.arc_create(state, probe_state_destroy, allocator)}
}

// Another reference to the same state.
@(require_results)
probe_handle_clone :: proc(self: ^Probe_Handle, allocator := context.allocator) -> Probe_Handle {
	return {support.arc_clone(self.state)}
}

probe_handle_destroy :: proc(self: ^Probe_Handle, allocator := context.allocator) {
	support.arc_release(self.state)
	self^ = {}
}

record_evaluate :: proc(self: ^Probe_Handle, time_: Maybe(time.Tick)) {
	sync.mutex_guard(&self.state.mutex)
	append(&self.state.evaluate_times, time_)
}

record_prepare :: proc(self: ^Probe_Handle, time_: Maybe(time.Tick)) {
	sync.mutex_guard(&self.state.mutex)
	append(&self.state.prepare_times, time_)
}

// In temp memory.
@(require_results)
evaluate_times :: proc(self: ^Probe_Handle) -> []Maybe(time.Tick) {
	sync.mutex_guard(&self.state.mutex)
	return slice.clone(self.state.evaluate_times[:], context.temp_allocator)
}

// In temp memory.
@(require_results)
prepare_times :: proc(self: ^Probe_Handle) -> []Maybe(time.Tick) {
	sync.mutex_guard(&self.state.mutex)
	return slice.clone(self.state.prepare_times[:], context.temp_allocator)
}

expect_times :: proc(t: ^testing.T, times, expected: []Maybe(time.Tick), loc := #caller_location) {
	testing.expectf(t, slice.equal(times, expected), "the times are %v, not %v", times, expected, loc = loc)
}

Probe_Style :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         Probe_Handle,
}

PROBE_STYLE_INFO :: mln_style.Layer_Type_Info {
	name      = "test.probe",
	source    = .None,
	from_json = false,
}

// Not written after start.
probe_style_style_layer_type := mln_style.Style_Layer_Type_Type(Probe_Style) {
	INFO          = PROBE_STYLE_INFO,
	clone_extra   = probe_handle_clone,
	destroy_extra = probe_handle_destroy,
}

Probe_Layer :: struct {
	state: Probe_Handle, // Owned.
}

probe_layer_make :: proc(values: ^Layer_Values(Probe_Style), allocator: runtime.Allocator) -> Probe_Layer {
	return {state = probe_handle_clone(&values.style.extra)}
}

probe_layer_destroy :: proc(self: ^Probe_Layer) {
	probe_handle_destroy(&self.state)
}

probe_layer_evaluate :: proc(self: ^Probe_Layer, cx: Evaluate_Cx(Probe_Style)) -> Evaluation {
	now := cx.parameters.now
	record_evaluate(&self.state, now)
	plan: Repaint_Plan
	if sync.mutex_guard(&self.state.state.mutex) {
		plan = self.state.state.plan
	}
	// Whether there is a time and it is before `time_`.
	is_before :: proc(now: Maybe(time.Tick), time_: time.Tick) -> bool {
		at, ok := now.?
		return ok && time.tick_diff(at, time_) > 0
	}
	evaluation := EVALUATION_TRANSLUCENT
	switch p in plan {
	case Repaint_Plan_Idle:
	case Repaint_Plan_Continuous_Until:
		evaluation.repaint = Repaint_Idle{}
		if is_before(now, time.Tick(p)) {
			evaluation.repaint = Repaint_Now{}
		}
	case Repaint_Plan_Scheduled_At:
		evaluation.repaint = Repaint_Idle{}
		if is_before(now, time.Tick(p)) {
			evaluation.repaint = Repaint_At(p)
		}
	case Evaluation:
		evaluation = p
	}
	return evaluation
}

probe_layer_prepare :: proc(
	self: ^Probe_Layer,
	cx: ^Render_Layer_Prepare_Cx(Probe_Style, struct {}),
	_tiles: []Frame_Tile(No_Tiles),
	_out: ^Draws,
) {
	assert(cx.frame.time_point == cx.frame.time_point)
	record_prepare(&self.state, cx.frame.time_point)
}

probe_layer_type := Layer_Type(Probe_Layer, Probe_Style, No_Tiles, struct {}) {
	style    = &probe_style_style_layer_type,
	new      = probe_layer_make,
	evaluate = probe_layer_evaluate,
	prepare  = probe_layer_prepare,
	destroy  = probe_layer_destroy,
}

// A probe layer that opts into retaining prepared map draws across unchanged
// frames (`RETAIN_DRAWS = true`).
Retained_Probe_Style :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         Probe_Handle,
}

RETAINED_PROBE_STYLE_INFO :: mln_style.Layer_Type_Info {
	name      = "test.retained-probe",
	source    = .None,
	from_json = false,
}

// Not written after start.
retained_probe_style_style_layer_type := mln_style.Style_Layer_Type_Type(Retained_Probe_Style) {
	INFO          = RETAINED_PROBE_STYLE_INFO,
	clone_extra   = probe_handle_clone,
	destroy_extra = probe_handle_destroy,
}

Retained_Probe_Layer :: struct {
	state: Probe_Handle, // Owned.
}

RETAINED_PROBE_LAYER_RETAIN_DRAWS :: true

retained_probe_layer_make :: proc(
	values: ^Layer_Values(Retained_Probe_Style),
	allocator: runtime.Allocator,
) -> Retained_Probe_Layer {
	return {state = probe_handle_clone(&values.style.extra)}
}

retained_probe_layer_destroy :: proc(self: ^Retained_Probe_Layer) {
	probe_handle_destroy(&self.state)
}

retained_probe_layer_prepare :: proc(
	self: ^Retained_Probe_Layer,
	cx: ^Render_Layer_Prepare_Cx(Retained_Probe_Style, struct {}),
	_tiles: []Frame_Tile(No_Tiles),
	_out: ^Draws,
) {
	record_prepare(&self.state, cx.frame.time_point)
}

retained_probe_layer_type := Layer_Type(Retained_Probe_Layer, Retained_Probe_Style, No_Tiles, struct {}) {
	style        = &retained_probe_style_style_layer_type,
	RETAIN_DRAWS = RETAINED_PROBE_LAYER_RETAIN_DRAWS,
	new          = retained_probe_layer_make,
	prepare      = retained_probe_layer_prepare,
	destroy      = retained_probe_layer_destroy,
}

// The opacities that the layers drew with, in order.
Shared_Opacities :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	opacities: [dynamic]f32, // guarded by mutex. Owned.
}

// A copy in temp memory.
@(require_results)
recorded_opacities :: proc(self: ^Shared_Opacities) -> []f32 {
	sync.mutex_guard(&self.mutex)
	return slice.clone(self.opacities[:], context.temp_allocator)
}

// A raster-tiled layer with `RETAIN_DRAWS = true` and a 300ms tile fade,
// recording each `prepare` call's observed opacity (`tile_tile_fade_shown` or
// `1.0`).
Fading_Raster_Style :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         ^Shared_Opacities, // Strong.
}

FADING_RASTER_STYLE_INFO :: mln_style.Layer_Type_Info {
	name      = "test.fading-raster",
	source    = .Raster,
	from_json = false,
}

// Not written after start.
fading_raster_style_style_layer_type := mln_style.Style_Layer_Type_Type(Fading_Raster_Style) {
	INFO = FADING_RASTER_STYLE_INFO,
	clone_extra = proc(
		extra: ^^Shared_Opacities,
		allocator := context.allocator,
	) -> ^Shared_Opacities {return support.arc_clone(extra^)},
	destroy_extra = proc(extra: ^^Shared_Opacities, allocator := context.allocator) {
		support.arc_release(extra^)
		extra^ = nil
	},
}

Fading_Raster_Layer :: struct {
	opacities: ^Shared_Opacities, // Strong.
}

FADING_RASTER_LAYER_RETAIN_DRAWS :: true

fading_raster_layer_tile_fade :: proc(_values: ^Evaluated_Layer(Fading_Raster_Style)) -> time.Duration {
	return 300 * time.Millisecond
}

fading_raster_layer_make :: proc(
	values: ^Layer_Values(Fading_Raster_Style),
	allocator: runtime.Allocator,
) -> Fading_Raster_Layer {
	return {opacities = support.arc_clone(values.style.extra)}
}

fading_raster_layer_destroy :: proc(self: ^Fading_Raster_Layer) {
	support.arc_release(self.opacities)
	self^ = {}
}

fading_raster_layer_tile :: proc(
	self: ^Fading_Raster_Layer,
	_cx: ^Tile_Cx(Fading_Raster_Style),
	_tile: Frame_Tile(Raster_Tiles),
	_data: Raster_Tile,
	_previous: Maybe(struct {}),
) -> Maybe(struct {}) {
	no_resources: struct{}
	return no_resources
}

fading_raster_layer_prepare :: proc(
	self: ^Fading_Raster_Layer,
	_cx: ^Render_Layer_Prepare_Cx(Fading_Raster_Style, struct {}),
	tiles: []Frame_Tile(Raster_Tiles),
	_out: ^Draws,
) {
	if len(tiles) == 0 {
		return
	}
	opacity := f32(1.0)
	if fade, fades := tiles[0].fade.?; fades {
		opacity = tile_tile_fade_shown(fade, 300 * time.Millisecond)
	}
	sync.mutex_guard(&self.opacities.mutex)
	append(&self.opacities.opacities, opacity)
}

fading_raster_layer_type := Layer_Type(Fading_Raster_Layer, Fading_Raster_Style, Raster_Tiles, struct {}) {
	style        = &fading_raster_style_style_layer_type,
	tile_fade    = fading_raster_layer_tile_fade,
	RETAIN_DRAWS = FADING_RASTER_LAYER_RETAIN_DRAWS,
	new          = fading_raster_layer_make,
	tile         = fading_raster_layer_tile,
	prepare      = fading_raster_layer_prepare,
	destroy      = fading_raster_layer_destroy,
}

// A minimal layer that relies on the default `Layer_Type.evaluate`
// implementation.
Default_Eval_Style :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         struct{},
}

DEFAULT_EVAL_STYLE_INFO :: mln_style.Layer_Type_Info {
	name      = "test.default-eval",
	source    = .None,
	from_json = false,
}

// Not written after start.
default_eval_style_style_layer_type := mln_style.Style_Layer_Type_Type(Default_Eval_Style) {
	INFO = DEFAULT_EVAL_STYLE_INFO,
}

Default_Eval_Layer :: struct {}

default_eval_layer_make :: proc(
	_values: ^Layer_Values(Default_Eval_Style),
	allocator: runtime.Allocator,
) -> Default_Eval_Layer {
	return {}
}

default_eval_layer_type := Layer_Type(Default_Eval_Layer, Default_Eval_Style, No_Tiles, struct {}) {
	style = &default_eval_style_style_layer_type,
	new   = default_eval_layer_make,
}

Harness :: struct {
	registry:  ^Registry, // Strong.
	renderer:  Test_Renderer, // Owned.
	transform: Transform, // Owned.
	style:     mln_style.Style, // Owned.
}

// Free it with `harness_destroy`.
@(require_results)
harness_make :: proc() -> Harness {
	builder := registry_builder_make()
	builtins_err := mln_style.register_builtin_functions(&builder.functions)
	fmt.assertf(builtins_err == nil, "the builtins register: %v", builtins_err)
	add_err := registry_builder_add_layer_type(&builder, &probe_layer_type)
	fmt.assertf(add_err == nil, "the probe layer registers: %v", add_err)
	add_err = registry_builder_add_layer_type(&builder, &retained_probe_layer_type)
	fmt.assertf(add_err == nil, "the retained probe layer registers: %v", add_err)
	add_err = registry_builder_add_layer_type(&builder, &default_eval_layer_type)
	fmt.assertf(add_err == nil, "the default layer registers: %v", add_err)
	registry := registry_builder_build(builder)
	pool_ := pool()
	renderer := test_renderer_with_registry({64, 64}, support.arc_clone(registry), &pool_)
	pool_destroy(&pool_)
	transform := transform_make(.Height_Only)
	resize_err := transform_resize(&transform, {64, 64})
	fmt.assertf(resize_err == nil, "resizes: %v", resize_err)
	style := mln_style.style_make(support.arc_clone(registry.style))
	return {registry = registry, renderer = renderer, transform = transform, style = style}
}

harness_destroy :: proc(self: ^Harness) {
	support.arc_release(self.registry)
	test_renderer_destroy(&self.renderer)
	transform_destroy(&self.transform)
	mln_style.style_destroy(&self.style)
	self^ = {}
}

// Adds `layer` on top. Takes ownership of `layer`.
add_layer :: proc(style: ^mln_style.Style, layer: mln_style.Layer) {
	err := mln_style.style_apply(style, mln_style.Edit_Add_Layer{layer = layer, before = nil})
	fmt.assertf(err == nil, "adds the layer: %v", err)
}

// The caller owns the handle: free it with `probe_handle_destroy`.
@(require_results)
harness_add_probe :: proc(
	self: ^Harness,
	id: string,
	plan: Repaint_Plan,
	visibility: mln_style.Visibility_Type,
	min_zoom, max_zoom: f64,
) -> Probe_Handle {
	handle := probe_handle_make(plan)
	layer_style := mln_style.layer_style_create(&probe_style_style_layer_type, strings.clone(id), strings.clone(""))
	probe_handle_destroy(&layer_style.extra)
	layer_style.extra = probe_handle_clone(&handle)
	layer := mln_style.layer_from_style(&layer_style.erased_layer_style, self.registry.style)
	mln_style.layer_set_visibility(&layer, visibility)
	mln_style.layer_set_min_zoom(&layer, min_zoom)
	mln_style.layer_set_max_zoom(&layer, max_zoom)
	add_layer(&self.style, layer)
	return handle
}

harness_set_visibility :: proc(self: ^Harness, id: string, visibility: mln_style.Visibility_Type) {
	json_ := `"visible"` if visibility == .Visible else `"none"`
	err := mln_style.style_set_layer_property_json(&self.style, id, "visibility", json_)
	fmt.assertf(err == nil, "sets the visibility: %v", err)
}

// Draws a frame, which must not fail, and returns its report's repaint.
harness_frame :: proc(self: ^Harness, mode: Map_Mode, time_point: Maybe(time.Tick)) -> Repaint {
	parameters := update_parameters(
		mln_style.shared_style_create(mln_style.style_clone(&self.style)),
		view_clone(&self.transform.state.view),
		mode,
	)
	parameters.time_point = time_point
	parameters.fade_duration = time.Duration(0)
	update := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(update)
	events := test_renderer_frame(&self.renderer, update)
	defer test_renderer_events_destroy(events)
	for &event in events {
		if finished, ok := &event.(Renderer_Event_Render_Frame_Finished); ok {
			fmt.assertf(finished.error == nil, "frame failed: %v", finished.error)
			return finished.repaint
		}
	}
	fmt.assertf(false, "the frame's report")
	return Repaint_Idle{}
}

@(test)
render__tests__layer_repaint__custom_layer_receives_frame_time_point_in_evaluate_and_prepare :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness := harness_make()
	defer harness_destroy(&harness)
	start := start_time()
	t1 := time.tick_add(start, 16 * time.Millisecond)
	probe := harness_add_probe(
		&harness,
		"probe",
		Repaint_Plan_Continuous_Until(time.tick_add(t1, 16 * time.Millisecond)),
		.Visible,
		0.0,
		24.0,
	)
	defer probe_handle_destroy(&probe)

	harness_frame(&harness, .Continuous, start)
	harness_frame(&harness, .Continuous, t1)
	// Static mode has no frame clock; the layer re-evaluates with nil.
	testing.expect_value(t, harness_frame(&harness, .Static, nil), Repaint(Repaint_Idle{}))

	expect_times(t, evaluate_times(&probe), {start, t1, nil})
	expect_times(t, prepare_times(&probe), {start, t1, nil})
}

@(test)
render__tests__layer_repaint__continuous_needs_repaint_drives_frames_until_layer_stops :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness := harness_make()
	defer harness_destroy(&harness)
	start := start_time()
	end := time.tick_add(start, 100 * time.Millisecond)
	probe := harness_add_probe(&harness, "anim", Repaint_Plan_Continuous_Until(end), .Visible, 0.0, 24.0)
	defer probe_handle_destroy(&probe)

	testing.expect_value(t, harness_frame(&harness, .Continuous, start), Repaint(Repaint_Now{}))
	testing.expect_value(
		t,
		harness_frame(&harness, .Continuous, time.tick_add(start, 50 * time.Millisecond)),
		Repaint(Repaint_Now{}),
	)
	testing.expect_value(t, harness_frame(&harness, .Continuous, end), Repaint(Repaint_Idle{}))

	// Once the layer stops asking for repaints, subsequent frames do not
	// re-evaluate it and the map remains idle.
	eval_count_at_end := len(evaluate_times(&probe))
	testing.expect_value(t, eval_count_at_end, 3)
	testing.expect_value(
		t,
		harness_frame(&harness, .Continuous, time.tick_add(end, 50 * time.Millisecond)),
		Repaint(Repaint_Idle{}),
	)
	testing.expect_value(t, len(evaluate_times(&probe)), eval_count_at_end)
}

@(test)
render__tests__layer_repaint__scheduled_repaint_at_waits_until_deadline_then_reevaluates :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness := harness_make()
	defer harness_destroy(&harness)
	start := start_time()
	due := time.tick_add(start, 200 * time.Millisecond)
	probe := harness_add_probe(&harness, "blink", Repaint_Plan_Scheduled_At(due), .Visible, 0.0, 24.0)
	defer probe_handle_destroy(&probe)

	testing.expect_value(t, harness_frame(&harness, .Continuous, start), Repaint(Repaint_At(due)))
	expect_times(t, evaluate_times(&probe), {start})

	// An earlier frame before the deadline preserves the instant without
	// re-evaluating the layer.
	testing.expect_value(
		t,
		harness_frame(&harness, .Continuous, time.tick_add(start, 50 * time.Millisecond)),
		Repaint(Repaint_At(due)),
	)
	expect_times(t, evaluate_times(&probe), {start})

	// At the deadline, the layer re-evaluates and clears the instant.
	testing.expect_value(t, harness_frame(&harness, .Continuous, due), Repaint(Repaint_Idle{}))
	expect_times(t, evaluate_times(&probe), {start, due})

	// Subsequent frames stay idle.
	testing.expect_value(
		t,
		harness_frame(&harness, .Continuous, time.tick_add(due, 50 * time.Millisecond)),
		Repaint(Repaint_Idle{}),
	)
	expect_times(t, evaluate_times(&probe), {start, due})
}

@(test)
render__tests__layer_repaint__hidden_out_of_zoom_and_static_layers_do_not_request_repaints :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness := harness_make()
	defer harness_destroy(&harness)
	start := start_time()
	due := time.tick_add(start, 100 * time.Millisecond)
	always_repaint := EVALUATION_TRANSLUCENT
	always_repaint.repaint = Repaint_Now{}
	always_scheduled := EVALUATION_TRANSLUCENT
	always_scheduled.repaint = Repaint_At(due)

	// Hidden layer does not request repaints until made visible.
	hidden := harness_add_probe(&harness, "hidden", always_repaint, .None, 0.0, 24.0)
	probe_handle_destroy(&hidden)
	testing.expect_value(t, harness_frame(&harness, .Continuous, start), Repaint(Repaint_Idle{}))

	harness_set_visibility(&harness, "hidden", .Visible)
	testing.expect_value(t, harness_frame(&harness, .Continuous, start), Repaint(Repaint_Now{}))
	harness_set_visibility(&harness, "hidden", .None)
	testing.expect_value(t, harness_frame(&harness, .Continuous, start), Repaint(Repaint_Idle{}))

	// Layer outside its zoom range does not request repaints until in range.
	ranged := harness_add_probe(&harness, "ranged", always_scheduled, .Visible, 5.0, 24.0)
	defer probe_handle_destroy(&ranged)
	transform_jump_to(&harness.transform, &Camera_Options{zoom = 2.0})
	testing.expect_value(t, harness_frame(&harness, .Continuous, start), Repaint(Repaint_Idle{}))

	transform_jump_to(&harness.transform, &Camera_Options{zoom = 6.0})
	testing.expect_value(t, harness_frame(&harness, .Continuous, start), Repaint(Repaint_At(due)))

	// Static mode never requests repaints even for visible layers in range.
	harness_set_visibility(&harness, "hidden", .Visible)
	testing.expect_value(t, harness_frame(&harness, .Static, nil), Repaint(Repaint_Idle{}))
	times := evaluate_times(&ranged)
	testing.expectf(t, len(times) != 0 && times[len(times) - 1] == nil, "the times are %v", times)
}

@(test)
render__tests__layer_repaint__default_evaluation_leaves_idle_map_without_repaint :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness := harness_make()
	defer harness_destroy(&harness)
	layer_style := mln_style.layer_style_create(
		&default_eval_style_style_layer_type,
		strings.clone("idle"),
		strings.clone(""),
	)
	add_layer(&harness.style, mln_style.layer_from_style(&layer_style.erased_layer_style, harness.registry.style))

	start := start_time()
	testing.expect_value(t, harness_frame(&harness, .Continuous, start), Repaint(Repaint_Idle{}))
	testing.expect_value(
		t,
		harness_frame(&harness, .Continuous, time.tick_add(start, 16 * time.Millisecond)),
		Repaint(Repaint_Idle{}),
	)
}

@(test)
render__tests__layer_repaint__retained_draws_skip_prepare_until_frame_or_layer_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness := harness_make()
	defer harness_destroy(&harness)
	handle := probe_handle_make(Repaint_Plan_Idle{})
	defer probe_handle_destroy(&handle)
	layer_style := mln_style.layer_style_create(
		&retained_probe_style_style_layer_type,
		strings.clone("retained"),
		strings.clone(""),
	)
	probe_handle_destroy(&layer_style.extra)
	layer_style.extra = probe_handle_clone(&handle)
	add_layer(&harness.style, mln_style.layer_from_style(&layer_style.erased_layer_style, harness.registry.style))

	// First frame prepares the layer.
	start := start_time()
	harness_frame(&harness, .Continuous, start)
	testing.expect_value(t, len(prepare_times(&handle)), 1)

	// Identical camera/style on a later tick skips prepare.
	t1 := time.tick_add(start, 16 * time.Millisecond)
	harness_frame(&harness, .Continuous, t1)
	testing.expect_value(t, len(prepare_times(&handle)), 1)

	// Moving the camera invalidates retained draws and re-runs prepare.
	t2 := time.tick_add(start, 32 * time.Millisecond)
	transform_jump_to(&harness.transform, &Camera_Options{zoom = 3.0})
	harness_frame(&harness, .Continuous, t2)
	testing.expect_value(t, len(prepare_times(&handle)), 2)

	// Staying at the new camera skips prepare again.
	t3 := time.tick_add(start, 48 * time.Millisecond)
	harness_frame(&harness, .Continuous, t3)
	testing.expect_value(t, len(prepare_times(&handle)), 2)

	// Restyling the layer invalidates retained draws.
	t4 := time.tick_add(start, 64 * time.Millisecond)
	harness_set_visibility(&harness, "retained", .None)
	harness_frame(&harness, .Continuous, t4)
	harness_set_visibility(&harness, "retained", .Visible)
	harness_frame(&harness, .Continuous, t4)
	testing.expect_value(t, len(prepare_times(&handle)), 3)
}

// What the raster test's `draw_at` closure captures. Borrowed.
Drawing :: struct {
	file_source: ^File_Source,
	style:       ^mln_style.Shared_Style,
	transform:   ^Transform,
	renderer:    ^Test_Renderer,
}

draw_at :: proc(self: ^Drawing, time_: time.Tick) {
	parameters := update_parameters(support.arc_clone(self.style), view_clone(&self.transform.state.view), .Continuous)
	parameters.time_point = time_
	parameters.file_source = file_source_retain(self.file_source)
	update := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(update)
	test_renderer_events_destroy(test_renderer_frame(self.renderer, update))
}

expect_opacities :: proc(t: ^testing.T, opacities: ^Shared_Opacities, expected: []f32, loc := #caller_location) {
	recorded := recorded_opacities(opacities)
	testing.expectf(t, slice.equal(recorded, expected), "the opacities are %v, not %v", recorded, expected, loc = loc)
}

@(test)
render__tests__layer_repaint__retained_raster_layer_reprepares_on_first_frame_after_tile_fade_expires :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
	defer mln_style.bitmap_image_destroy(&image)
	slice.fill(image.data[:], 255)
	png := mln_wire.shared_bytes_create(encode_png(&image))

	builder := registry_builder_make()
	builtins_err := mln_style.register_builtin_functions(&builder.functions)
	testing.expectf(t, builtins_err == nil, "the builtins register: %v", builtins_err)
	sources_err := register_source_types(&builder)
	testing.expectf(t, sources_err == nil, "the source types register: %v", sources_err)
	layer_err := registry_builder_add_layer_type(&builder, &fading_raster_layer_type)
	testing.expectf(t, layer_err == nil, "the layer registers: %v", layer_err)
	registry := registry_builder_build(builder)

	parsed, parse_err := mln_style.style_from_json(
		registry.style,
		`{"version": 8, "sources": {"raster": {"type": "raster", "tiles": ["raster/{z}/{x}/{y}.png"], "tileSize": 256}}, "layers": []}`,
	)
	defer mln_style.style_destroy(&parsed)
	testing.expectf(t, parse_err == nil, "the style parses: %v", parse_err)
	built := mln_style.style_make(support.arc_clone(registry.style))
	it := mln_style.source_list_iter(parsed.sources)
	for source in mln_style.source_list_iter_next(&it) {
		add_err := mln_style.style_apply(&built, mln_style.Edit_Add_Source(ready(mln_style.source_clone(source))))
		testing.expectf(t, add_err == nil, "adds the source: %v", add_err)
	}

	opacities := support.arc_create(Shared_Opacities{opacities = make([dynamic]f32)}, proc(self: ^Shared_Opacities) {
		delete(self.opacities)
	})
	defer support.arc_release(opacities)
	layer_style := mln_style.layer_style_create(
		&fading_raster_style_style_layer_type,
		strings.clone("fading"),
		strings.clone("raster"),
	)
	support.arc_release(layer_style.extra)
	layer_style.extra = support.arc_clone(opacities)
	add_layer(&built, mln_style.layer_from_style(&layer_style.erased_layer_style, registry.style))
	style := mln_style.shared_style_create(built)
	defer support.arc_release(style)

	stub := stub_file_source_create(.Synchronous)
	defer support.arc_release(stub)
	stub_file_source_set_global_response(
		stub,
		support.closure_create(png, proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
				return response_ok(support.arc_clone((^Data)(env)^))
			}, proc(env: ^Data) {
				support.arc_release(env^)
			}),
	)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_with_registry({64, 64}, registry, &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {64, 64})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)

	start := start_time()
	drawing := Drawing {
		file_source = &stub.file_source,
		style       = style,
		transform   = &transform,
		renderer    = &renderer,
	}

	// Drive frames at `start` until the raster tile finishes loading and begins its 300ms fade.
	for _ in 0 ..< 4 {
		draw_at(&drawing, start)
		if len(recorded_opacities(opacities)) != 0 {
			break
		}
		pool_run_all(&pool_)
	}
	expect_opacities(t, opacities, {0.0})

	// Mid-fade re-prepares with partial opacity.
	draw_at(&drawing, time.tick_add(start, 150 * time.Millisecond))
	expect_opacities(t, opacities, {0.0, 0.5})

	// First frame after fade expiry on the same camera must re-prepare with full opacity (1.0).
	draw_at(&drawing, time.tick_add(start, 400 * time.Millisecond))
	expect_opacities(t, opacities, {0.0, 0.5, 1.0})

	// Subsequent identical frame retains the final full-opacity draws.
	draw_at(&drawing, time.tick_add(start, 500 * time.Millisecond))
	expect_opacities(t, opacities, {0.0, 0.5, 1.0})
}
