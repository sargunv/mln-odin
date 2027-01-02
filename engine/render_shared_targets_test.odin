#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

context_ :: proc() -> Draw_Context {
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	return draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
}

// Shared targets of `names`, as a frame begins them. Free it with
// `shared_targets_destroy`.
targets :: proc(draw_context: ^Draw_Context, names: []string) -> Shared_Targets {
	kind := mln_gfx.Texture_Channel_Data_Type.Unsigned_Byte
	size := mln_gfx.Size{4, 4}
	made := shared_targets_default()
	for name in names {
		append(
			&made.targets,
			Shared_Target_Entry {
				name = support.shared_string_create(name),
				kind = kind,
				max_scale = nil,
				size = size,
				target = target_make(draw_context, size, kind, mln_gfx.RGBA_TRANSPARENT),
			},
		)
	}
	made.active = true
	return made
}

// Makes the draws of the frame's layer at `index`, which reads `reads`
// and is routed into `to`, and returns whether its route stands.
layer :: proc(shared_targets: ^Shared_Targets, index: int, reads: []string, to: Maybe(int)) -> bool {
	shared_targets_begin_layer(shared_targets, index, to)
	id := fmt.tprintf("layer %d", index)
	for name in reads {
		if texture, ok := shared_targets_read(shared_targets, id, name); ok {
			store_shared_destroy(&texture)
		}
	}
	return shared_targets_end_layer(shared_targets, id)
}

// The targets that `order` draws passes into, in temp memory.
shared :: proc(order: []Shared_Targets_Run) -> []int {
	passes := make([dynamic]int, context.temp_allocator)
	for run in order {
		switch run in run {
		case Shared_Targets_Run_Shared:
			append(&passes, int(run))
		case Shared_Targets_Run_Own:
		}
	}
	return passes[:]
}

// The indexes of the layers routed into `target`, in temp memory.
writers :: proc(shared_targets: ^Shared_Targets, target: int) -> []int {
	indexes := make([dynamic]int, context.temp_allocator)
	it := shared_targets_writers(shared_targets, target)
	for index in shared_targets_writers_next(&it) {
		append(&indexes, index)
	}
	return indexes[:]
}

expect_slice :: proc(t: ^testing.T, got, expected: []$E, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, expected), "expected %v, got %v", expected, got, loc = loc)
}

@(test)
render__shared_targets__tests__a_target_draws_after_its_writers_and_before_its_readers_wherever_they_are :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	draw_context := context_()
	defer draw_context_destroy(&draw_context)
	shared_targets := targets(&draw_context, {"a", "b"})
	defer shared_targets_destroy(&shared_targets)
	// A reader of `b` below the layer that draws `b` from `a`, and `a`'s
	// writer at the top.
	testing.expect(t, layer(&shared_targets, 0, {"b"}, nil))
	testing.expect(t, layer(&shared_targets, 1, {"a"}, 1))
	testing.expect(t, layer(&shared_targets, 2, {}, 0))
	shared_targets_finish_frame(&shared_targets)
	expect_slice(
		t,
		shared_targets.order[:],
		[]Shared_Targets_Run {
			Shared_Targets_Run_Own(2),
			Shared_Targets_Run_Shared(0),
			Shared_Targets_Run_Own(1),
			Shared_Targets_Run_Shared(1),
			Shared_Targets_Run_Own(0),
		},
	)
	expect_slice(t, writers(&shared_targets, 1), []int{1})
}

@(test)
render__shared_targets__tests__the_layers_routed_into_a_target_draw_in_one_pass_in_their_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw_context := context_()
	defer draw_context_destroy(&draw_context)
	shared_targets := targets(&draw_context, {"a"})
	defer shared_targets_destroy(&shared_targets)
	for index in 0 ..< 5 {
		testing.expect(t, layer(&shared_targets, index, {}, 0))
	}
	testing.expect(t, layer(&shared_targets, 5, {"a"}, nil))
	shared_targets_finish_frame(&shared_targets)
	expect_slice(t, shared(shared_targets.order[:]), []int{0})
	expect_slice(t, writers(&shared_targets, 0), []int{0, 1, 2, 3, 4})
}

@(test)
render__shared_targets__tests__a_route_that_would_make_a_target_read_what_it_draws_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw_context := context_()
	defer draw_context_destroy(&draw_context)
	shared_targets := targets(&draw_context, {"a", "b"})
	defer shared_targets_destroy(&shared_targets)
	testing.expect(t, !layer(&shared_targets, 0, {"a"}, 0), "a layer that reads its own target")
	testing.expect(t, layer(&shared_targets, 1, {"a"}, 1))
	testing.expect(t, !layer(&shared_targets, 2, {"b"}, 0), "a layer that draws `a` from `b`, which is drawn from `a`")
	shared_targets_finish_frame(&shared_targets)
	expect_slice(t, shared(shared_targets.order[:]), []int{0, 1})
	testing.expect_value(t, len(writers(&shared_targets, 0)), 0)
}

@(test)
render__shared_targets__tests__a_frame_without_routes_or_reads_orders_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw_context := context_()
	defer draw_context_destroy(&draw_context)
	shared_targets := targets(&draw_context, {"a"})
	defer shared_targets_destroy(&shared_targets)
	testing.expect(t, layer(&shared_targets, 0, {}, nil))
	testing.expect(t, layer(&shared_targets, 1, {"elsewhere"}, nil))
	shared_targets_finish_frame(&shared_targets)
	expect_slice(t, shared_targets.order[:], []Shared_Targets_Run{})
}

@(test)
render__shared_targets__tests__a_layer_warns_once_while_consecutive_frames_draw_it_otherwise :: proc(t: ^testing.T) {
	testkit.begin(t)
	warnings := warnings_default()
	defer warnings_destroy(&warnings)
	testing.expect(t, warnings_warn(&warnings, "a", .Undeclared, "t"))
	testing.expect(t, !warnings_warn(&warnings, "a", .Undeclared, "t"))
	testing.expect(t, warnings_warn(&warnings, "a", .Cycle, "t"), "another warning of the layer")
	for _ in 0 ..< 3 {
		warnings_end_frame(&warnings)
		testing.expect(t, !warnings_warn(&warnings, "a", .Undeclared, "t"))
	}
	// A frame that draws the layer as routed ends the streak.
	warnings_end_frame(&warnings)
	warnings_end_frame(&warnings)
	testing.expect(t, warnings_warn(&warnings, "a", .Undeclared, "t"))
}

@(test)
render__shared_targets__tests__target_max_scale_clamps_to_pixel_ratio_and_none_uses_device :: proc(t: ^testing.T) {
	testkit.begin(t)
	phone := mln_gfx.Size{1170, 2532}
	testing.expect_value(t, resolve_target_size(phone, 3.0, nil), {1170, 2532})
	testing.expect_value(t, resolve_target_size(phone, 3.0, 1.0), {390, 844})
	testing.expect_value(t, resolve_target_size(phone, 3.0, 0.5), {195, 422})
	testing.expect_value(t, resolve_target_size(phone, 3.0, 4.0), {1170, 2532})
	lo_dpi := mln_gfx.Size{512, 256}
	testing.expect_value(t, resolve_target_size(lo_dpi, 1.0, 2.0), {512, 256})
	testing.expect_value(t, resolve_target_size(lo_dpi, 1.0, 0.5), {256, 128})
}

// Expects a target `name` of `size` and `kind`.
expect_info :: proc(
	t: ^testing.T,
	shared_targets: ^Shared_Targets,
	name: string,
	size: mln_gfx.Size,
	kind: mln_gfx.Texture_Channel_Data_Type,
	loc := #caller_location,
) {
	got_size, got_kind, ok := shared_targets_info(shared_targets, name)
	testing.expect(t, ok, loc = loc)
	testing.expect_value(t, got_size, size, loc = loc)
	testing.expect_value(t, got_kind, kind, loc = loc)
}

@(test)
render__shared_targets__tests__mixed_scale_targets_cache_depth_stencils_per_size_and_prune_stale_sizes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	draw_context := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&draw_context)
	shared_targets := shared_targets_default()
	defer shared_targets_destroy(&shared_targets)
	routing := Routing {
		targets = slice.clone_to_dynamic(
			[]Routing_Target {
				{support.shared_string_create("half"), .Unsigned_Byte, 0.5},
				{support.shared_string_create("logical"), .Half_Float, 1.0},
				{support.shared_string_create("device"), .Unsigned_Byte, nil},
			},
		),
	}
	defer routing_destroy(&routing)
	res := Resources {
		gpu      = &gpu.gpu,
		context_ = &draw_context,
	}
	shared_targets_begin_frame(&shared_targets, &res, &routing, {600, 300}, 3.0)
	expect_info(t, &shared_targets, "half", {100, 50}, .Unsigned_Byte)
	expect_info(t, &shared_targets, "logical", {200, 100}, .Half_Float)
	expect_info(t, &shared_targets, "device", {600, 300}, .Unsigned_Byte)
	for i in 0 ..< 3 {
		pass, err := shared_targets_pass(&shared_targets, &gpu.gpu, &draw_context, i)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect_value(t, pass.size, shared_targets_size(&shared_targets, i))
	}
	testing.expect_value(t, len(shared_targets.depth_stencils), 3)
	// Reusing a size doesn't allocate another depth-stencil.
	_, err := shared_targets_pass(&shared_targets, &gpu.gpu, &draw_context, 0)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(shared_targets.depth_stencils), 3)
	// Dropping targets prunes unused depth-stencil sizes.
	smaller := Routing {
		targets = slice.clone_to_dynamic(
			[]Routing_Target{{support.shared_string_create("logical"), .Half_Float, 1.0}},
		),
	}
	defer routing_destroy(&smaller)
	res = Resources {
		gpu      = &gpu.gpu,
		context_ = &draw_context,
	}
	shared_targets_begin_frame(&shared_targets, &res, &smaller, {600, 300}, 3.0)
	testing.expect_value(t, len(shared_targets.depth_stencils), 1)
	testing.expect_value(t, shared_targets.depth_stencils[0].size, {200, 100})
}

@(test)
render__shared_targets__tests__scaled_target_layer_composites_match_target_size_and_stay_isolated_per_target :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	draw_context := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&draw_context)
	shared_targets := shared_targets_default()
	defer shared_targets_destroy(&shared_targets)
	routing := Routing {
		targets = slice.clone_to_dynamic(
			[]Routing_Target {
				{support.shared_string_create("half_a"), .Unsigned_Byte, 0.5},
				{support.shared_string_create("half_b"), .Unsigned_Byte, 0.5},
				{support.shared_string_create("logical"), .Unsigned_Byte, 1.0},
			},
		),
	}
	defer routing_destroy(&routing)
	res := Resources {
		gpu      = &gpu.gpu,
		context_ = &draw_context,
	}
	shared_targets_begin_frame(&shared_targets, &res, &routing, {600, 300}, 3.0)
	for opacity, i in ([?]f32{0.25, 0.75, 0.5}) {
		group := simple_identity_make()
		composite, composites := composite_of(opacity, .Normal).?
		testing.expect(t, composites)
		pass, err := shared_targets_pass(&shared_targets, &gpu.gpu, &draw_context, i)
		testing.expectf(t, err == nil, "%v", err)
		layer_composite := shared_targets_layer_composite(&shared_targets, i)
		layer_composite_update(
			layer_composite,
			&gpu.gpu,
			&draw_context,
			{size = pass.size, sample_count = 1},
			{{group, composite}},
		)
		composite_pass, ok := layer_composite_pass(layer_composite, group, &pass)
		testing.expect(t, ok)
		testing.expect_value(t, composite_pass.size, pass.size)
	}
	// Targets of one size composite with uniforms of their own.
	a, has_a := shared_targets.targets[0].layer_composite.?
	b, has_b := shared_targets.targets[1].layer_composite.?
	testing.expect(t, has_a && has_b && raw_data(a.bytes) != raw_data(b.bytes))

	// A target keeps its composite until its size is the frame's.
	smaller := Routing {
		targets = slice.clone_to_dynamic(
			[]Routing_Target{{support.shared_string_create("logical"), .Unsigned_Byte, 1.0}},
		),
	}
	defer routing_destroy(&smaller)
	shared_targets_begin_frame(&shared_targets, &res, &smaller, {600, 300}, 3.0)
	testing.expect_value(t, len(shared_targets.targets), 1)
	testing.expect(t, shared_targets.targets[0].layer_composite != nil)
	shared_targets_begin_frame(&shared_targets, &res, &smaller, {200, 100}, 1.0)
	testing.expect(t, shared_targets.targets[0].layer_composite == nil)
}

@(test)
port__render__shared_targets__caps_round_and_fall_back_to_the_device :: proc(t: ^testing.T) {
	testkit.begin(t)
	odd := mln_gfx.Size{5, 3}
	infinity := math.inf_f32(1)
	for cap_ in ([?]f32{0.0, -1.0, math.nan_f32(), infinity}) {
		testing.expect_value(t, resolve_target_size(odd, 1.0, cap_), odd)
	}
	// 2.5 and 1.5 round away from zero.
	testing.expect_value(t, resolve_target_size(odd, 1.0, 0.5), {3, 2})
	// A ratio that isn't one counts as 1.
	for ratio in ([?]f32{0.0, -2.0, math.nan_f32(), infinity}) {
		testing.expect_value(t, resolve_target_size(odd, ratio, 0.5), {3, 2})
		testing.expect_value(t, resolve_target_size(odd, ratio, 1.0), odd)
	}
	testing.expect_value(t, resolve_target_size(odd, 1.0, 0.0625), {1, 1})
	testing.expect_value(t, resolve_target_size({}, 1.0, nil), {1, 1})
}

// A routing of `declared`, in order. Free it with `routing_destroy`.
@(require_results)
routing_to :: proc(declared: ..Target_Declared) -> Routing {
	routing := Routing {
		targets = make([dynamic]Routing_Target),
		routes  = make([dynamic]Routing_Route),
	}
	for target in declared {
		append(
			&routing.targets,
			Routing_Target{support.shared_string_create(target.name), target.kind, target.max_scale},
		)
	}
	return routing
}

Target_Declared :: struct {
	name:      string,
	kind:      mln_gfx.Texture_Channel_Data_Type,
	max_scale: Maybe(f32),
}

@(test)
port__render__shared_targets__a_target_keeps_its_texture_while_its_name_and_channels_stay :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	draw_context := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&draw_context)
	shared_targets := shared_targets_default()
	defer shared_targets_destroy(&shared_targets)
	begin :: proc(self: ^Shared_Targets, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, routing: Routing) {
		routing := routing
		defer routing_destroy(&routing)
		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		shared_targets_begin_frame(self, &res, &routing, {600, 300}, 1.0)
	}
	texture :: proc(self: ^Shared_Targets, index: int) -> Texture {
		return store_shared_clone(&self.targets[index].target.texture)
	}

	begin(&shared_targets, &gpu.gpu, &draw_context, routing_to({"a", .Unsigned_Byte, nil}, {"b", .Unsigned_Byte, nil}))
	testing.expect(t, shared_targets.active)
	a, b := texture(&shared_targets, 0), texture(&shared_targets, 1)
	defer store_shared_destroy(&a)
	defer store_shared_destroy(&b)
	_, err := shared_targets_pass(&shared_targets, &gpu.gpu, &draw_context, 0)
	testing.expectf(t, err == nil, "%v", err)

	// Another order and another scale, with a target between them.
	begin(
		&shared_targets,
		&gpu.gpu,
		&draw_context,
		routing_to({"b", .Unsigned_Byte, nil}, {"c", .Unsigned_Byte, nil}, {"a", .Unsigned_Byte, 0.5}),
	)
	testing.expect_value(t, len(shared_targets.targets), 3)
	testing.expect(t, store_shared_equal(&shared_targets.targets[0].target.texture, &b))
	testing.expect(t, store_shared_equal(&shared_targets.targets[2].target.texture, &a))
	expect_info(t, &shared_targets, "a", {300, 150}, .Unsigned_Byte)
	pass, pass_err := shared_targets_pass(&shared_targets, &gpu.gpu, &draw_context, 2)
	testing.expectf(t, pass_err == nil, "%v", pass_err)
	testing.expect_value(t, pass.size, {300, 150})

	// Another scale alone, of the same texture.
	begin(
		&shared_targets,
		&gpu.gpu,
		&draw_context,
		routing_to({"b", .Unsigned_Byte, nil}, {"c", .Unsigned_Byte, nil}, {"a", .Unsigned_Byte, nil}),
	)
	testing.expect(t, store_shared_equal(&shared_targets.targets[2].target.texture, &a))
	expect_info(t, &shared_targets, "a", {600, 300}, .Unsigned_Byte)

	// Other channels need another texture.
	begin(
		&shared_targets,
		&gpu.gpu,
		&draw_context,
		routing_to({"b", .Half_Float, nil}, {"c", .Unsigned_Byte, nil}, {"a", .Unsigned_Byte, nil}),
	)
	testing.expect(t, !store_shared_equal(&shared_targets.targets[0].target.texture, &b))
	testing.expect(t, store_shared_equal(&shared_targets.targets[2].target.texture, &a))
	expect_info(t, &shared_targets, "b", {600, 300}, .Half_Float)

	begin(&shared_targets, &gpu.gpu, &draw_context, Routing{})
	testing.expect(t, !shared_targets.active)
	testing.expect_value(t, len(shared_targets.targets), 0)
	_, _, known := shared_targets_info(&shared_targets, "a")
	testing.expect(t, !known)
}

// A layer that answers only what a route asks of one.
Routed_Layer :: struct {
	render_layer:   Render_Layer,
	routes:         bool,
	reads_backdrop: bool,
}

@(rodata)
routed_layer_vtable := Render_Layer_VTable {
	id = proc(self: ^Render_Layer) -> string {return "l"},
	routes = proc(self: ^Render_Layer) -> bool {return container_of(self, Routed_Layer, "render_layer").routes},
	reads_backdrop = proc(self: ^Render_Layer) -> bool {
		return container_of(self, Routed_Layer, "render_layer").reads_backdrop
	},
}

@(test)
port__render__shared_targets__a_route_that_does_not_fit_warns_and_draws_on_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		index:          int,
		routes:         bool,
		reads_backdrop: bool,
		route:          Maybe(int),
		warning:        string,
	}
	cases := [?]Case {
		{0, true, false, 1, ""},
		{1, true, false, nil, ""},
		{2, false, true, nil, "Layer draws on the map: its shared target isn't declared layer_id=l shared_target=z"},
		{0, false, true, nil, "Layer draws on the map: its type draws on the map alone layer_id=l"},
		{
			0,
			true,
			true,
			nil,
			"Layer draws on the map: its blend reads what is behind it, which needs the map layer_id=l",
		},
	}
	for c in cases {
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		routing := routing_to({"a", .Unsigned_Byte, nil}, {"b", .Unsigned_Byte, nil})
		defer routing_destroy(&routing)
		append(
			&routing.routes,
			Routing_Route{0, {value = 1}},
			Routing_Route{2, {err = support.shared_string_create("z")}},
		)
		testing.expect(t, routing_routes(&routing, 0) && !routing_routes(&routing, 1) && routing_routes(&routing, 2))
		shared_targets := shared_targets_default()
		defer shared_targets_destroy(&shared_targets)
		layer_ := Routed_Layer {
			render_layer = {vtable = &routed_layer_vtable},
			routes = c.routes,
			reads_backdrop = c.reads_backdrop,
		}
		route := shared_targets_route(&shared_targets, &routing, c.index, &layer_.render_layer)
		testing.expectf(t, route == c.route, "%v, not %v", route, c.route)
		if c.warning != "" {
			testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_RENDER, c.warning), 1)
		}
		testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
	}
}

@(test)
port__render__shared_targets__a_target_is_read_once_and_free_layers_draw_in_their_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw_context := context_()
	defer draw_context_destroy(&draw_context)
	shared_targets := targets(&draw_context, {"a"})
	defer shared_targets_destroy(&shared_targets)
	testing.expect(t, layer(&shared_targets, 3, {}, 0))
	testing.expect(t, layer(&shared_targets, 5, {}, 0))
	testing.expect(t, layer(&shared_targets, 7, {"a", "a"}, nil))
	testing.expect(t, layer(&shared_targets, 9, {}, nil))
	testing.expectf(t, slice.equal(shared_targets.reads[:], [][2]int{{0, 2}}), "%v", shared_targets.reads)
	shared_targets_finish_frame(&shared_targets)
	expect_slice(
		t,
		shared_targets.order[:],
		[]Shared_Targets_Run {
			Shared_Targets_Run_Own(3),
			Shared_Targets_Run_Own(5),
			Shared_Targets_Run_Own(9),
			Shared_Targets_Run_Shared(0),
			Shared_Targets_Run_Own(7),
		},
	)
	it := shared_targets_writers(&shared_targets, 0)
	last, _ := shared_targets_writers_next_back(&it)
	first, _ := shared_targets_writers_next_back(&it)
	_, more := shared_targets_writers_next_back(&it)
	testing.expect_value(t, [2]int{last, first}, [2]int{5, 3})
	testing.expect(t, !more)
}

@(test)
port__render__shared_targets__a_routing_is_what_the_style_declares :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder()
	registry_builder_enable_experimental_style(&builder)
	registry_ := registry_builder_build(builder)
	defer support.arc_release(registry_)
	// The last target isn't declared, and the third layer has no render layer.
	style, err := mln_style.style_from_json(
		registry_.style,
		`{"version": 8, "org.maplibre.mlnrs:targets": [{"id": "fine", "precision": "high", "max-scale": 0.5}, {"id": "coarse"}], "sources": {}, "layers": [
			{"id": "a", "type": "background", "org.maplibre.mlnrs:destination-target": "coarse"},
			{"id": "b", "type": "background"},
			{"id": "c", "type": "background", "org.maplibre.mlnrs:destination-target": "fine"},
			{"id": "d", "type": "background", "org.maplibre.mlnrs:destination-target": "none"}
		]}`,
	)
	testing.expectf(t, err == nil, "the style: %v", err)
	defer mln_style.style_destroy(&style)
	routing := routing_of(
		&style,
		proc(style_index: int, indexes: [4]Maybe(int)) -> (index: int, ok: bool) {return indexes[style_index].?},
		[4]Maybe(int){0, 1, nil, 2},
	)
	defer routing_destroy(&routing)
	if !testing.expect_value(t, len(routing.targets), 2) || !testing.expect_value(t, len(routing.routes), 2) {
		return
	}
	fine, coarse := routing.targets[0], routing.targets[1]
	testing.expect(t, fine.name.text == "fine" && fine.channel_type == .Half_Float && fine.cap == 0.5)
	testing.expect(t, coarse.name.text == "coarse" && coarse.channel_type == .Unsigned_Byte && coarse.cap == nil)
	a, d := routing.routes[0], routing.routes[1]
	testing.expect(t, a.layer_index == 0 && a.result.err == nil && a.result.value == 1)
	testing.expect(t, d.layer_index == 2 && d.result.err != nil && d.result.err.text == "none")

	none: Routing
	testing.expect(t, routing_is_empty(&none) && !routing_is_empty(&routing))
	routes_alone := routing_to()
	defer routing_destroy(&routes_alone)
	append(&routes_alone.routes, Routing_Route{0, {err = support.shared_string_create("none")}})
	testing.expect(t, !routing_is_empty(&routes_alone))
}

// The tests from here on are of the orchestrator: what an update makes of the
// changes since the last one, and what it asks of its layers, sources and
// stores.

// A render layer that answers as a test says and records what the orchestrator
// asks of it. What it has in common with every layer, its style and its evaluated
// values, are those of `inner`, a layer of the registry. The orchestrator that
// holds it frees it.
Probe_Layer :: struct {
	render_layer:   Render_Layer,
	inner:          ^Render_Layer, // Owned.
	has_transition: bool,
	has_crossfade:  bool,
	uses_crossfade: bool,
	unroutable:     bool,
	order:          Tile_Order,
	unsettled:      bool, // Whether its paint resources still load.
	next:           ^Erased_Evaluated_Layer, // Strong. What an evaluation puts in place, unless nil.
	evaluations:    int,
	layer_changed:  bool, // What the last evaluation said of the layer.
	transitions:    [dynamic]Probe_Transition, // Owned.
	wraps:          [dynamic]i16, // Owned.
	routes:         [dynamic]Maybe(int), // Owned.
	retries:        [dynamic]bool, // Owned.
}

// What a transition of a probe was given: whether its parameters carry a change
// of the global state, and whether that is all that changed.
Probe_Transition :: struct {
	state_change: bool,
	state_only:   bool,
}

probe_of :: proc(layer: ^Render_Layer) -> ^Probe_Layer {
	return container_of(layer, Probe_Layer, "render_layer")
}

@(rodata)
probe_layer_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {return render_layer_base(probe_of(self).inner)},
	renders_source = proc(self: ^Render_Layer) -> bool {return true},
	tile_order = proc(self: ^Render_Layer) -> Tile_Order {return probe_of(self).order},
	geometry = proc(self: ^Render_Layer) -> Scene_Geometry {return .Planar},
	transition = proc(self: ^Render_Layer, parameters: ^mln_style.Transition_Parameters) {
		change, ok := parameters.global_state_change.?
		append(&probe_of(self).transitions, Probe_Transition{ok, ok && change.state_only})
	},
	evaluate = proc(self: ^Render_Layer, parameters: ^mln_style.Property_Evaluation_Parameters) {
		probe := probe_of(self)
		probe.evaluations += 1
		probe.layer_changed = parameters.layer_changed
		if probe.next != nil {
			base := render_layer_base(self)
			erased_evaluated_layer_release(base.evaluated_properties)
			base.evaluated_properties = erased_evaluated_layer_retain(probe.next)
		}
	},
	has_transition = proc(self: ^Render_Layer) -> bool {return probe_of(self).has_transition},
	has_crossfade = proc(self: ^Render_Layer) -> bool {return probe_of(self).has_crossfade},
	uses_crossfade = proc(self: ^Render_Layer) -> bool {return probe_of(self).uses_crossfade},
	update = proc(self: ^Render_Layer, parameters: ^Layer_Update_Parameters) {
		append(parameters.found, Found_Tile{})
	},
	routes = proc(self: ^Render_Layer) -> bool {return !probe_of(self).unroutable},
	set_route = proc(self: ^Render_Layer, route: Maybe(int)) {append(&probe_of(self).routes, route)},
	mark_changed = proc(self: ^Render_Layer, changed: ^Changed_Buckets) {},
	handle_wrap_jump = proc(self: ^Render_Layer, wrap_delta: i16) {append(&probe_of(self).wraps, wrap_delta)},
	set_renderable = proc(self: ^Render_Layer, renderable: bool) {
		render_layer_base(self).is_renderable = renderable
	},
	update_paint_resources = proc(
		self: ^Render_Layer,
		drawn, retry_failed: bool,
		hold: support.Closure(
			proc(env: rawptr, layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref) -> Held_Resources,
		),
	) -> bool {
		probe := probe_of(self)
		append(&probe.retries, retry_failed)
		return !probe.unsettled
	},
	destroy = proc(self: ^Render_Layer) {
		probe := probe_of(self)
		render_layer_destroy(probe.inner)
		erased_evaluated_layer_release(probe.next)
		delete(probe.transitions)
		delete(probe.wraps)
		delete(probe.routes)
		delete(probe.retries)
		free(probe)
	},
}

// A probe that draws nothing of its source.
@(rodata)
sourceless_layer_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {return render_layer_base(probe_of(self).inner)},
	renders_source = proc(self: ^Render_Layer) -> bool {return false},
	destroy = proc(self: ^Render_Layer) {
		render_layer_destroy(probe_of(self).inner)
		free(probe_of(self))
	},
}

// A probe around `inner`, which it takes.
@(require_results)
probe_around :: proc(inner: ^Render_Layer) -> ^Probe_Layer {
	return new_clone(
		Probe_Layer {
			render_layer = {vtable = &probe_layer_vtable},
			inner = inner,
			transitions = make([dynamic]Probe_Transition),
			wraps = make([dynamic]i16),
			routes = make([dynamic]Maybe(int)),
			retries = make([dynamic]bool),
		},
	)
}

// The first layer of the style `json_`, evaluated at zoom 0, behind a probe that
// asks for nothing.
@(require_results)
probe_layer :: proc(json_: string) -> ^Probe_Layer {
	style := styled(json_)
	defer support.arc_release(style)
	first := mln_style.layer_list_first(style.style.layers)
	probe := probe_around(render_layer(first.style))
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(probe.inner, &parameters)
	return probe
}

BACKGROUND :: `{"version": 8, "sources": {}, "layers": [{"id": "ground", "type": "background", "paint": {"background-color": "red"}}]}`
EMPTY :: `{"version": 8, "sources": {}, "layers": []}`

// The version of a style that `json_` describes, with every root property it has.
@(require_results)
styled :: proc(json_: string) -> ^mln_style.Shared_Style {
	registry_ := registry()
	defer support.arc_release(registry_)
	style, err := mln_style.style_from_json(registry_.style, json_)
	fmt.assertf(err == nil, "the style: %v", err)
	return mln_style.shared_style_create(style)
}

// `style` with `edit` made, another version of it.
@(require_results)
with_edit :: proc(style: ^mln_style.Shared_Style, edit: mln_style.Edit) -> ^mln_style.Shared_Style {
	edited := mln_style.style_clone(&style.style)
	err := mln_style.style_apply(&edited, edit)
	fmt.assertf(err == nil, "the edit: %v", err)
	return mln_style.shared_style_create(edited)
}

// An orchestrator, with the camera of its updates. Free it with
// `updating_destroy`.
Updating :: struct {
	pool:         Pool, // Owned.
	orchestrator: Render_Orchestrator, // Owned.
	transform:    Transform, // Owned.
}

@(require_results)
updating_make :: proc() -> Updating {
	return updating_with_registry(registry())
}

// Takes ownership of `registry_`, a strong reference.
@(require_results)
updating_with_registry :: proc(registry_: ^Registry) -> Updating {
	pool_ := pool_local()
	orchestrator_ := render_orchestrator_make(
		true,
		8192,
		Local_Glyphs{},
		support.arc_create(glyph_cache_default(), glyph_cache_destroy),
		default_engine(),
		registry_,
		support.arc_closure_from_proc(proc(env: rawptr) {}),
		&pool_,
	)
	transform := transform_make(.None)
	err := transform_resize(&transform, {512, 512})
	fmt.assertf(err == nil, "resizes: %v", err)
	return Updating{pool = pool_, orchestrator = orchestrator_, transform = transform}
}

updating_destroy :: proc(self: ^Updating) {
	render_orchestrator_destroy(&self.orchestrator)
	transform_destroy(&self.transform)
	pool_destroy(&self.pool)
}

// An update that draws `style`, which it borrows, from the camera. A strong
// reference.
@(require_results)
updating_parameters :: proc(
	self: ^Updating,
	style: ^mln_style.Shared_Style,
	mode: Map_Mode = .Continuous,
	time_point: Maybe(time.Tick) = nil,
) -> ^Update_Parameters {
	parameters := update_parameters(support.arc_clone(style), view_clone(&self.transform.state.view), mode)
	parameters.time_point = time_point
	return support.arc_create(parameters, update_parameters_destroy)
}

// Updates to `parameters`, whose reference it takes, and returns whether it gave a
// frame.
updating_run :: proc(self: ^Updating, parameters: ^Update_Parameters) -> bool {
	defer support.arc_release(parameters)
	frame, ok := render_orchestrator_update(&self.orchestrator, parameters)
	render_frame_destroy(&frame)
	return ok
}

// The clock of an update that advances to `parameters`, whose reference it takes.
// Free it with `style_frame_clock_destroy`.
@(require_results)
updating_clock :: proc(self: ^Updating, parameters: ^Update_Parameters) -> Style_Frame_Clock {
	defer support.arc_release(parameters)
	return render_orchestrator_advance_clock(&self.orchestrator, parameters)
}

expect_names :: proc(
	t: ^testing.T,
	names: ^mln_style.Shared_Sorted_Set(string),
	expected: []string,
	loc := #caller_location,
) {
	if !testing.expect(t, names != nil, "the names", loc = loc) {
		return
	}
	got := mln_style.sorted_set_iter(&names.sorted_set)
	testing.expectf(t, slice.equal(got, expected), "%v, not %v", got, expected, loc = loc)
}

@(test)
port__render__orchestrator__invalidating_the_draws_forgets_the_last_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	base := self.draw_epochs.base
	self.draw_frame_state = Draw_Frame_State {
		view = view_clone(&updating.transform.state.view),
	}
	render_orchestrator_invalidate_layer_draws(self)
	testing.expect_value(t, self.draw_epochs.base, base + 1)
	testing.expect(t, self.draw_frame_state == nil)
}

@(test)
port__render__orchestrator__the_tile_cache_switch_reaches_the_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	testing.expect(t, self.tile_cache_enabled)
	render_orchestrator_set_tile_cache_enabled(self, false)
	testing.expect(t, !self.tile_cache_enabled)
	testing.expect(t, !self.tile_store.cache_enabled)
}

@(test)
port__render__orchestrator__changed_global_state_keys_are_those_whose_values_differ :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	first := styled(
		`{"version": 8, "state": {"same": {"default": 1}, "changed": {"default": 1}, "gone": {"default": 1}}, "sources": {}, "layers": []}`,
	)
	defer support.arc_release(first)
	second := styled(
		`{"version": 8, "state": {"same": {"default": 1}, "changed": {"default": 2}, "new": {"default": 1}}, "sources": {}, "layers": []}`,
	)
	defer support.arc_release(second)

	initial := updating_clock(&updating, updating_parameters(&updating, first))
	defer style_frame_clock_destroy(&initial)
	testing.expect(t, initial.global_state_changed)
	testing.expect(t, initial.changed_global_state_keys == nil, "nothing to compare with")
	testing.expect(t, initial.global_state_transition == nil)

	clock := updating_clock(&updating, updating_parameters(&updating, second))
	defer style_frame_clock_destroy(&clock)
	testing.expect(t, clock.global_state_changed)
	expect_names(t, clock.changed_global_state_keys, {"changed", "gone", "new"})
	testing.expect(t, clock.evaluation.global_state_changed)
	testing.expect(t, clock.evaluation.changed_global_state_keys == clock.changed_global_state_keys)
	testing.expect(t, clock.evaluation.global_state == second.style.global_state)
	testing.expect(t, clock.added_layer_transition.global_state_change == nil, "an added layer has shown nothing")
	change, changes := clock.transition.global_state_change.?
	testing.expect(t, changes && !change.state_only)
	testing.expect(t, change.prior_state == first.style.global_state)
	testing.expect(t, change.changed_keys == clock.changed_global_state_keys)
	state_transition, transitions := clock.global_state_transition.?
	testing.expect(t, transitions)
	state_change, _ := state_transition.global_state_change.?
	testing.expect(t, state_change.state_only)

	same := updating_clock(&updating, updating_parameters(&updating, second))
	defer style_frame_clock_destroy(&same)
	testing.expect(t, !same.global_state_changed)
	testing.expect(t, same.changed_global_state_keys == nil)
	testing.expect(t, same.transition.global_state_change == nil)
}

@(test)
port__render__orchestrator__changed_host_functions_are_those_with_another_epoch :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	style := styled(EMPTY)
	defer support.arc_release(style)
	epochs :: proc(parameters: ^Update_Parameters, all, f, g: u64) -> ^Update_Parameters {
		epochs := host_expression_epochs_default()
		epochs.all = all
		mln_style.sorted_map_insert(&epochs.by_name, strings.clone("f"), f)
		mln_style.sorted_map_insert(&epochs.by_name, strings.clone("g"), g)
		support.arc_release(parameters.host_expression_epochs)
		parameters.host_expression_epochs = support.arc_create(epochs, host_expression_epochs_destroy)
		return parameters
	}
	Case :: struct {
		all, f, g: u64,
		changed:   bool,
		names:     []string,
	}
	cases := [?]Case {
		{0, 1, 1, true, {"f", "g"}},
		{0, 1, 1, false, nil},
		{0, 2, 1, true, {"f"}},
		// Every function, named or not.
		{1, 2, 2, true, nil},
	}
	for c in cases {
		clock := updating_clock(&updating, epochs(updating_parameters(&updating, style), c.all, c.f, c.g))
		defer style_frame_clock_destroy(&clock)
		testing.expect_value(t, clock.host_changed, c.changed)
		testing.expect_value(t, clock.evaluation.host_changed, c.changed)
		testing.expect(t, clock.evaluation.invalidated_host_functions == clock.invalidated_host_functions)
		if c.names == nil {
			testing.expect(t, clock.invalidated_host_functions == nil)
		} else {
			expect_names(t, clock.invalidated_host_functions, c.names)
		}
	}
}

@(test)
port__render__orchestrator__a_clock_fades_as_the_map_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	plain := styled(EMPTY)
	defer support.arc_release(plain)
	easing, made := mln_style.cubic_bezier_interpolator_make_checked(0.1, 0.2, 0.3, 0.4)
	testing.expect(t, made)
	eased := with_edit(plain, mln_style.Host_Transition_Settings{easing = easing, placement_transitions = true})
	defer support.arc_release(eased)
	// Without a transition of its own.
	style := with_edit(eased, mln_style.Property_Transition{})
	defer support.arc_release(style)
	now := start_time()

	Case :: struct {
		mode:  Map_Mode,
		fades: bool,
		given: Maybe(time.Duration),
		fade:  time.Duration,
	}
	cases := [?]Case {
		{.Continuous, true, nil, mln_style.DEFAULT_TRANSITION_DURATION},
		{.Continuous, true, 70 * time.Millisecond, 70 * time.Millisecond},
		{.Continuous, false, 70 * time.Millisecond, 0},
		{.Static, true, 70 * time.Millisecond, 0},
	}
	for c in cases {
		parameters := updating_parameters(&updating, style, c.mode, now)
		parameters.fades = c.fades
		parameters.fade_duration = c.given
		clock := updating_clock(&updating, parameters)
		defer style_frame_clock_destroy(&clock)
		testing.expect_value(t, self.cross_fade_duration, c.fade)
		testing.expect_value(t, clock.evaluation.default_fade_duration, c.fade)
		testing.expect_value(t, clock.continuous, c.mode == .Continuous)
		// A still image doesn't transition.
		testing.expect_value(t, clock.added_layer_transition.easing != nil, c.mode == .Continuous)
		testing.expect_value(t, clock.transition.easing != nil, c.mode == .Continuous)
	}
}

@(test)
port__render__orchestrator__a_clock_follows_the_zoom_and_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	style := styled(EMPTY)
	defer support.arc_release(style)
	now := start_time()
	Step :: struct {
		mode:         Map_Mode,
		zoom, pitch:  f64,
		fades:        bool,
		zoom_changed: bool,
		camera_moved: bool,
		crossed_at:   Maybe(time.Tick),
	}
	steps := [?]Step {
		{.Continuous, 12.5, 0, true, true, true, nil},
		{.Continuous, 12.5, 0, true, false, false, nil},
		{.Continuous, 12.5, 10, true, false, true, nil},
		{.Continuous, 13.5, 10, true, true, true, now},
		// A zoom crossing while nothing fades shows as ended.
		{.Continuous, 14.5, 10, false, true, true, nil},
		{.Continuous, 15.5, 10, true, true, true, now},
		// Each still image starts its zoom history again.
		{.Static, 15.5, 10, true, true, false, nil},
		{.Static, 16.5, 10, true, true, true, nil},
	}
	for step, i in steps {
		transform_jump_to(&updating.transform, &Camera_Options{zoom = step.zoom, pitch = step.pitch})
		parameters := updating_parameters(&updating, style, step.mode, now)
		parameters.fades = step.fades
		clock := updating_clock(&updating, parameters)
		defer style_frame_clock_destroy(&clock)
		testing.expectf(t, clock.zoom_changed == step.zoom_changed, "step %d: the zoom", i)
		testing.expectf(t, clock.camera_changed == step.camera_moved, "step %d: the camera", i)
		testing.expect_value(t, clock.evaluation.zoom_changed, clock.zoom_changed)
		testing.expect_value(t, clock.evaluation.camera_changed, clock.camera_changed)
		testing.expect(t, clock.evaluation.camera != nil)
		testing.expect_value(t, clock.evaluation.z, step.zoom)
		testing.expectf(
			t,
			self.zoom_history.last_integer_zoom_time == step.crossed_at,
			"step %d: crossed at %v",
			i,
			self.zoom_history.last_integer_zoom_time,
		)
	}
}

// Updates the light and the sky to `parameters`, whose reference it takes.
light_and_sky :: proc(self: ^Updating, parameters: ^Update_Parameters) {
	defer support.arc_release(parameters)
	clock := render_orchestrator_advance_clock(&self.orchestrator, parameters)
	defer style_frame_clock_destroy(&clock)
	render_orchestrator_update_light_and_sky(&self.orchestrator, &parameters.style.style, &clock)
}

ZOOM_LIGHT :: `{"version": 8, "light": {"intensity": ["interpolate", ["linear"], ["zoom"], 0, 0, 10, 1]}, "sky": {"atmosphere-blend": ["interpolate", ["linear"], ["zoom"], 0, 0, 10, 1]}, "sources": {}, "layers": []}`

@(test)
port__render__orchestrator__the_light_and_the_sky_evaluate_when_what_they_read_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	style := styled(ZOOM_LIGHT)
	defer support.arc_release(style)
	testing.expect(t, self.render_sky == nil)
	light := self.draw_epochs.light
	sky_blend :: proc(self: ^Render_Orchestrator) -> f32 {
		render_sky, ok := &self.render_sky.?
		return render_sky.evaluated.atmosphere_blend.(f32) if ok else -1.0
	}

	transform_jump_to(&updating.transform, &Camera_Options{zoom = 5.0})
	light_and_sky(&updating, updating_parameters(&updating, style))
	testing.expect_value(t, self.render_light.evaluated.intensity.(f32), 0.5)
	testing.expect_value(t, sky_blend(self), 0.5)
	testing.expect_value(t, self.draw_epochs.light, light + 1)

	light_and_sky(&updating, updating_parameters(&updating, style))
	testing.expect_value(t, self.draw_epochs.light, light + 1)

	transform_jump_to(&updating.transform, &Camera_Options{zoom = 10.0})
	light_and_sky(&updating, updating_parameters(&updating, style))
	testing.expect_value(t, self.render_light.evaluated.intensity.(f32), 1.0)
	testing.expect_value(t, sky_blend(self), 1.0)
	testing.expect_value(t, self.draw_epochs.light, light + 2)

	bare := styled(EMPTY)
	defer support.arc_release(bare)
	light_and_sky(&updating, updating_parameters(&updating, bare))
	testing.expect(t, self.render_sky == nil, "the style has no sky")
	testing.expect_value(t, self.draw_epochs.light, light + 3)
}

@(test)
port__render__orchestrator__a_changed_light_or_sky_transitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	LIGHT :: `{"version": 8, "transition": {"duration": 1000}, "light": {"intensity": #}, "sources": {}, "layers": []}`
	SKY :: `{"version": 8, "transition": {"duration": 1000}, "sky": {"atmosphere-blend": #}, "sources": {}, "layers": []}`
	STATE_LIGHT :: `{"version": 8, "transition": {"duration": 1000}, "state": {"i": {"default": 0}}, "light": {"intensity": ["global-state", "i"]}, "sources": {}, "layers": []}`
	STATE_SKY :: `{"version": 8, "transition": {"duration": 1000}, "state": {"i": {"default": 0}}, "sky": {"atmosphere-blend": ["global-state", "i"]}, "sources": {}, "layers": []}`
	Case :: struct {
		before, after: string, // `after` is "" to set the state `i` to 1.
		light:         bool,
	}
	with :: proc(json_, value: string) -> string {
		text, _ := strings.replace(json_, "#", value, 1, context.temp_allocator)
		return text
	}
	cases := [?]Case {
		{with(LIGHT, "0"), with(LIGHT, "1"), true},
		{with(SKY, "0"), with(SKY, "1"), false},
		{STATE_LIGHT, "", true},
		{STATE_SKY, "", false},
	}
	for c, i in cases {
		updating := updating_make()
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		value :: proc(self: ^Render_Orchestrator, light: bool) -> f32 {
			if light {
				return self.render_light.evaluated.intensity.(f32)
			}
			return self.render_sky.(Render_Sky).evaluated.atmosphere_blend.(f32)
		}
		before := styled(c.before)
		defer support.arc_release(before)
		after :=
			styled(c.after) if c.after != "" else with_edit(before, mln_style.Edit_Set_Global_State{strings.clone("i"), f64(1.0)})
		defer support.arc_release(after)
		start := start_time()
		light_and_sky(&updating, updating_parameters(&updating, before, .Continuous, start))
		// The first values transition from the defaults, which end first.
		start = time.tick_add(start, 2 * time.Second)
		light_and_sky(&updating, updating_parameters(&updating, before, .Continuous, start))
		testing.expect_value(t, value(self, c.light), 0.0)
		testing.expectf(t, !render_orchestrator_has_transitions(self, start), "case %d: at rest", i)

		light_and_sky(&updating, updating_parameters(&updating, after, .Continuous, start))
		testing.expect_value(t, value(self, c.light), 0.0)
		testing.expectf(t, render_orchestrator_has_transitions(self, start), "case %d: transitions", i)
		half := time.tick_add(start, 500 * time.Millisecond)
		light_and_sky(&updating, updating_parameters(&updating, after, .Continuous, half))
		got := value(self, c.light)
		testing.expectf(t, got > 0.0 && got < 1.0, "case %d: halfway at %v", i, got)
		end := time.tick_add(start, time.Second)
		light_and_sky(&updating, updating_parameters(&updating, after, .Continuous, end))
		testing.expect_value(t, value(self, c.light), 1.0)
		testing.expectf(t, !render_orchestrator_has_transitions(self, end), "case %d: ended", i)
	}
}

// An image named `id` of 4 by 4 pixels. A strong reference.
@(require_results)
image :: proc(id: string) -> ^mln_style.Style_Image {
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
	image, err := mln_style.style_image_make(strings.clone(id), pixels, 1.0, false, {}, {}, nil, nil, nil)
	fmt.assertf(err == nil, "an image: %v", err)
	return support.arc_create(image, mln_style.style_image_destroy)
}

@(test)
port__render__orchestrator__an_image_diff_reaches_the_store :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	apply :: proc(self: ^Render_Orchestrator, old, new_: ^mln_style.Style, loaded: bool) {
		diff := mln_style.style_diff_between(old, new_)
		defer mln_style.style_diff_destroy(&diff)
		render_orchestrator_apply_image_diff(self, &diff.images, loaded)
	}
	empty := styled(EMPTY)
	defer support.arc_release(empty)
	kept := with_edit(empty, image("a"))
	defer support.arc_release(kept)
	first := with_edit(kept, image("b"))
	defer support.arc_release(first)
	images := &self.tile_store.ctx.images
	updates := images.update

	apply(self, nil, &first.style, false)
	testing.expect_value(t, images.update, updates + 1)
	testing.expect(t, !images.loaded)
	testing.expect(t, !render_orchestrator_is_loaded(self), "the sprite loads")
	expect_names(t, images.available_images, {"a", "b"})

	// Another version of `a`, without `b` and with `c`.
	changed := image("a")
	second := with_edit(kept, support.arc_clone(changed))
	defer support.arc_release(changed)
	defer support.arc_release(second)
	third := with_edit(second, image("c"))
	defer support.arc_release(third)
	apply(self, &first.style, &third.style, true)
	testing.expect_value(t, images.update, updates + 2)
	testing.expect(t, render_orchestrator_is_loaded(self))
	expect_names(t, images.available_images, {"a", "c"})
	testing.expect(t, image_store_image(images, "a") == changed)
}

// Applies what changed from `old` (nil: nothing yet) to `new_`.
apply_layers :: proc(self: ^Updating, old, new_: ^mln_style.Shared_Style) {
	clock := updating_clock(self, updating_parameters(self, new_))
	defer style_frame_clock_destroy(&clock)
	diff := mln_style.style_diff_between(&old.style if old != nil else nil, &new_.style)
	defer mln_style.style_diff_destroy(&diff)
	render_orchestrator_apply_layer_changes(&self.orchestrator, &diff.layers, new_.style.layers, &clock)
}

@(test)
port__render__orchestrator__leaving_the_layers_loses_the_shared_targets :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	draw_context := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&draw_context)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	append(&self.layers, &probe_layer(BACKGROUND).render_layer)
	append(&self.render_to_style, 1)
	append(&self.style_to_render, nil, 0)
	testing.expect_value(t, render_orchestrator_style_index_of(self, 0), 1)
	testing.expect_value(t, testkit.maybe(render_orchestrator_render_index_of(self, 0)), nil)
	testing.expect_value(t, testkit.maybe(render_orchestrator_render_index_of(self, 1)), 0)
	testing.expect_value(t, testkit.maybe(render_orchestrator_render_index_of(self, 2)), nil)
	size := mln_gfx.Size{4, 4}
	append(
		&self.shared.targets,
		Shared_Target_Entry {
			name = support.shared_string_create("a"),
			size = size,
			target = target_make(&draw_context, size, .Unsigned_Byte, mln_gfx.RGBA_TRANSPARENT),
		},
	)
	render_orchestrator_leave_layers(self)
	testing.expect_value(t, len(self.layers), 0)
	testing.expect_value(t, len(self.render_to_style), 0)
	testing.expect_value(t, len(self.style_to_render), 0)
	testing.expect_value(t, len(self.shared.targets), 0)
	testing.expect_value(t, testkit.maybe(render_orchestrator_render_index_of(self, 0)), nil)
}

@(test)
port__render__orchestrator__what_the_tiles_report_becomes_events :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	tile := data_tile_id_make(3, mln_style.canonical_tile_id_make(3, 1, 2))
	append(
		&self.tile_store.ctx.events,
		Store_Event_Action{op = .Requested_From_Network, tile = tile, source = strings.clone("s")},
		Store_Event_Error {
			source = strings.clone("s"),
			tile = tile,
			error = mln_style.error_clone(mln_style.error_not_found("gone")),
		},
		Store_Event_Changed{},
	)
	render_orchestrator_receive_tiles(self)
	events := take_all(&self.events)
	defer test_renderer_events_destroy(events)
	if !testing.expect_value(t, len(events), 4) {
		return
	}
	action, acts := events[0].(Renderer_Event_Tile_Action)
	testing.expect(t, acts && action.op == .Requested_From_Network && action.id == tile && action.source_id == "s")
	// The error goes first, so that the still image it fails isn't rendered again.
	error, fails := events[1].(Renderer_Event_Resource_Error)
	testing.expect(t, fails && error.message == "gone")
	for event in events[2:] {
		_, invalidates := event.(Renderer_Event_Invalidate)
		testing.expectf(t, invalidates, "%v", event)
	}
	testing.expect_value(
		t,
		log_capture_count(
			&logs,
			.Error,
			LOG_TARGET_STYLE,
			"Failed to load a tile tile=3/1/2=>3 source_id=s error=gone",
		),
		1,
	)
}

@(test)
port__render__orchestrator__reducing_the_memory_use_asks_for_the_removal_of_unused_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	images := &self.tile_store.ctx.images
	for id in ([?]string{"asked", "given"}) {
		image_store_add_image(images, image(id))
	}
	mln_style.sorted_set_insert(&images.requested, strings.clone("asked"))
	render_orchestrator_reduce_memory_use(self)
	events := take_all(&self.events)
	defer test_renderer_events_destroy(events)
	if !testing.expect_value(t, len(events), 2) {
		return
	}
	ids, removes := events[0].([dynamic]string)
	testing.expectf(t, removes && slice.equal(ids[:], []string{"asked"}), "%v", events[0])
	_, invalidates := events[1].(Renderer_Event_Invalidate)
	testing.expectf(t, invalidates, "%v", events[1])
	testing.expect_value(t, len(self.events), 0)
}

@(test)
port__render__orchestrator__layers_that_move_keep_their_render_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	first := styled(
		`{"version": 8, "sources": {}, "layers": [{"id": "a", "type": "background"}, {"id": "b", "type": "background"}, {"id": "c", "type": "background"}]}`,
	)
	defer support.arc_release(first)
	apply_layers(&updating, nil, first)
	testing.expect_value(t, len(self.layers), 3)
	a, b := self.layers[0], self.layers[1]

	// `c` goes, `d` comes and `a` moves to the top.
	removed := with_edit(first, mln_style.Edit_Remove_Layer(strings.clone("c")))
	defer support.arc_release(removed)
	moved := with_edit(removed, mln_style.Edit_Move_Layer{id = strings.clone("a"), before = nil})
	defer support.arc_release(moved)
	other := styled(`{"version": 8, "sources": {}, "layers": [{"id": "d", "type": "background"}]}`)
	defer support.arc_release(other)
	d := mln_style.layer_clone(mln_style.layer_list_first(other.style.layers))
	second := with_edit(moved, mln_style.Edit_Add_Layer{layer = d, before = strings.clone("b")})
	defer support.arc_release(second)
	apply_layers(&updating, first, second)
	if !testing.expect_value(t, len(self.layers), 3) {
		return
	}
	testing.expect_value(t, render_layer_id(self.layers[0]), "d")
	testing.expect(t, self.layers[1] == b, "`b` stays")
	testing.expect(t, self.layers[2] == a, "`a` moves")
	testing.expect_value(t, testkit.maybe(render_orchestrator_render_index_of(self, 2)), 2)
	testing.expect_value(t, testkit.maybe(render_orchestrator_render_index_of(self, 3)), nil)

	hidden := with_edit(second, mln_style.Edit_Set_Layer_Visibility{strings.clone("a"), .None})
	defer support.arc_release(hidden)
	apply_layers(&updating, second, hidden)
	testing.expect(t, self.layers[2] == a, "a restyled layer stays")
	testing.expect(t, mln_style.erased_layer_style_base(render_layer_base(a).style).visibility == .None)
}

// A clock at which nothing changed, at `now`. Free it with
// `style_frame_clock_destroy`.
@(require_results)
still_clock :: proc(now: Maybe(time.Tick)) -> Style_Frame_Clock {
	evaluation := mln_style.property_evaluation_parameters_with_zoom_history(mln_style.ZOOM_HISTORY_DEFAULT, now, 0)
	return Style_Frame_Clock{continuous = true, evaluation = evaluation}
}

@(test)
port__render__orchestrator__only_layers_that_may_have_changed_evaluate :: proc(t: ^testing.T) {
	testkit.begin(t)
	now := time.tick_add(start_time(), time.Second)
	Case :: struct {
		name:         string,
		clock:        proc(clock: ^Style_Frame_Clock),
		dependencies: mln_style.Dependencies,
		layer:        Probe_Layer,
		repaint:      Repaint,
		hidden:       bool,
		evaluates:    bool,
	}
	nothing :: proc(_: ^Style_Frame_Clock) {}
	zoomed :: proc(clock: ^Style_Frame_Clock) {clock.zoom_changed = true}
	moved :: proc(clock: ^Style_Frame_Clock) {clock.camera_changed = true}
	host :: proc(clock: ^Style_Frame_Clock) {clock.host_changed = true}
	state :: proc(clock: ^Style_Frame_Clock) {clock.global_state_changed = true}
	timeless :: proc(clock: ^Style_Frame_Clock) {clock.evaluation.now = nil}
	soon, due := Repaint_At(time.tick_add(now, 1)), Repaint_At(now)
	cases := [?]Case {
		{name = "at rest", clock = nothing},
		{name = "a zoom it doesn't read", clock = zoomed, dependencies = {.Camera}},
		{name = "a zoom it reads", clock = zoomed, dependencies = {.Zoom}, evaluates = true},
		{name = "a zoom it fades by", clock = zoomed, layer = {uses_crossfade = true}, evaluates = true},
		{name = "a camera it reads", clock = moved, dependencies = {.Camera}, evaluates = true},
		{name = "a camera it doesn't read", clock = moved, dependencies = {.Zoom}},
		{name = "a host it reads", clock = host, dependencies = {.Host}, evaluates = true},
		{name = "a host it doesn't read", clock = host, dependencies = {.Zoom}},
		{name = "a state it reads", clock = state, dependencies = {.Global_State}, evaluates = true},
		{name = "a state it doesn't read", clock = state, dependencies = {.Zoom}},
		{name = "a cross-fade", clock = nothing, layer = {has_crossfade = true}, evaluates = true},
		{name = "a transition", clock = nothing, layer = {has_transition = true}, evaluates = true},
		{name = "a repaint", clock = nothing, repaint = Repaint_Now{}, evaluates = true},
		{name = "a hidden layer's repaint", clock = nothing, repaint = Repaint_Now{}, hidden = true},
		{name = "a repaint that is due", clock = nothing, repaint = due, evaluates = true},
		{name = "a repaint to come", clock = nothing, repaint = soon},
		{name = "a repaint without a clock", clock = timeless, repaint = soon, evaluates = true},
	}
	visible := styled(BACKGROUND)
	defer support.arc_release(visible)
	for c in cases {
		updating := updating_make()
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		probe := probe_layer(
			`{"version": 8, "sources": {}, "layers": [{"id": "a", "type": "background", "layout": {"visibility": "none"}}]}` if c.hidden else BACKGROUND,
		)
		append(&self.layers, &probe.render_layer)
		probe.has_transition = c.layer.has_transition
		probe.has_crossfade = c.layer.has_crossfade
		probe.uses_crossfade = c.layer.uses_crossfade
		base := render_layer_base(&probe.render_layer)
		base.style_dependencies = c.dependencies
		base.evaluation.repaint = c.repaint
		clock := still_clock(now)
		defer style_frame_clock_destroy(&clock)
		c.clock(&clock)
		unchanged: mln_style.Layer_Changes
		mask := render_orchestrator_evaluate_layers(self, &unchanged, &clock)
		defer delete(mask, context.allocator)
		testing.expectf(t, probe.evaluations == (1 if c.evaluates else 0), "%s: %d", c.name, probe.evaluations)
		testing.expectf(t, !probe.layer_changed, "%s: the layer is as it was", c.name)
		testing.expectf(t, len(mask) == 0, "%s: its constants are the same", c.name)
	}
}

@(test)
port__render__orchestrator__a_layer_with_other_constants_marks_its_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	for _ in 0 ..< 3 {
		append(&self.layers, &probe_layer(BACKGROUND).render_layer)
	}
	// The second one's color becomes an expression of the feature state, which
	// isn't a constant as it was.
	circles := styled(
		`{"version": 8, "sources": {"s": {"type": "vector", "tiles": ["a"]}}, "layers": [{"id": "a", "type": "circle", "source": "s", "source-layer": "l", "paint": {"circle-radius": ["get", "r"]}}]}`,
	)
	defer support.arc_release(circles)
	next := render_layer(mln_style.layer_list_first(circles.style.layers).style)
	defer render_layer_destroy(next)
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(next, &parameters)
	probe_of(self.layers[1]).next = erased_evaluated_layer_retain(render_layer_base(next).evaluated_properties)

	clock := still_clock(nil)
	defer style_frame_clock_destroy(&clock)
	unchanged: mln_style.Layer_Changes
	rest := render_orchestrator_evaluate_layers(self, &unchanged, &clock)
	defer delete(rest, context.allocator)
	testing.expect_value(t, len(rest), 0)
	for layer in self.layers {
		probe_of(layer).has_crossfade = true
	}
	mask := render_orchestrator_evaluate_layers(self, &unchanged, &clock)
	defer delete(mask, context.allocator)
	testing.expectf(t, slice.equal(mask, []bool{false, true, false}), "%v", mask)
}

@(test)
port__render__orchestrator__a_changed_state_transitions_the_layers_that_read_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		dependencies:   mln_style.Dependencies,
		has_transition: bool,
		transitions:    []Probe_Transition,
	}
	cases := [?]Case {
		{{.Zoom}, false, nil},
		{{.Global_State}, false, {{true, true}}},
		// It may run from a value that read the state.
		{{.Zoom}, true, {{true, true}}},
	}
	before := styled(`{"version": 8, "state": {"i": {"default": 0}}, "sources": {}, "layers": []}`)
	defer support.arc_release(before)
	after := with_edit(before, mln_style.Edit_Set_Global_State{strings.clone("i"), f64(1.0)})
	defer support.arc_release(after)
	for c, i in cases {
		updating := updating_make()
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		probe := probe_layer(BACKGROUND)
		append(&self.layers, &probe.render_layer)
		render_layer_base(&probe.render_layer).style_dependencies = c.dependencies
		probe.has_transition = c.has_transition
		initial := updating_clock(&updating, updating_parameters(&updating, before))
		style_frame_clock_destroy(&initial)
		clock := updating_clock(&updating, updating_parameters(&updating, after))
		defer style_frame_clock_destroy(&clock)
		unchanged: mln_style.Layer_Changes
		mask := render_orchestrator_evaluate_layers(self, &unchanged, &clock)
		defer delete(mask, context.allocator)
		testing.expectf(
			t,
			slice.equal(probe.transitions[:], c.transitions),
			"case %d: %v, not %v",
			i,
			probe.transitions,
			c.transitions,
		)
	}
}

@(test)
port__render__orchestrator__content_below_the_ground_extends_the_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		evaluated, bounds, lowest: f32,
	}
	cases := [?]Case{{0, 0, 0}, {-50, 0, -50}, {0, -70, -70}, {-50, -70, -70}, {-50, -30, -50}, {20, 10, 0}}
	for c in cases {
		updating := updating_make()
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		probe := probe_layer(BACKGROUND)
		append(&self.layers, &probe.render_layer)
		base := render_layer_base(&probe.render_layer)
		base.evaluation.min_elevation = c.evaluated
		base.elevation_bounds[0] = c.bounds
		frame := render_frame_make(&updating.transform.state.view, false, nil)
		defer render_frame_destroy(&frame)
		// A layer that the frame doesn't draw counts for nothing.
		content, raised := render_orchestrator_content_elevation(self, &frame)
		testing.expect_value(t, content.min, 0.0)
		append(&frame.layers, 0)
		content, raised = render_orchestrator_content_elevation(self, &frame)
		testing.expect_value(t, content.min, c.lowest)
		testing.expect_value(t, raised, mln_style.Range(f32){})
		changed := changed_buckets_default()
		defer changed_buckets_destroy(&changed)
		render_orchestrator_update_render_tiles(self, &frame, &changed)
		testing.expect_value(t, view_params(&frame.transform.view).min_content_elevation, f64(c.lowest))
		testing.expect_value(t, view_params(&self.view).min_content_elevation, f64(c.lowest))
	}
}

@(test)
port__render__orchestrator__a_bottom_background_is_the_clear_color_where_nothing_shows_around_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		name:   string,
		change: proc(self: ^Updating, frame: ^Render_Frame),
		alpha:  f32, // The clear color's.
		color:  string, // The background's.
		clears: bool,
	}
	nothing :: proc(_: ^Updating, _: ^Render_Frame) {}
	cases := [?]Case {
		{"alone", nothing, 0.0, "red", true},
		{"solid over a clear color", nothing, 1.0, "red", true},
		{"translucent over nothing", nothing, 0.0, "rgba(255, 0, 0, 0.5)", true},
		{"translucent over a clear color", nothing, 1.0, "rgba(255, 0, 0, 0.5)", false},
		{"under a sky", proc(_: ^Updating, frame: ^Render_Frame) {frame.sky = Evaluated_Sky{}}, 0.0, "red", false},
		{"over terrain", proc(_: ^Updating, frame: ^Render_Frame) {frame.terrain = true}, 0.0, "red", false},
		{"routed", proc(self: ^Updating, _: ^Render_Frame) {
				append(&self.orchestrator.routing.routes, Routing_Route{0, {value = 0}})
			}, 0.0, "red", false},
		{"past the horizon", proc(self: ^Updating, _: ^Render_Frame) {
				limits := camera_limits_default()
				limits.max_pitch = 85.0
				err := transform_set_limits(&self.transform, limits)
				fmt.assertf(err == nil, "the limits: %v", err)
				transform_jump_to(&self.transform, &Camera_Options{pitch = 85.0})
			}, 0.0, "red", false},
		{"on the globe", proc(self: ^Updating, _: ^Render_Frame) {
				transform_set_projection(&self.transform, view_projection_vertical_perspective())
			}, 0.0, "red", false},
		{
			"not wanted",
			proc(self: ^Updating, _: ^Render_Frame) {self.orchestrator.background_layer_as_color = false},
			0.0,
			"red",
			false,
		},
	}
	for c in cases {
		updating := updating_make()
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		style := styled(
			fmt.tprintf(
				`{{"version": 8, "sources": {{}}, "layers": [{{"id": "a", "type": "background", "paint": {{"background-color": "%s"}}}}, {{"id": "b", "type": "background", "paint": {{"background-color": "blue"}}}}]}}`,
				c.color,
			),
		)
		defer support.arc_release(style)
		apply_layers(&updating, nil, style)
		render_orchestrator_rebuild_layer_maps(self)
		evaluation := mln_style.property_evaluation_parameters_make(0.0)
		defer mln_style.property_evaluation_parameters_destroy(&evaluation)
		for layer in self.layers {
			render_layer_evaluate(layer, &evaluation)
			// The tests' background says nothing of its color.
			render_layer_base(layer).evaluation.solid = mln_style.COLOR_WHITE
		}
		solid := mln_style.color_rgba(1.0, 0.0, 0.0, 0.5 if c.color != "red" else 1.0)
		render_layer_base(self.layers[0]).evaluation.solid = solid
		frame := render_frame_make(&updating.transform.state.view, false, nil)
		defer render_frame_destroy(&frame)
		clear_color := mln_style.color_rgba(0.0, 0.0, 0.0, c.alpha)
		frame.background_color = clear_color
		c.change(&updating, &frame)
		parameters := updating_parameters(&updating, style)
		defer support.arc_release(parameters)
		clock := still_clock(nil)
		defer style_frame_clock_destroy(&clock)
		unchanged: mln_style.Layer_Changes
		will_render := render_orchestrator_update_sources(
			self,
			parameters,
			style.style.layers,
			&unchanged,
			nil,
			&clock,
			&frame,
		)
		defer delete(will_render, context.allocator)
		// The layer above it draws, solid as it is.
		testing.expectf(t, slice.equal(will_render, []bool{!c.clears, true}), "%s: %v", c.name, will_render)
		testing.expectf(
			t,
			slice.equal(frame.layers[:], []u32{1} if c.clears else []u32{0, 1}),
			"%s: %v",
			c.name,
			frame.layers,
		)
		testing.expectf(
			t,
			frame.background_color == (solid if c.clears else clear_color),
			"%s: %v",
			c.name,
			frame.background_color,
		)
	}
}

@(test)
port__render__orchestrator__a_frame_repaints_when_its_first_visible_layer_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	now := start_time()
	early, late := Repaint_At(time.tick_add(now, 1000)), Repaint_At(time.tick_add(now, 2000))
	HIDDEN :: `{"version": 8, "sources": {}, "layers": [{"id": "a", "type": "background", "layout": {"visibility": "none"}}]}`
	Case :: struct {
		name:     string,
		repaints: [2]Repaint,
		layer:    Probe_Layer, // What the first layer says.
		mode:     Map_Mode,
		repaint:  Repaint,
	}
	idle := Repaint(Repaint_Idle{})
	cases := [?]Case {
		{name = "idle", repaints = {idle, idle}, repaint = idle},
		{name = "the earliest", repaints = {late, early}, repaint = early},
		{name = "now", repaints = {late, Repaint_Now{}}, repaint = Repaint_Now{}},
		{name = "a transition", repaints = {idle, late}, layer = {has_transition = true}, repaint = Repaint_Now{}},
		{name = "a still image", repaints = {early, Repaint_Now{}}, mode = .Static, repaint = idle},
	}
	style := styled(EMPTY)
	defer support.arc_release(style)
	for c in cases {
		updating := updating_make()
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		// What a hidden layer asked for doesn't count.
		hidden := probe_layer(HIDDEN)
		append(&self.layers, &hidden.render_layer)
		render_layer_base(&hidden.render_layer).evaluation.repaint = Repaint_Now{}
		soonest := probe_layer(HIDDEN)
		append(&self.layers, &soonest.render_layer)
		render_layer_base(&soonest.render_layer).evaluation.repaint = Repaint_At(now)
		for repaint, i in c.repaints {
			probe := probe_layer(BACKGROUND)
			append(&self.layers, &probe.render_layer)
			render_layer_base(&probe.render_layer).evaluation.repaint = repaint
			probe.has_transition = i == 0 && c.layer.has_transition
		}
		frame := render_frame_make(&updating.transform.state.view, false, now)
		defer render_frame_destroy(&frame)
		parameters := updating_parameters(&updating, style, c.mode, now)
		defer support.arc_release(parameters)
		placed := render_orchestrator_place(self, parameters, &frame)
		testing.expect_value(t, frame.placement_changed, placed)
		testing.expect_value(t, frame.symbol_fade_change, 1.0)
		testing.expectf(t, frame.repaint == c.repaint, "%s: %v, not %v", c.name, frame.repaint, c.repaint)
	}
}

@(test)
port__render__orchestrator__a_cross_fade_of_a_visible_layer_repaints :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	now := start_time()
	probe := probe_layer(BACKGROUND)
	append(&self.layers, &probe.render_layer)
	mln_style.zoom_history_update(&self.zoom_history, 1.5, now)
	mln_style.zoom_history_update(&self.zoom_history, 2.5, now)
	self.cross_fade_duration = time.Second
	half := time.tick_add(now, 500 * time.Millisecond)
	testing.expect(t, !render_orchestrator_has_transitions(self, half), "no layer cross-fades")
	probe.uses_crossfade = true
	testing.expect(t, render_orchestrator_has_transitions(self, half))
	testing.expect(t, !render_orchestrator_has_transitions(self, time.tick_add(now, time.Second)), "it ended")
}

// An origin that records which of its updates lay its tiles out again. Its tiles
// never load.
Recording :: struct {
	relayouts: ^[dynamic]bool, // Borrowed: valid while the origin lives.
}

@(rodata)
recording_type := Tile_Origin_Type(Recording, struct {}, struct {}) {
	kind = proc(self: ^Recording) -> Tile_Kind {return .Geometry},
	update = proc(self: ^Recording, update: ^Origin_Update) -> Maybe(Cover) {
		append(self.relayouts, update.parts.needs_relayout)
		return Cover {
			tile_size = mln_style.TILE_SIZE_I,
			zoom_range = mln_style.Range(u8){min = 0, max = 22},
			overscale = true,
		}
	},
	start = proc(self: ^Recording, cx: ^Load_Context) -> struct{} {return {}},
	receive = proc(self: ^Recording, tile: ^struct{}, reply: struct{}, cx: ^Load_Context) {},
}

// A function that depends on the host, whose value is 1.
Host_One :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: mln_style.Dynamic_Evaluator,
}

@(rodata)
host_one_vtable := mln_style.Dynamic_Evaluator_VTable {
	evaluate = proc(
		_: ^mln_style.Dynamic_Evaluator,
		_: []mln_style.Expr,
		_: ^mln_style.Evaluation_Context,
		_: runtime.Allocator,
	) -> (
		value: mln_style.Expression_Value,
		err: mln_style.Evaluation_Error,
	) {
		return 1.0, nil
	},
}

// The tests' registrations with the functions `f` and `g`, which depend on the
// host. A strong reference.
@(require_results)
host_registry :: proc() -> ^Registry {
	builder := registry_builder()
	functions := &builder.functions
	for name in ([?]string{"test:f", "test:g"}) {
		eval := support.arc_create(Host_One{})
		eval.dynamic_evaluator = {
			owner  = &eval.arc,
			vtable = &host_one_vtable,
		}
		allocator := functions.contents_allocator
		overloads := make([dynamic]mln_style.Dynamic_Overload, allocator)
		append(
			&overloads,
			mln_style.Dynamic_Overload {
				result = mln_style.Type_Number{},
				params = make([dynamic]mln_style.Type, allocator),
				dependencies = {.Host},
				eval = &eval.dynamic_evaluator,
			},
		)
		err := mln_style.functions_add_dynamic(functions, name, overloads)
		fmt.assertf(err == nil, "%s registers: %v", name, err)
	}
	return registry_builder_build(builder)
}

@(test)
port__render__orchestrator__a_source_lays_out_again_for_what_its_tiles_are_laid_out_with :: proc(t: ^testing.T) {
	testkit.begin(t)
	LINE :: `{"version": 8, "sources": {"s": {"type": "vector", "tiles": ["a"]}}, "layers": [{"id": "a", "type": "line", "source": "s", "source-layer": "l", "minzoom": 2, "layout": {"visibility": "VISIBILITY", "line-miter-limit": VALUE}}]}`
	names :: proc(names: ..string) -> ^mln_style.Shared_Sorted_Set(string) {
		set := mln_style.sorted_set_make(string, mln_style.value_object_destroy_key)
		for name in names {
			mln_style.sorted_set_insert(&set, strings.clone(name))
		}
		return support.arc_create(
			mln_style.Shared_Sorted_Set(string){sorted_set = set},
			mln_style.shared_sorted_set_destroy,
		)
	}
	Case :: struct {
		name:       string,
		value:      string, // The layer's miter limit.
		clock:      proc(clock: ^Style_Frame_Clock),
		mask:       bool, // Whether the layer's constants changed.
		change:     Maybe(mln_style.Layer_Change),
		sourceless: bool, // Whether the layer draws nothing of its source.
		visibility: string,
		zoom:       f64,
		relayouts:  bool,
		draws:      bool,
	}
	nothing :: proc(_: ^Style_Frame_Clock) {}
	STATE :: `["global-state", "i"]`
	HOST :: `["test:f"]`
	SHOWN :: "visible"
	state_all :: proc(clock: ^Style_Frame_Clock) {clock.global_state_changed = true}
	state_i :: proc(clock: ^Style_Frame_Clock) {
		clock.global_state_changed = true
		clock.changed_global_state_keys = names("h", "i")
	}
	state_j :: proc(clock: ^Style_Frame_Clock) {
		clock.global_state_changed = true
		clock.changed_global_state_keys = names("j")
	}
	host_all :: proc(clock: ^Style_Frame_Clock) {clock.host_changed = true}
	host_f :: proc(clock: ^Style_Frame_Clock) {
		clock.host_changed = true
		clock.invalidated_host_functions = names("test:f")
	}
	host_g :: proc(clock: ^Style_Frame_Clock) {
		clock.host_changed = true
		clock.invalidated_host_functions = names("test:g")
	}
	cases := [?]Case {
		{"nothing", "1", nothing, false, nil, false, SHOWN, 3, false, true},
		{"other constants", "1", nothing, true, nil, false, SHOWN, 3, true, true},
		{"a layer laid out otherwise", "1", nothing, false, .Relaid, false, SHOWN, 3, true, true},
		{"a restyled layer", "1", nothing, false, .Restyled, false, SHOWN, 3, false, true},
		{"a state it doesn't read", "1", state_all, false, nil, false, SHOWN, 3, false, true},
		{"any state", STATE, state_all, false, nil, false, SHOWN, 3, true, true},
		{"a state it reads", STATE, state_i, false, nil, false, SHOWN, 3, true, true},
		{"another state", STATE, state_j, false, nil, false, SHOWN, 3, false, true},
		{"a host it doesn't read", "1", host_all, false, nil, false, SHOWN, 3, false, true},
		{"any host function", HOST, host_all, false, nil, false, SHOWN, 3, true, true},
		{"a host function it calls", HOST, host_f, false, nil, false, SHOWN, 3, true, true},
		{"another host function", HOST, host_g, false, nil, false, SHOWN, 3, false, true},
		{"a layer that reads no source", "1", nothing, true, .Relaid, true, SHOWN, 3, false, false},
		{"a hidden layer", "1", nothing, true, nil, false, "none", 3, true, false},
		{"a layer of closer zooms", "1", nothing, false, nil, false, SHOWN, 1, false, false},
	}
	registry_ := host_registry()
	defer support.arc_release(registry_)
	for c in cases {
		updating := updating_make()
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		json_, _ := strings.replace(LINE, "VALUE", c.value, 1, context.temp_allocator)
		json_, _ = strings.replace(json_, "VISIBILITY", c.visibility, 1, context.temp_allocator)
		parsed, err := mln_style.style_from_json(registry_.style, json_)
		fmt.assertf(err == nil, "the style: %v", err)
		style := mln_style.shared_style_create(parsed)
		defer support.arc_release(style)
		apply_layers(&updating, nil, style)
		self.zoom_history.last_zoom = c.zoom
		if c.sourceless {
			self.layers[0] = &new_clone(Probe_Layer{render_layer = {vtable = &sourceless_layer_vtable}, inner = self.layers[0]}).render_layer
		}

		relayouts := make([dynamic]bool)
		defer delete(relayouts)
		self.sources_by_id = mln_style.sources_by_id(style.style.sources)
		key := tile_store_add_source(
			&self.tile_store,
			strings.clone("s"),
			erased_origin_create(Recording{&relayouts}, &recording_type),
		)
		append(
			&self.render_sources,
			Render_Source(
				Tile_Source {
					base = Render_Source_Base{style_source = mln_style.source_clone(&self.sources_by_id[0])},
					key = key,
					render_tiles = make([dynamic]Render_Tile),
					order_by_id = make([dynamic]int),
					order_by_y = make([dynamic]int),
				},
			),
		)
		render_orchestrator_rebuild_layer_maps(self)

		clock := still_clock(nil)
		defer style_frame_clock_destroy(&clock)
		c.clock(&clock)
		changes: mln_style.Layer_Changes
		defer mln_style.layer_changes_destroy(&changes)
		if c.change != nil {
			changes.by_new_index = slice.clone_to_dynamic([]Maybe(mln_style.Layer_Change){c.change})
		}
		frame := render_frame_make(&updating.transform.state.view, false, nil)
		defer render_frame_destroy(&frame)
		parameters := updating_parameters(&updating, style)
		defer support.arc_release(parameters)
		will_render := render_orchestrator_update_sources(
			self,
			parameters,
			style.style.layers,
			&changes,
			{true} if c.mask else nil,
			&clock,
			&frame,
		)
		defer delete(will_render, context.allocator)
		testing.expectf(t, slice.equal(relayouts[:], []bool{c.relayouts}), "%s: %v", c.name, relayouts)
		testing.expectf(t, slice.equal(will_render, []bool{c.draws}), "%s: %v", c.name, will_render)
		render_source := render_orchestrator_render_source(self, "s")
		testing.expectf(t, render_source_is_enabled(render_source) == c.draws, "%s: the source", c.name)
		shown := 0 if c.sourceless || c.visibility != SHOWN else 1
		testing.expectf(t, len(self.filtered_layers_by_source[0]) == shown, "%s: the source's layers", c.name)
	}
}

// The tests from here on run whole updates, which prepare the terrain.

@(test)
port__render__orchestrator__a_jump_across_the_antimeridian_moves_the_wraps_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	style := styled(EMPTY)
	defer support.arc_release(style)
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, style)))
	probe := probe_layer(BACKGROUND)
	append(&self.layers, &probe.render_layer)
	self.layer_maps_dirty = true
	for longitude in ([?]f64{100.0, 179.0, -179.0, -170.0, 179.0, 170.0}) {
		center, _ := mln_style.lat_lng_make(0.0, longitude)
		transform_jump_to(&updating.transform, &Camera_Options{center = center, zoom = 3.0})
		testing.expect(t, updating_run(&updating, updating_parameters(&updating, style)))
		testing.expect_value(t, len(self.found_tiles), 1)
	}
	testing.expectf(t, slice.equal(probe.wraps[:], []i16{-1, 1}), "%v", probe.wraps)
	testing.expect(t, render_layer_is_renderable(&probe.render_layer), "the frame draws the layer")
}

@(test)
port__render__orchestrator__a_new_still_image_retries_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	style := styled(EMPTY)
	defer support.arc_release(style)
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, style, .Static)))
	probe := probe_layer(BACKGROUND)
	append(&self.layers, &probe.render_layer)
	self.layer_maps_dirty = true
	Step :: struct {
		mode:       Map_Mode,
		image:      Still_Image_Id,
		unsettled:  bool,
		sprite:     bool,
		style:      bool,
		ground:     ^Elevation, // What the camera stands on.
		retries:    bool,
		draws:      bool,
		still_mode: bool,
	}
	ground: Elevation
	steps := [?]Step {
		{.Static, still(1), true, true, true, nil, true, false, true},
		{.Static, still(1), false, false, true, nil, false, false, true},
		{.Static, still(1), false, true, false, nil, false, false, true},
		// The terrain has no ground.
		{.Static, still(1), false, true, true, &ground, false, false, true},
		{.Static, still(1), false, true, true, nil, false, true, true},
		{.Static, still(2), false, true, true, nil, true, true, true},
		{.Static, 0, false, true, true, nil, false, true, false},
		// A continuous map draws what it has.
		{.Continuous, 0, true, false, false, nil, false, true, false},
	}
	for step, i in steps {
		probe.unsettled = step.unsettled
		parameters := updating_parameters(&updating, style, step.mode)
		parameters.still_image = step.image
		parameters.sprite_loaded = step.sprite
		parameters.style_loaded = step.style
		parameters.elevation = step.ground
		testing.expectf(t, updating_run(&updating, parameters) == step.draws, "step %d: whether it draws", i)
		testing.expectf(t, probe.retries[len(probe.retries) - 1] == step.retries, "step %d: whether it retries", i)
		active := self.tile_store.ctx.layer_resources.active_still != nil
		testing.expectf(t, active == step.still_mode, "step %d: the stores' mode", i)
	}
}

@(test)
port__render__orchestrator__a_style_without_routes_takes_its_layers_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	builder := registry_builder()
	registry_builder_enable_experimental_style(&builder)
	registry_ := registry_builder_build(builder)
	defer support.arc_release(registry_)
	versions: [2]^mln_style.Shared_Style
	for &version, i in versions {
		style, err := mln_style.style_from_json(registry_.style, ROUTED if i == 0 else EMPTY)
		fmt.assertf(err == nil, "the style: %v", err)
		version = mln_style.shared_style_create(style)
	}
	defer for version in versions {
		support.arc_release(version)
	}
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, versions[0])))
	testing.expect_value(t, len(self.routing.targets), 2)
	testing.expect(t, routing_routes(&self.routing, 0))

	// The same version routes as it did.
	kept := raw_data(self.routing.targets)
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, versions[0])))
	testing.expect(t, raw_data(self.routing.targets) == kept)

	render_orchestrator_leave_layers(self)
	next := with_edit(versions[1], image("a")) // Another version, whose layers are as they were.
	defer support.arc_release(next)
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, versions[1])))
	testing.expect(t, routing_is_empty(&self.routing))
	probe := probe_layer(BACKGROUND)
	append(&self.layers, &probe.render_layer)
	self.layer_maps_dirty = true
	images := self.draw_epochs.images
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, next)))
	testing.expect_value(t, self.draw_epochs.images, images + 1)
	testing.expectf(t, slice.equal(probe.routes[:], []Maybe(int){nil}), "%v", probe.routes)
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, next)))
	testing.expect_value(t, self.draw_epochs.images, images + 1)
	testing.expect_value(t, len(probe.routes), 1)

	// So does a style of a registry without experimental features.
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, versions[0])))
	testing.expect(t, !routing_is_empty(&self.routing))
	other := styled(EMPTY)
	defer support.arc_release(other)
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, other)))
	testing.expect(t, routing_is_empty(&self.routing))
}

ROUTED :: `{"version": 8, "org.maplibre.mlnrs:targets": [{"id": "fine", "precision": "high", "max-scale": 0.5}, {"id": "coarse"}], "sources": {}, "layers": [{"id": "a", "type": "background", "org.maplibre.mlnrs:destination-target": "coarse"}]}`

@(test)
port__render__orchestrator__a_loaded_map_at_rest_gives_up_unused_images_past_the_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		bytes:   int,
		repaint: Repaint,
		loaded:  bool,
		removes: bool,
	}
	past := DEFAULT_ON_DEMAND_IMAGES_CACHE_SIZE + 1
	cases := [?]Case {
		{past, Repaint_Idle{}, true, true},
		{past - 1, Repaint_Idle{}, true, false},
		{past, Repaint_Now{}, true, false},
		{past, Repaint_Idle{}, false, false},
	}
	style := styled(EMPTY)
	defer support.arc_release(style)
	for c, i in cases {
		updating := updating_make()
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		images := &self.tile_store.ctx.images
		image_store_add_image(images, image("asked"))
		mln_style.sorted_set_insert(&images.requested, strings.clone("asked"))
		images.requested_images_cache_size = c.bytes
		first := updating_parameters(&updating, style)
		first.style_loaded = false
		testing.expect(t, updating_run(&updating, first))
		probe := probe_layer(BACKGROUND)
		append(&self.layers, &probe.render_layer)
		self.layer_maps_dirty = true
		render_layer_base(&probe.render_layer).evaluation.repaint = c.repaint
		parameters := updating_parameters(&updating, style)
		parameters.style_loaded = c.loaded
		testing.expect(t, updating_run(&updating, parameters))
		events := take_all(&self.events)
		defer test_renderer_events_destroy(events)
		removes := false
		for event in events {
			_, asks := event.([dynamic]string)
			removes = removes || asks
		}
		testing.expectf(t, removes == c.removes, "case %d: %v", i, events)
	}
}

@(test)
port__render__orchestrator__clearing_the_data_leaves_nothing_of_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	plain := styled(BACKGROUND)
	defer support.arc_release(plain)
	style := with_edit(plain, image("a"))
	defer support.arc_release(style)
	for _ in 0 ..< 2 {
		parameters := updating_parameters(&updating, style)
		frames := support.arc_clone(parameters.image_frames)
		defer support.arc_release(frames)
		testing.expect(t, updating_run(&updating, parameters))
		testing.expect_value(t, len(self.layers), 1)
		images := &self.tile_store.ctx.images
		testing.expect(t, images.frames == frames)
		expect_names(t, images.available_images, {"a"})
		self.shadow_pass.requested.known = true
		self.ground_shadow_pass.meshes.texture_key = Texture_Key{}
		render_orchestrator_clear_data(self)
		testing.expect(t, !self.shadow_pass.requested.known)
		testing.expect(t, self.ground_shadow_pass.meshes.texture_key == nil)
		testing.expect(t, self.style == nil)
		testing.expect_value(t, len(self.layers), 0)
		expect_names(t, images.available_images, {})
	}
}

// The tests from here on update to styles whose sources have tiles.

// A polygon that reaches each tile of the zooms they draw at the null island.
POLYGON :: `{"type": "Polygon", "coordinates": [[[-170, -80], [170, -80], [170, 80], [-170, 80], [-170, -80]]]}`
LINE ::
	`{"version": 8, "transition": {"duration": 0}, "sources": {"s": {"type": "geojson", "data": ` +
	POLYGON +
	`}}, "layers": [{"id": "l", "type": "line", "source": "s"}]}`

// `styled`, whose sources have what their types know without a fetch.
@(require_results)
described :: proc(json_: string) -> ^mln_style.Shared_Style {
	parsed := styled(json_)
	defer support.arc_release(parsed)
	style := mln_style.style_clone(&parsed.style)
	for &source in parsed.style.sources.sources {
		known := ready(mln_style.source_clone(&source))
		defer mln_style.source_destroy(&known)
		err := mln_style.style_apply(
			&style,
			mln_style.Edit_Set_Source_Description {
				id = strings.clone(mln_style.source_id(&source)),
				instance = source.instance,
				load = mln_style.erased_source_load(source.data),
				description = support.arc_clone(mln_style.erased_source_description(known.data)),
			},
		)
		fmt.assertf(err == nil, "the description: %v", err)
	}
	return mln_style.shared_style_create(style)
}

// Updates to `parameters`, whose reference it takes, and returns whether it gave
// a frame, and one that draws all there is.
updating_loads :: proc(self: ^Updating, parameters: ^Update_Parameters) -> (loaded: bool, ok: bool) {
	defer support.arc_release(parameters)
	frame, drawn := render_orchestrator_update(&self.orchestrator, parameters)
	defer render_frame_destroy(&frame)
	return drawn && frame.loaded, drawn
}

// Updates to `style`, whose files are from `source` (borrowed, nil: none), and
// runs what the updates start, until a frame draws all there is. A map that
// never does ends the test.
settle :: proc(
	self: ^Updating,
	style: ^mln_style.Shared_Style,
	mode: Map_Mode = .Continuous,
	time_point: Maybe(time.Tick) = nil,
	source: ^File_Source = nil,
	loc := #caller_location,
) {
	for _ in 0 ..< 20 {
		parameters := updating_parameters(self, style, mode, time_point)
		parameters.file_source = file_source_retain(source)
		if loaded, _ := updating_loads(self, parameters); loaded {
			return
		}
		pool_run_all(&self.pool)
	}
	fmt.panicf("the map never loads", loc = loc)
}

// The tiles of the source `s`.
tiles_of :: proc(self: ^Updating) -> ^Source_Tiles {
	tiles := render_orchestrator_source_tiles(&self.orchestrator, "s")
	fmt.assertf(tiles != nil, "the source's tiles")
	return tiles
}

// How many tiles are in the cover of the source `s`.
covered :: proc(self: ^Updating) -> int {
	count := 0
	it := source_tiles_cover(tiles_of(self))
	for _ in source_tiles_cover_next(&it) {
		count += 1
	}
	return count
}

// The number of `Renderer_Event_Invalidate`s that `self` reported.
invalidations :: proc(self: ^Updating) -> int {
	events := take_all(&self.orchestrator.events)
	defer test_renderer_events_destroy(events)
	count := 0
	for event in events {
		_, invalidates := event.(Renderer_Event_Invalidate)
		count += int(invalidates)
	}
	return count
}

@(test)
port__render__orchestrator__a_source_that_no_layer_shows_keeps_cached_tiles_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	low, _ := strings.replace(LINE, `"id": "l"`, `"id": "l", "maxzoom": 2`, 1, context.temp_allocator)
	style := described(low)
	defer support.arc_release(style)
	settle(&updating, style)
	source := render_orchestrator_render_source(self, "s")
	testing.expect(t, len(render_source_render_tiles(source)) != 0, "the frame's tiles")
	testing.expect(t, len(render_source_tile_order(source, .By_Id, false)) != 0, "their order")

	transform_jump_to(&updating.transform, &Camera_Options{zoom = 3.0})
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, style)))
	testing.expect_value(t, len(render_source_render_tiles(source)), 0)
	testing.expect_value(t, len(render_source_tile_order(source, .By_Id, false)), 0)
	testing.expect(t, tiles_of(&updating).cached_count != 0, "the cached tiles")

	render_orchestrator_reduce_memory_use(self)
	testing.expect_value(t, tiles_of(&updating).cached_count, 0)
	testing.expect(t, mln_style.sorted_map_is_empty(&tiles_of(&updating).tiles))
}

@(test)
port__render__orchestrator__tiles_are_in_order_by_y_for_the_layers_that_draw_them_so :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	style := described(LINE)
	defer support.arc_release(style)
	settle(&updating, style)
	probe := probe_around(self.layers[0])
	self.layers[0] = &probe.render_layer
	for order in Tile_Order {
		probe.order = order
		testing.expect(t, updating_run(&updating, updating_parameters(&updating, style)))
		source := render_orchestrator_render_source(self, "s")
		count := len(render_source_render_tiles(source))
		testing.expect(t, count != 0)
		testing.expect_value(t, len(render_source_tile_order(source, .By_Y, false)), count if order == .By_Y else 0)
	}
}

@(test)
port__render__orchestrator__a_new_still_image_loads_the_failed_tiles_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	style := described(
		`{"version": 8, "sources": {"s": {"type": "raster", "tiles": ["{z}/{x}/{y}"]}}, "layers": [{"id": "r", "type": "raster", "source": "s"}]}`,
	)
	defer support.arc_release(style)
	files := stub_file_source_create(.Synchronous)
	defer support.arc_release(files)
	stub_file_source_set_global_response(files, {
		call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {
			return response_error(resource_error_make(.Connection, "no route"), support.process_allocator())
		},
	})
	requested :: proc(files: ^Stub_File_Source) -> int {
		requests := stub_file_source_requests(files)
		defer stub_file_source_resources_destroy(&requests)
		return len(requests)
	}
	update :: proc(self: ^Updating, style: ^mln_style.Shared_Style, files: ^Stub_File_Source, image: Still_Image_Id) {
		for _ in 0 ..< 3 {
			parameters := updating_parameters(self, style, .Static)
			parameters.still_image = image
			parameters.file_source = file_source_retain(&files.file_source)
			updating_run(self, parameters)
			pool_run_all(&self.pool)
		}
	}
	update(&updating, style, files, still(1))
	first := requested(files)
	testing.expect(t, first != 0)
	update(&updating, style, files, still(1))
	testing.expect_value(t, requested(files), first)
	update(&updating, style, files, still(2))
	testing.expect_value(t, requested(files), 2 * first)
}

@(test)
port__render__orchestrator__a_new_still_image_lays_out_again_what_lacked_a_layers_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	style := described(LINE)
	defer support.arc_release(style)
	settle(&updating, style, .Static)
	lack :: proc(self: ^Updating) {
		it := source_tiles_cover(tiles_of(self))
		for tile in source_tiles_cover_next(&it) {
			geometry := contents_geometry(tile_contents(tile))
			mln_style.sorted_set_insert(
				&geometry.answer.failed_layer_resources,
				layout_resource_key_make("line", 0, "https://example.com/a", .Style),
			)
		}
	}
	parameters_of :: proc(
		self: ^Updating,
		style: ^mln_style.Shared_Style,
		image: Still_Image_Id,
	) -> ^Update_Parameters {
		parameters := updating_parameters(self, style, .Static)
		parameters.still_image = image
		return parameters
	}
	testing.expect(t, updating_run(&updating, parameters_of(&updating, style, still(1))))
	lack(&updating)
	testing.expect(t, updating_run(&updating, parameters_of(&updating, style, still(1))), "the same image")
	testing.expect(t, !updating_run(&updating, parameters_of(&updating, style, still(2))), "the tiles lay out again")
	pool_run_all(&updating.pool)
	testing.expect(t, updating_run(&updating, parameters_of(&updating, style, still(2))))
}

// A participant of the placements that places nothing and notes what it is told.
Noting_Placement :: struct {
	erased_placement:     Erased_Placement,
	wraps:                [dynamic]i16, // Owned.
	forgotten_buckets:    int,
	forgotten_placements: int,
}

noting_of :: proc(self: ^Erased_Placement) -> ^Noting_Placement {
	return container_of(self, Noting_Placement, "erased_placement")
}

@(rodata)
noting_placement_vtable := Erased_Placement_VTable {
	layer_type = proc(_: ^Erased_Placement) -> string {return "noting"},
	begin_frame = proc(_: ^Erased_Placement) {},
	prepare = proc(_: ^Erased_Placement, _: []Placing_Layer, _: ^Placement_Prepare_Cx) -> Prepared {return {}},
	update = proc(_: ^Erased_Placement, _: ^Placement_Update_Cx) {},
	forget_buckets = proc(self: ^Erased_Placement) {noting_of(self).forgotten_buckets += 1},
	forget_placement = proc(self: ^Erased_Placement) {noting_of(self).forgotten_placements += 1},
	handle_wrap_jump = proc(self: ^Erased_Placement, wrap_delta: i16) {append(&noting_of(self).wraps, wrap_delta)},
	destroy = proc(self: ^Erased_Placement) {
		delete(noting_of(self).wraps)
		free(noting_of(self))
	},
}

// Adds a participant, which `self` frees, to the placements of `self`.
note_placements :: proc(self: ^Render_Orchestrator) -> ^Noting_Placement {
	noting := new_clone(
		Noting_Placement{erased_placement = {vtable = &noting_placement_vtable}, wraps = make([dynamic]i16)},
	)
	append(&self.placements.participants, &noting.erased_placement)
	append(&self.placements.placing, make([dynamic]Placing_Layer))
	return noting
}

@(test)
port__render__orchestrator__a_jump_across_the_antimeridian_carries_what_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	noting := note_placements(self)
	style := described(LINE)
	defer support.arc_release(style)
	look_at :: proc(self: ^Updating, longitude: f64) {
		center, _ := mln_style.lat_lng_make(0.0, longitude)
		transform_jump_to(&self.transform, &Camera_Options{center = center, zoom = 3.0})
	}
	since := start_time()
	look_at(&updating, 179.0)
	settle(&updating, style, .Continuous, since)
	clear(&noting.wraps)
	self.terrain.drapes.byte_cap = 1 // A mark of these drapes.
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, style, .Continuous, since)))
	testing.expect_value(t, self.terrain.drapes.byte_cap, 1)
	testing.expect_value(t, len(noting.wraps), 0)

	look_at(&updating, -179.0)
	later := time.tick_add(since, time.Second)
	testing.expect(t, updating_run(&updating, updating_parameters(&updating, style, .Continuous, later)))
	rendered := mln_style.sorted_map_values(&tiles_of(&updating).rendered)
	testing.expect(t, len(rendered) != 0)
	for entry in rendered {
		testing.expectf(t, entry.shown_since == since, "%v shows since %v", entry.key, entry.shown_since)
	}
	testing.expect(t, self.terrain.drapes.byte_cap != 1, "the drapes start over")
	testing.expectf(t, slice.equal(noting.wraps[:], []i16{-1}), "%v", noting.wraps)
}

@(test)
port__render__orchestrator__clearing_the_data_forgets_the_placed_buckets_and_the_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	noting := note_placements(self)
	stacks := &self.tile_store.ctx.glyphs.entries
	files := failing_files()
	defer support.arc_release(files)
	style := described(TEXT)
	defer support.arc_release(style)
	settle(&updating, style, source = &files.file_source)
	testing.expect_value(t, mln_style.sorted_map_len(stacks), 1)

	// The glyphs of a font that the style no longer has go.
	font, font_err := serde_json.from_str(`["Other"]`)
	fmt.assertf(font_err == nil, "the font")
	other := with_edit(style, mln_style.Edit_Set_Layer_Property{strings.clone("l"), strings.clone("text-font"), font})
	defer support.arc_release(other)
	settle(&updating, other, source = &files.file_source)
	if testing.expect_value(t, mln_style.sorted_map_len(stacks), 1) {
		stack := mln_style.sorted_map_keys(stacks)[0]
		testing.expectf(t, slice.equal(stack[:], []string{"Other"}), "%v", stack)
	}

	buckets, placements := noting.forgotten_buckets, noting.forgotten_placements
	render_orchestrator_clear_data(self)
	testing.expect_value(t, noting.forgotten_buckets, buckets + 1)
	testing.expect_value(t, noting.forgotten_placements, placements + 1)
	testing.expect_value(t, mln_style.sorted_map_len(stacks), 0)
}

TEXT ::
	`{"version": 8, "transition": {"duration": 0}, "glyphs": "{fontstack}/{range}", "sources": {"s": {"type": "geojson", "data": ` +
	POLYGON +
	`}}, "layers": [{"id": "l", "type": "symbol", "source": "s", "layout": {"text-field": "a", "text-font": ["One"]}}]}`

ICONS ::
	`{"version": 8, "transition": {"duration": 0}, "sources": {"s": {"type": "geojson", "data": ` +
	POLYGON +
	`}}, "layers": [{"id": "l", "type": "symbol", "source": "s", "layout": {"icon-image": "a"}}]}`

// Files that all fail to load. A strong reference.
@(require_results)
failing_files :: proc() -> ^Stub_File_Source {
	files := stub_file_source_create(.Synchronous)
	stub_file_source_set_global_response(files, {
		call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {
			return response_error(resource_error_make(.Not_Found, "gone"), support.process_allocator())
		},
	})
	return files
}

@(test)
port__render__orchestrator__losing_the_context_releases_the_frame_of_an_image_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	style := styled(
		`{"version": 8, "sources": {"i": {"type": "image", "url": "a", "coordinates": [[-10, 10], [10, 10], [10, -10], [-10, -10]]}}, "layers": [{"id": "r", "type": "raster", "source": "i"}]}`,
	)
	defer support.arc_release(style)
	image: struct{}
	source := mln_gfx.gpu_image_create(image)
	weak := support.arc_downgrade(source)
	defer support.weak_release(&weak)
	frames := make(Image_Frames)
	frames[strings.clone("i")] = shared_image_frame_create(
		Image_Frame_Texture{source = source, region = {x = 0, y = 0, size = {4, 4}}},
	)
	parameters := updating_parameters(&updating, style)
	support.arc_release(parameters.image_source_frames)
	parameters.image_source_frames = shared_image_frames_create(frames)
	testing.expect(t, updating_run(&updating, parameters))
	lives :: proc(weak: ^mln_gfx.Weak_Gpu_Image) -> bool {
		image := support.weak_upgrade(weak^)
		support.arc_release(image)
		return image != nil
	}
	testing.expect(t, lives(&weak), "the source holds its frame")
	render_orchestrator_clear_gpu_frames(&updating.orchestrator)
	testing.expect(t, !lives(&weak))
}

@(test)
port__render__orchestrator__a_synchronous_sources_answer_shows_in_the_next_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	json_, _ := strings.replace(
		ICONS,
		`"type": "geojson"`,
		`"type": "geojson", "synchronousUpdate": true`,
		1,
		context.temp_allocator,
	)
	plain := described(json_)
	defer support.arc_release(plain)
	style := with_edit(plain, image("a"))
	defer support.arc_release(style)
	// The tile asks for its image in the update's cover, and gets it after.
	loaded, drawn := updating_loads(&updating, updating_parameters(&updating, style))
	testing.expect(t, drawn && !loaded, "the frame lacks the tile")
	testing.expect_value(
		t,
		len(render_source_render_tiles(render_orchestrator_render_source(&updating.orchestrator, "s"))),
		0,
	)
	testing.expect(t, invalidations(&updating) != 0, "which asks for the next one")
	loaded, _ = updating_loads(&updating, updating_parameters(&updating, style))
	testing.expect(t, loaded)
	testing.expect(
		t,
		len(render_source_render_tiles(render_orchestrator_render_source(&updating.orchestrator, "s"))) != 0,
	)
	testing.expect_value(t, invalidations(&updating), 0)
}

@(test)
port__render__orchestrator__content_below_the_ground_widens_the_cover :: proc(t: ^testing.T) {
	testkit.begin(t)
	DEPTH :: f32(-3000.0)
	// Lines whose layer says that they are as deep as their buckets, and whose
	// buckets are 3 km below the ground.
	bucket := test_line_bucket_type
	bucket.min_elevation = proc(_: ^Test_Bucket(Test_Line_Binders), layer_id: string) -> f32 {
		return DEPTH if layer_id == "l" else 0.0
	}
	layout := test_line_layout_type
	layout.bucket_type = &bucket
	features := test_line_features_type
	features.layout = &layout
	features.evaluate = proc(self: ^Test_Features(mln_style.Line), cx: Evaluate_Cx(mln_style.Line)) -> Evaluation {
		evaluation := test_line_features_type.evaluate(self, cx)
		evaluation.min_elevation_from_buckets = true
		return evaluation
	}
	sunken := registry_builder_make()
	register :: proc(builder: ^Registry_Builder, features: ^$F) -> mln_style.Register_Error {
		mln_style.register_builtin_functions(&builder.functions) or_return
		register_builtin_projections(builder) or_return
		registry_builder_add_layer_type(builder, features) or_return
		return register_source_types(builder)
	}
	testing.expect_value(t, register(&sunken, &features), nil)

	style := described(LINE)
	defer support.arc_release(style)
	Case :: enum {
		Level,
		By_Its_Buckets,
		By_Its_Evaluation,
	}
	for c in Case {
		updating := updating_with_registry(registry_builder_build(sunken) if c == .By_Its_Buckets else registry())
		defer updating_destroy(&updating)
		self := &updating.orchestrator
		transform_jump_to(&updating.transform, &Camera_Options{zoom = 14.0, pitch = 60.0})
		testing.expect(t, updating_run(&updating, updating_parameters(&updating, style)))
		level := covered(&updating)
		settle(&updating, style)
		if c == .By_Its_Evaluation {
			probe := probe_around(self.layers[0])
			self.layers[0] = &probe.render_layer
			render_layer_base(&probe.render_layer).evaluation.min_elevation = DEPTH
		}
		testing.expect(t, updating_run(&updating, updating_parameters(&updating, style)))
		testing.expectf(
			t,
			(covered(&updating) > level) == (c != .Level),
			"%v: %d and %d",
			c,
			level,
			covered(&updating),
		)
		lowest := view_params(&self.view).min_content_elevation
		testing.expectf(t, lowest == (0.0 if c == .Level else f64(DEPTH)), "%v: %v", c, lowest)
	}
}

@(test)
port__render__orchestrator__the_light_evaluates_when_the_camera_it_reads_moves :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	style := styled(
		`{"version": 8, "transition": {"duration": 0}, "light": {"intensity": ["interpolate", ["linear"], ["pitch"], 0, 0, 60, 1]}, "sky": {"atmosphere-blend": ["interpolate", ["linear"], ["pitch"], 0, 0, 60, 1]}, "sources": {}, "layers": []}`,
	)
	defer support.arc_release(style)
	for pitch in ([?]f64{0, 30, 45}) {
		transform_jump_to(&updating.transform, &Camera_Options{zoom = 14.0, pitch = pitch})
		light_and_sky(&updating, updating_parameters(&updating, style))
		testing.expect_value(t, self.render_light.evaluated.intensity.(f32), f32(pitch / 60.0))
		sky := &self.render_sky.(Render_Sky)
		testing.expect_value(t, sky.evaluated.atmosphere_blend.(f32), f32(pitch / 60.0))
	}
}

@(test)
port__render__orchestrator__a_fade_keeps_the_map_drawing :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	style := described(LINE)
	defer support.arc_release(style)
	now := start_time()
	settle(&updating, style, .Continuous, now)
	testing.expect(t, !render_orchestrator_has_transitions(self, now), "at rest")

	entry := &mln_style.sorted_map_values(&tiles_of(&updating).rendered)[0]
	entry.held_since = 0
	testing.expect(t, render_orchestrator_has_transitions(self, now), "a tile that waits for its symbols to fade out")
	entry.held_since = nil
	entry.fade = Source_Tiles_Tile_Fade {
		fade_in = true,
	}
	testing.expect(t, render_orchestrator_has_transitions(self, now), "a tile that fades in")
	entry.fade = nil
	testing.expect(t, !render_orchestrator_has_transitions(self, now))

	parameters := updating_parameters(&updating, style, .Continuous, now)
	defer support.arc_release(parameters)
	parameters.fade_duration = 300 * time.Millisecond
	controller := &self.placements.controller
	placement := placement_state_begin(
		placement_inputs_make(parameters, nil),
		now,
		placement_controller_take_placement(controller),
	)
	placement.fade_start_time = now
	placement_controller_set_placement(controller, placement)
	testing.expect(t, render_orchestrator_has_transitions(self, now), "symbols that fade")
	testing.expect(t, !render_orchestrator_has_transitions(self, time.tick_add(now, 300 * time.Millisecond)))
}

@(test)
port__render__orchestrator__tiles_follow_the_images_they_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	filled :: proc(size: u32, value: u8) -> ^mln_style.Style_Image {
		pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {size, size})
		slice.fill(pixels.data[:], value)
		image, err := mln_style.style_image_make(strings.clone("a"), pixels, 1.0, false, {}, {}, nil, nil, nil)
		fmt.assertf(err == nil, "an image: %v", err)
		return support.arc_create(image, mln_style.style_image_destroy)
	}
	// Whether an upload of pixels of `value` waits for the frame.
	uploads :: proc(self: ^Render_Orchestrator, value: u8) -> bool {
		for &page in self.tile_store.ctx.atlas.pages {
			for _, &queued in page.texture.images_to_upload {
				if pixels, ok := queued.pixels.([dynamic]u8); ok && slice.contains(pixels[:], value) {
					return true
				}
			}
		}
		return false
	}
	updating := updating_make()
	defer updating_destroy(&updating)
	self := &updating.orchestrator
	plain := described(ICONS)
	defer support.arc_release(plain)
	first := with_edit(plain, filled(4, 7))
	defer support.arc_release(first)
	settle(&updating, first)
	testing.expect(t, uploads(self, 7) && !uploads(self, 9))

	// Other pixels go where the tiles draw them from.
	repainted := with_edit(first, filled(4, 9))
	defer support.arc_release(repainted)
	loaded, _ := updating_loads(&updating, updating_parameters(&updating, repainted))
	testing.expect(t, loaded, "the tiles stay as they are")
	testing.expect(t, uploads(self, 9) && !uploads(self, 7))

	resized := with_edit(repainted, filled(8, 9))
	defer support.arc_release(resized)
	loaded, _ = updating_loads(&updating, updating_parameters(&updating, resized))
	testing.expect(t, !loaded, "the tiles lay out again for another size")
	settle(&updating, resized)

	removed := with_edit(resized, mln_style.Edit_Remove_Image(strings.clone("a")))
	defer support.arc_release(removed)
	loaded, _ = updating_loads(&updating, updating_parameters(&updating, removed))
	testing.expect(t, !loaded, "the tiles lay out again without it")
	settle(&updating, removed)

	added := with_edit(removed, filled(4, 7))
	defer support.arc_release(added)
	loaded, _ = updating_loads(&updating, updating_parameters(&updating, added))
	testing.expect(t, !loaded, "the tiles lay out again with it")
}

@(test)
port__render__orchestrator__the_first_update_covers_the_terrain :: proc(t: ^testing.T) {
	testkit.begin(t)
	updating := updating_make()
	defer updating_destroy(&updating)
	style := described(
		`{"version": 8, "terrain": {"source": "dem"}, "sources": {"dem": {"type": "raster-dem", "tiles": ["{z}/{x}/{y}"], "tileSize": 256}}, "layers": []}`,
	)
	defer support.arc_release(style)
	parameters := updating_parameters(&updating, style)
	defer support.arc_release(parameters)
	parameters.file_source = sea_level_dem()
	frame, ok := render_orchestrator_update(&updating.orchestrator, parameters)
	defer render_frame_destroy(&frame)
	testing.expect(t, ok && frame.terrain, "the cover of the source as this update has it")
}
