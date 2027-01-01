#+test
#+private file
package mln_engine

// Tests of a frame's sequence and of its queries. Probes stand in for the
// render layers of a real style and tell what the orchestrator and the encoder
// ask of them.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

SIDE :: u32(256)

// A style of four layers that draw the same polygon, bottom to top: `a`, `b`,
// `c` and `d`.
STYLE ::
	`{"version": 8, "transition": {"duration": 0},
      "light": {"shadow-intensity": 1.0},
      "sources": {"shapes": {"type": "geojson", "data": {"type": "Polygon",
        "coordinates": [[[-60, -60], [60, -60], [60, 60], [-60, 60], [-60, -60]]]}}},
      "layers": [` +
	`{"id": "a", "type": "fill", "source": "shapes"},` +
	`{"id": "b", "type": "fill", "source": "shapes"},` +
	`{"id": "c", "type": "fill", "source": "shapes"},` +
	`{"id": "d", "type": "fill", "source": "shapes"}]}`

// A render layer that forwards to the one it stands for, but for what its
// fields say, and notes in its scene what draws it.
Probe :: struct {
	render_layer:    Render_Layer,
	inner:           ^Render_Layer, // Owned.
	scene:           ^Scene, // Borrowed: outlives the probe.
	groups:          [dynamic]Group, // Owned.
	// The shadow it casts, of one draw.
	shadow:          Group, // Owned.
	terrain:         On_Terrain,
	volume:          bool,
	lends:           bool,
	casts_shadow:    bool,
	draws_on_ground: bool,
	blends:          bool,
	not_renderable:  bool,
	repaint:         Repaint,
	// Whether it asks for a repaint as it draws into a drape.
	repaints_drapes: bool,
	// The shared target that its draws read; "" for none.
	reads:           string,
	// Whether it makes a texture for each stage of a frame that it draws in, and
	// drops it at once.
	drops:           bool,
	// What a query hits of a tile's feature, and how many features of its own.
	hit:             Hit,
	frame_hits:      int,
	allocator:       runtime.Allocator,
}

Scene :: struct {
	pool:       Pool, // Owned.
	renderer:   Test_Renderer, // Owned.
	parameters: Update_Parameters, // Owned.
	probes:     [dynamic]^Probe, // Borrowed: the renderer owns them.
	log:        strings.Builder, // Owned.
	// How many of the GPU's passes and draws the log has.
	passes:     int,
	draws:      int,
	// Of the last draws made.
	epochs:     Draw_Frame_Epochs,
	scissor:    mln_gfx.Scissor,
	with_depth: bool, // `composites_with_frame_depth`
	// The draws of the last frame, as the GPU got them.
	drawn:      [dynamic]mln_gfx.Draw, // Owned.
	layout:     Layer_Depth_Layout, // The last pass's.
	lent:       Maybe(Frame_Transform),
	// Whether the frame's own passes fail to end.
	fails:      bool,
	// How many resources were live when each stage of the last frame began.
	made:       int,
	uploaded:   int,
	rendered:   int,
	vtable:     mln_gfx.Gpu_VTable, // The fake's points here.
	fake:       ^mln_gfx.Gpu_VTable, // Borrowed: static.
}

probe_of :: proc(self: ^Render_Layer) -> ^Probe {
	return container_of(self, Probe, "render_layer")
}

inner :: proc(self: ^Render_Layer) -> ^Render_Layer {
	return probe_of(self).inner
}

// Adds what the GPU drew since, then `text`.
note :: proc(scene: ^Scene, format: string, args: ..any) {
	flush(scene)
	fmt.sbprintf(&scene.log, format, ..args)
	strings.write_string(&scene.log, "\n")
}

// Adds each pass begun since, and how many draws it has so far.
flush :: proc(scene: ^Scene) {
	passes := scene.renderer.gpu.passes[:]
	for {
		drawn := 0
		for scene.draws < len(scene.renderer.gpu.scissors) &&
		    scene.renderer.gpu.scissors[scene.draws].pass_index < scene.passes {
			drawn += 1
			scene.draws += 1
		}
		if drawn > 0 {
			fmt.sbprintf(&scene.log, "%d drawn\n", drawn)
		}
		if scene.passes == len(passes) {
			return
		}
		fmt.sbprintf(&scene.log, "pass %s\n", passes[scene.passes].label)
		scene.passes += 1
	}
}

@(rodata)
probe_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {return render_layer_base(inner(self))},
	tile_order = proc(self: ^Render_Layer) -> Tile_Order {return render_layer_tile_order(inner(self))},
	restyle = proc(
		self: ^Render_Layer,
		parameters: ^mln_style.Transition_Parameters,
		style: ^mln_style.Erased_Layer_Style,
	) {render_layer_restyle(inner(self), parameters, style)},
	transition = proc(self: ^Render_Layer, parameters: ^mln_style.Transition_Parameters) {
		render_layer_transition(inner(self), parameters)
	},
	evaluate = proc(self: ^Render_Layer, parameters: ^mln_style.Property_Evaluation_Parameters) {
		render_layer_evaluate(inner(self), parameters)
	},
	has_transition = proc(self: ^Render_Layer) -> bool {return render_layer_has_transition(inner(self))},
	has_crossfade = proc(self: ^Render_Layer) -> bool {return render_layer_has_crossfade(inner(self))},
	update = proc(self: ^Render_Layer, parameters: ^Layer_Update_Parameters) {
		render_layer_update(inner(self), parameters)
	},
	add_shaders = proc(
		self: ^Render_Layer,
		res: Resources,
		env: Shader_Env,
		deferred: bool,
		keys: ^[dynamic]mln_gfx.Shader_Key,
	) {
		if deferred {
			note(probe_of(self).scene, "ahead %s", render_layer_id(self))
			return
		}
		note(probe_of(self).scene, "shaders %s, globe %v, terrain %v", render_layer_id(self), env.globe, env.terrain)
	},
	update_draws = probe_update_draws,
	terrain = proc(self: ^Render_Layer) -> On_Terrain {return probe_of(self).terrain},
	draws_on_ground = proc(self: ^Render_Layer) -> bool {return probe_of(self).draws_on_ground},
	geometry = proc(self: ^Render_Layer) -> Scene_Geometry {return .Volume if probe_of(self).volume else .Planar},
	casts_shadow = proc(self: ^Render_Layer) -> bool {return probe_of(self).casts_shadow},
	routes = proc(self: ^Render_Layer) -> bool {return true},
	set_route = proc(self: ^Render_Layer, route: Maybe(int)) {render_layer_base(self).route = route},
	is_routed = proc(self: ^Render_Layer) -> bool {return render_layer_base(self).route != nil},
	lends_in_pass = proc(self: ^Render_Layer) -> bool {return probe_of(self).lends},
	blends = proc(self: ^Render_Layer) -> bool {return probe_of(self).blends},
	surface_shading = proc(self: ^Render_Layer, frame: ^Layer_Frame) -> ^Surface_Shading {return nil},
	found = proc(self: ^Render_Layer) -> Maybe(support.Range(int)) {return render_layer_found(inner(self))},
	update_drape_draws = proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		parameters: ^Paint_Parameters,
		source: Maybe(Frame_Source_Tiles),
		drape: Drape_Tile,
		draws: ^Draws,
	) {
		render_layer_update_drape_draws(inner(self), gpu, parameters, source, drape, draws)
		if probe_of(self).repaints_drapes {
			probe_of(self).repaint = Repaint_Now{}
		}
	},
	mark_changed = proc(
		self: ^Render_Layer,
		changed: ^Changed_Buckets,
	) {render_layer_mark_changed(inner(self), changed)},
	handle_wrap_jump = proc(
		self: ^Render_Layer,
		wrap_delta: i16,
	) {render_layer_handle_wrap_jump(inner(self), wrap_delta)},
	set_renderable = proc(
		self: ^Render_Layer,
		renderable: bool,
	) {render_layer_set_renderable(inner(self), renderable)},
	remove_all_draws = proc(self: ^Render_Layer) {render_layer_remove_all_draws(inner(self))},
	remove_frame_draws = proc(self: ^Render_Layer) {
		note(probe_of(self).scene, "remove %s", render_layer_id(self))
	},
	main_group = proc(self: ^Render_Layer) -> ^Group {return render_layer_main_group(inner(self))},
	draw_groups = proc(self: ^Render_Layer) -> []Group {return probe_of(self).groups[:]},
	shadow_group = proc(self: ^Render_Layer) -> ^Group {
		probe := probe_of(self)
		note(probe.scene, "shadow group %s", render_layer_id(self))
		return &probe.shadow if probe.casts_shadow && !probe.not_renderable else nil
	},
	upload = proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		context_: ^Draw_Context,
		clip_depth: Maybe(Clip_Layer_Depth),
	) {
		drop_texture(probe_of(self), gpu, context_, &probe_of(self).scene.uploaded)
		if depth, ok := clip_depth.?; ok {
			note(
				probe_of(self).scene,
				"upload %s at %d of %s",
				render_layer_id(self),
				depth.current_layer,
				shown(depth.depth_range_size),
			)
		} else {
			note(probe_of(self).scene, "upload %s", render_layer_id(self))
		}
	},
	render_shadows = proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		parameters: ^Paint_Parameters,
		cascade: Shadow_Cascade,
	) {
		state := &parameters.pass_state
		note(
			probe_of(self).scene,
			"shadow %s %v below %d",
			render_layer_id(self),
			state.pass,
			state.opaque_pass_cutoff,
		)
	},
	render = probe_render,
	before_passes = proc(self: ^Render_Layer, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
		note(probe_of(self).scene, "before %s", render_layer_id(self))
	},
	hit = proc(
		self: ^Render_Layer,
		region: ^Query_Region,
		feature: ^mln_style.Geometry_Tile_Feature,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		feature_state: ^mln_style.Feature_State,
	) -> Hit {
		_, ground := region.ground.?
		note(
			probe_of(self).scene,
			"hit %s at %d, ground %v, whole tile %v",
			render_layer_id(self),
			len(region.geometry),
			ground,
			region.whole_tile,
		)
		return probe_of(self).hit
	},
	hit_frame = proc(
		self: ^Render_Layer,
		view: ^View,
		geometry: []Screen_Coordinate,
		ground: ^Terrain_Elevation,
		hits: ^[dynamic]Tile_Feature,
	) {
		note(probe_of(self).scene, "hit frame %s, ground %v", render_layer_id(self), ground != nil)
		for index in 0 ..< probe_of(self).frame_hits {
			feature := tile_feature_from_feature(
				{
					geometry = geo_types.Geometry(f64)(geo_types.Point(f64){{10, 10}}),
					destroy_p = feature_properties_destroy,
					properties = mln_style.value_object_make(hits.allocator),
				},
				hits.allocator,
			)
			feature.id = mln_style.Identifier(u64(index))
			append(hits, feature)
		}
	},
	repaint = proc(self: ^Render_Layer) -> Repaint {return probe_of(self).repaint},
	is_renderable = proc(self: ^Render_Layer) -> bool {
		return !probe_of(self).not_renderable && render_layer_is_renderable(inner(self))
	},
	destroy = proc(self: ^Render_Layer) {
		probe := probe_of(self)
		render_layer_destroy(probe.inner)
		support.destroy_list(&probe.groups, group_destroy)
		group_destroy(&probe.shadow)
		free(probe, probe.allocator)
	},
}

// Sets `live` to how many resources the GPU has, and then makes one more, a
// texture that nothing holds, which goes with what the context destroys next.
drop_texture :: proc(probe: ^Probe, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, live: ^int) {
	if !probe.drops {
		return
	}
	live^ = fake_gpu_live(&probe.scene.renderer.gpu)
	sized := TEXTURE2_D_DEFAULT
	sized.size = {2, 2}
	texture := draw_context_add_texture(context_, sized)
	defer store_shared_destroy(&texture)
	_, err := draw_context_create_texture(context_, gpu, &texture)
	fmt.assertf(err == nil, "a texture")
}

probe_update_draws :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	source: Maybe(Frame_Source_Tiles),
	targets: ^Shared_Targets,
	stores: Frame_Stores,
) {
	probe := probe_of(self)
	scene := probe.scene
	drop_texture(probe, gpu, parameters.context_, &scene.made)
	scene.epochs = parameters.draw_epochs
	scene.scissor = parameters.frame_scissor
	scene.with_depth = parameters.composites_with_frame_depth
	if probe.reads != "" {
		if texture, ok := shared_targets_read(targets, render_layer_id(self), probe.reads); ok {
			store_shared_destroy(&texture)
		}
	}
	if size, ok := parameters.shared_target_size.?; ok {
		note(scene, "make %s in %dx%d", render_layer_id(self), size.width, size.height)
	} else {
		note(scene, "make %s", render_layer_id(self))
	}
}

probe_render :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	order: Draw_Order,
	routed: bool,
) {
	probe := probe_of(self)
	state := &parameters.pass_state
	probe.scene.layout = state.depth_layout
	probe.scene.lent = parameters.lent_transform
	if state.pass == .Opaque {
		drop_texture(probe, gpu, parameters.context_, &probe.scene.rendered)
	}
	if render_layer_is_routed(self) == routed {
		note(
			probe.scene,
			"%v %s at %d, depth above %d, opaque above %d%s",
			state.pass,
			render_layer_id(self),
			state.current_layer,
			state.depth_test_cutoff,
			state.opaque_pass_cutoff,
			", restarts" if state.restarts_for_stencil else "",
		)
	}
	for _ in probe.groups {
		draw_order_step(order, parameters)
	}
}

// Free it with `view_destroy`.
view_of :: proc(globe := false) -> View {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {SIDE, SIDE})
	fmt.assertf(resize_err == nil, "resizes: %v", resize_err)
	transform_jump_to(&transform, &Camera_Options{zoom = 2.0})
	if globe {
		transform_set_projection(&transform, view_projection_vertical_perspective())
	}
	return view_clone(&transform.state.view)
}

// Draws the whole map of `style`, then puts probes in place of its layers, each
// of one draw group. `scene` stays in place; free it with `scene_close`.
scene_open :: proc(scene: ^Scene, style: string, view: View, mode := Map_Mode.Continuous, tiles: ^File_Source = nil) {
	scene.pool = pool_local()
	scene.renderer = test_renderer_make({SIDE, SIDE}, &scene.pool)
	scene.parameters = update_parameters(mln_style.shared_style_create(style_of(style)), view, mode)
	scene.parameters.file_source = tiles
	draw_whole_map(&scene.renderer, &scene.pool, update_parameters_clone(&scene.parameters))
	scene.probes = make([dynamic]^Probe)
	scene.log = strings.builder_make()
	for &layer in scene.renderer.renderer.orchestrator.layers {
		probe := new(Probe)
		probe^ = {
			render_layer = {vtable = &probe_vtable},
			inner = layer,
			scene = scene,
			groups = make([dynamic]Group),
			terrain = On_Terrain_Flat{},
			hit = Hit_Miss{},
			repaint = Repaint_Idle{},
			allocator = context.allocator,
		}
		append(&probe.groups, group_default())
		probe.shadow = group_default()
		context_ := &scene.renderer.renderer.encoder.context_
		mesh := ground_test_mesh(context_)
		defer objects_mesh_destroy(&mesh)
		group_push(&probe.shadow, &mesh, DRAW_DEFAULT)
		group_finish(&probe.shadow, &scene.renderer.gpu.gpu, context_, nil, nil)
		append(&scene.probes, probe)
		layer = &probe.render_layer
	}
	scene.drawn = make([dynamic]mln_gfx.Draw)
	gpu := &scene.renderer.gpu.gpu
	scene.fake = gpu.vtable
	scene.vtable = gpu.vtable^
	scene.vtable.draw = proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
		scene := container_of(gpu.vtable, Scene, "vtable")
		append(&scene.drawn, draw^)
		return scene.fake.draw(gpu, draw)
	}
	scene.vtable.end_pass = proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		scene := container_of(gpu.vtable, Scene, "vtable")
		passes := scene.renderer.gpu.passes[:]
		scene.fake.end_pass(gpu) or_return
		if scene.fails && passes[len(passes) - 1].label == "main buffer" {
			return mln_gfx.Gpu_Error_Out_Of_Memory("no room")
		}
		return nil
	}
	gpu.vtable = &scene.vtable
	scene_begin(scene)
}

scene_close :: proc(scene: ^Scene) {
	scene.renderer.gpu.gpu.vtable = scene.fake
	delete(scene.drawn)
	test_renderer_destroy(&scene.renderer)
	update_parameters_destroy(&scene.parameters)
	pool_destroy(&scene.pool)
	delete(scene.probes)
	strings.builder_destroy(&scene.log)
}

// Starts the log over, with the passes and draws from now on.
scene_begin :: proc(scene: ^Scene) {
	strings.builder_reset(&scene.log)
	scene.passes = len(scene.renderer.gpu.passes)
	scene.draws = len(scene.renderer.gpu.scissors)
	clear(&scene.drawn)
}

// Draws a frame and returns its log. Borrowed: valid until the next one.
scene_frame :: proc(scene: ^Scene) -> string {
	events := scene_events(scene)
	test_renderer_events_destroy(events)
	return strings.to_string(scene.log)
}

// Draws a frame and returns what the renderer reported of it: free it with
// `test_renderer_events_destroy`.
scene_events :: proc(scene: ^Scene) -> [dynamic]Renderer_Event {
	scene_begin(scene)
	update_ := support.arc_create(update_parameters_clone(&scene.parameters), update_parameters_destroy)
	defer support.arc_release(update_)
	events := test_renderer_frame(&scene.renderer, update_)
	flush(scene)
	return events
}

// The end of a frame, of those `events` report.
finished_of :: proc(events: []Renderer_Event) -> ^Renderer_Event_Render_Frame_Finished {
	for &event in events {
		if finished, ok := &event.(Renderer_Event_Render_Frame_Finished); ok {
			return finished
		}
	}
	fmt.panicf("no frame finished")
}

// The text of `x`, in temp memory.
shown :: proc(x: f32) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f32(&b, x)
	return strings.to_string(b)
}

expect_log :: proc(t: ^testing.T, log_: string, expected: ..string, loc := #caller_location) {
	text := strings.join(expected, "\n", context.temp_allocator)
	testing.expectf(t, strings.trim_suffix(log_, "\n") == text, "expected\n%s\n\ngot\n%s", text, log_, loc = loc)
}


// Gives the style of the frames to come `edit`: a change that keeps the layers.
restyle :: proc(scene: ^Scene, edit: mln_style.Edit) {
	style := mln_style.style_clone(&scene.parameters.style.style)
	err := mln_style.style_apply(&style, edit)
	fmt.assertf(err == nil, "the edit")
	support.arc_release(scene.parameters.style)
	scene.parameters.style = mln_style.shared_style_create(style)
}

route :: proc(scene: ^Scene, targets: []string, scale: Maybe(f32), routes: [][2]int) {
	routing := &scene.renderer.renderer.orchestrator.routing
	for name in targets {
		append(&routing.targets, Routing_Target{support.shared_string_create(name), .Unsigned_Byte, scale})
	}
	for r in routes {
		append(&routing.routes, Routing_Route{r[0], {value = r[1]}})
	}
}

// Makes the light of the frames to come cast shadows.
cast_shadows :: proc(scene: ^Scene) {
	registry_ := registry()
	defer support.arc_release(registry_)
	parsed, err := mln_style.style_from_json(
		registry_.style,
		`{"version": 8, "sources": {}, "layers": [],
          "light": {"anchor": "map", "position": [1.5, 210, 45], "intensity": 0.6, "shadow-intensity": 1.0}}`,
	)
	fmt.assertf(err == nil, "the light's style")
	defer mln_style.style_destroy(&parsed)
	restyle(scene, mln_style.Light{properties = mln_style.light_properties_clone(&parsed.light.properties)})
}

TERRAIN ::
	`{"version": 8, "transition": {"duration": 0},
      "terrain": {"source": "dem"},
      "sources": {
        "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10},
        "shapes": {"type": "geojson", "data": {"type": "Polygon",
        "coordinates": [[[-60, -60], [60, -60], [60, 60], [-60, 60], [-60, -60]]]}}},
      "layers": [` +
	`{"id": "a", "type": "fill", "source": "shapes"},` +
	`{"id": "b", "type": "fill", "source": "shapes"},` +
	`{"id": "c", "type": "fill", "source": "shapes"},` +
	`{"id": "d", "type": "fill", "source": "shapes"}]}`


// The lines of `log_` that start with one of `kinds`, in temp memory.
only :: proc(log_: string, kinds: ..string) -> string {
	lines := make([dynamic]string, context.temp_allocator)
	rest := log_
	for line in support.lines_next(&rest) {
		for kind in kinds {
			if strings.has_prefix(line, kind) {
				append(&lines, line)
				break
			}
		}
	}
	return strings.join(lines[:], "\n", context.temp_allocator)
}

// Front to back in the opaque pass and back to front in the translucent one,
// each layer at its first group's depth; a layer of no draw groups neither
// takes a depth nor cuts a pass off, though it draws in 3D.
@(test)
port__render__renderer__a_flat_frame_draws_front_to_back_then_back_to_front :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	a, b, c, d := scene.probes[0], scene.probes[1], scene.probes[2], scene.probes[3]
	group_destroy(&a.groups[0])
	clear(&a.groups)
	a.volume = true
	append(&b.groups, group_default())
	c.volume = true
	append(&d.groups, group_default())
	size := depth_range_size(5)
	expect_log(
		t,
		scene_frame(&scene),
		"shaders a, globe false, terrain false",
		"shaders b, globe false, terrain false",
		"shaders c, globe false, terrain false",
		"shaders d, globe false, terrain false",
		"ahead a",
		"ahead b",
		"ahead c",
		"ahead d",
		"make a",
		"make b",
		"make c",
		"make d",
		"upload a",
		fmt.tprintf("upload b at 4 of %s", shown(size)),
		fmt.tprintf("upload c at 2 of %s", shown(size)),
		"upload d",
		"before a",
		"before b",
		"before c",
		"before d",
		"pass main buffer",
		"Opaque d at 0, depth above 2, opaque above 2",
		"Opaque c at 2, depth above 2, opaque above 2",
		"Opaque b at 3, depth above 2, opaque above 2",
		"Opaque a at 5, depth above 2, opaque above 2",
		"Translucent a at 4, depth above 2, opaque above 2",
		"Translucent b at 4, depth above 2, opaque above 2",
		"Translucent c at 2, depth above 2, opaque above 2",
		"Translucent d at 1, depth above 2, opaque above 2",
	)
}

// A layer that is lent the pass, or a group that draws without a depth test,
// ends the opaque pass's reach, not the depth test's.
@(test)
port__render__renderer__a_lent_pass_and_a_draw_without_depth_cut_the_opaque_pass_off :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	fake_gpu_prepare_no_pipelines(&scene.renderer.gpu)
	scene.probes[2].lends = true
	expect_log(t, only(scene_frame(&scene), "Opaque a"), "Opaque a at 3, depth above 0, opaque above 1")
	append(&scene.probes[1].groups[0].draws, Group_Draw{depth = Depth_Off{}})
	expect_log(t, only(scene_frame(&scene), "Opaque a"), "Opaque a at 3, depth above 0, opaque above 2")
	// Routed away, it cuts nothing off in the frame's pass.
	route(&scene, {"x"}, nil, {{1, 0}})
	expect_log(
		t,
		only(scene_frame(&scene), "Opaque"),
		"Opaque b at 0, depth above 0, opaque above 0",
		"Opaque d at 0, depth above 0, opaque above 1",
		"Opaque c at 1, depth above 0, opaque above 1",
		"Opaque a at 3, depth above 0, opaque above 1",
	)
}

// On the globe, both passes draw bottom to top, no draw takes a layer's depth
// for its clip depth, and the planet's depth goes between the passes.
@(test)
port__render__renderer__a_globe_frame_draws_back_to_front_twice :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	style, _ := strings.replace_all(
		STYLE,
		`"sources"`,
		`"sky": {"atmosphere-blend": 1}, "sources"`,
		context.temp_allocator,
	)
	scene_open(&scene, style, view_of(true))
	defer scene_close(&scene)
	scene.probes[1].volume = true
	expect_log(
		t,
		only(scene_frame(&scene), "upload", "pass", "Opaque", "Translucent", "1", "4"),
		"upload a",
		"upload b",
		"upload c",
		"upload d",
		"pass main buffer",
		"Opaque a at 3, depth above 2, opaque above 2",
		"Opaque b at 2, depth above 2, opaque above 2",
		"Opaque c at 1, depth above 2, opaque above 2",
		"Opaque d at 0, depth above 2, opaque above 2",
		"4 drawn", // The planet's depth.
		"Translucent a at 3, depth above 2, opaque above 2",
		"Translucent b at 2, depth above 2, opaque above 2",
		"Translucent c at 1, depth above 2, opaque above 2",
		"Translucent d at 0, depth above 2, opaque above 2",
		"1 drawn", // The atmosphere.
	)
	testing.expect_value(t, scene.renderer.renderer.encoder.frame_transform, scene.lent)
	// Without the atmosphere and the 3D layer, nothing needs the planet's depth.
	restyle(&scene, mln_style.Edit_Set_Sky{nil})
	testing.expect_value(t, only(scene_frame(&scene), "1", "4"), "4 drawn")
	scene.probes[1].volume = false
	testing.expect_value(t, only(scene_frame(&scene), "1", "4"), "")
}

// The shaders of the atmosphere, the planet's depth and the shadow on the
// ground were prepared before the first frame that draws with them.
@(test)
port__render__renderer__the_first_frame_draws_its_passes_with_prepared_shaders :: proc(t: ^testing.T) {
	testkit.begin(t)
	style, _ := strings.replace_all(
		STYLE,
		`"sources"`,
		`"sky": {"atmosphere-blend": 1}, "sources"`,
		context.temp_allocator,
	)
	for globe in ([?]bool{false, true}) {
		scene: Scene
		scene_open(&scene, style, view_of(globe))
		defer scene_close(&scene)
		cast_shadows(&scene)
		scene.probes[1].casts_shadow = true
		scene.probes[1].volume = true
		scene_frame(&scene)
		passes := [?]struct {
			program: ^mln_gfx.Program,
			draws:   bool,
		}{{&programs_ground_shadow, true}, {&programs_globe_depth, globe}, {&programs_atmosphere, globe}}
		for pass in passes {
			prepared, drawn := false, false
			for &call in scene.renderer.gpu.shader_calls {
				#partial switch &key in call {
				case Shader_Call_Prepare:
					prepared ||= key.program == pass.program
				case Shader_Call_Create:
					if key.program == pass.program {
						drawn = true
						testing.expectf(t, prepared, "globe %v: %s", globe, pass.program.name)
					}
				}
			}
			testing.expectf(t, drawn == pass.draws, "globe %v: %s: %v", globe, pass.program.name, drawn)
		}
	}
}

// The layers that cast shadows, in a pass of their own of the whole depth
// range, and the ground's shadow under the first layer of the frame that draws
// in 3D or casts one.
@(test)
port__render__renderer__shadows_draw_first_and_on_the_ground_under_the_first_caster :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	cast_shadows(&scene)
	scene.probes[1].casts_shadow = true
	scene.probes[1].not_renderable = true
	scene.probes[2].casts_shadow = true
	scene.probes[3].volume = true
	expect_log(
		t,
		only(scene_frame(&scene), "before", "pass", "shadow", "Translucent", "1"),
		"shadow group a",
		"shadow group b",
		"shadow group c",
		"shadow group d",
		"shadow group a",
		"shadow group b",
		"shadow group c",
		"shadow group d",
		"before a",
		"before b",
		"before c",
		"before d",
		"pass shadow map",
		"shadow a Translucent below 4294967295",
		"shadow b Translucent below 4294967295",
		"shadow c Translucent below 4294967295",
		"shadow d Translucent below 4294967295",
		"pass main buffer",
		"Translucent a at 3, depth above 0, opaque above 0",
		"Translucent b at 2, depth above 0, opaque above 0",
		"1 drawn",
		"Translucent c at 1, depth above 0, opaque above 0",
		"Translucent d at 0, depth above 0, opaque above 0",
	)
	testing.expect_value(t, unprepared_pipelines(&scene.renderer.gpu), 0)
	// The epoch of the shadows moves as they come and go.
	epoch := scene.epochs.shadow
	scene_frame(&scene)
	testing.expect_value(t, scene.epochs.shadow, epoch)
	scene.probes[2].casts_shadow = false
	scene.probes[1].casts_shadow = false
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")
	testing.expect_value(t, scene.epochs.shadow, epoch + 1)
	// A tile map casts none.
	scene.probes[1].casts_shadow = true
	scene.parameters.mode = .Tile
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")
}

// Layers routed into a shared target draw in its pass, with cutoffs of their
// own, before the layer that reads it and not in the frame's pass.
@(test)
port__render__renderer__routed_layers_draw_in_their_targets_pass :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	a, b, c, d := scene.probes[0], scene.probes[1], scene.probes[2], scene.probes[3]
	route(&scene, {"x"}, 0.5, {{1, 0}, {2, 0}})
	append(&b.groups, group_default())
	b.volume = true
	append(&c.groups, group_default())
	d.reads = "x"
	frame, target := depth_range_size(6), depth_range_size(4)
	expect_log(
		t,
		only(scene_frame(&scene), "make", "upload", "before", "pass", "Opaque", "Translucent"),
		"make a",
		"make b in 128x128",
		"make c in 128x128",
		"make d",
		fmt.tprintf("upload a at 5 of %s", shown(frame)),
		fmt.tprintf("upload d at 0 of %s", shown(frame)),
		fmt.tprintf("upload b at 3 of %s", shown(target)),
		"upload c",
		"before a",
		"before b",
		"before c",
		"pass shared target",
		"Opaque c at 0, depth above 2, opaque above 2",
		"Opaque b at 2, depth above 2, opaque above 2",
		"Translucent b at 3, depth above 2, opaque above 2",
		"Translucent c at 1, depth above 2, opaque above 2",
		"before d",
		"pass main buffer",
		"Opaque d at 0, depth above 0, opaque above 0",
		"Opaque a at 5, depth above 0, opaque above 0",
		"Translucent a at 5, depth above 0, opaque above 0",
		"Translucent d at 0, depth above 0, opaque above 0",
	)
	// The passes whose stencil a frame clears in a new pass know their groups.
	scene.renderer.renderer.encoder.context_.caps.stencil_clear = .New_Pass
	stencil :: proc(group: ^Group) {
		append(&group.draws, Group_Draw{depth = Depth_Layer{}})
		for x in 0 ..< u32(100) {
			append(&group.stencil_tiles, Unwrapped_Tile_ID{wrap = 0, canonical = {z = 8, x = x, y = 0}})
		}
	}
	fake_gpu_prepare_no_pipelines(&scene.renderer.gpu)
	stencil(&b.groups[0])
	stencil(&c.groups[0])
	expect_log(
		t,
		only(scene_frame(&scene), "Opaque"),
		"Opaque c at 0, depth above 2, opaque above 2, restarts",
		"Opaque b at 2, depth above 2, opaque above 2, restarts",
		"Opaque d at 0, depth above 0, opaque above 0",
		"Opaque a at 5, depth above 0, opaque above 0",
	)
	stencil(&a.groups[0])
	stencil(&d.groups[0])
	expect_log(
		t,
		only(scene_frame(&scene), "Opaque a", "Opaque d"),
		"Opaque d at 0, depth above 0, opaque above 0, restarts",
		"Opaque a at 5, depth above 0, opaque above 0, restarts",
	)
}

// A shared target's pass on the globe draws bottom to top twice.
@(test)
port__render__renderer__a_targets_pass_on_the_globe_draws_back_to_front_twice :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of(true))
	defer scene_close(&scene)
	route(&scene, {"x"}, nil, {{1, 0}, {2, 0}})
	expect_log(
		t,
		only(scene_frame(&scene), "Opaque b", "Opaque c", "Translucent b", "Translucent c"),
		"Opaque b at 1, depth above 0, opaque above 0",
		"Opaque c at 0, depth above 0, opaque above 0",
		"Translucent b at 1, depth above 0, opaque above 0",
		"Translucent c at 0, depth above 0, opaque above 0",
	)
}

// A layer that reads the target it is routed into draws on the map, its draws
// made again where the target's size isn't the frame's.
@(test)
port__render__renderer__a_refused_route_draws_the_layer_on_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	for scale in ([2]Maybe(f32){0.5, nil}) {
		scene: Scene
		scene_open(&scene, STYLE, view_of())
		defer scene_close(&scene)
		route(&scene, {"x"}, scale, {{1, 0}, {2, 0}})
		scene.probes[2].reads = "x"
		log := scene_frame(&scene)
		if scale != nil {
			expect_log(t, only(log, "make"), "make a", "make b in 128x128", "make c in 128x128", "make c", "make d")
		} else {
			expect_log(t, only(log, "make"), "make a", "make b", "make c", "make d")
		}
		expect_log(
			t,
			only(log, "before", "pass", "Translucent"),
			"before a",
			"before b",
			"before d",
			"pass shared target",
			"Translucent b at 0, depth above 0, opaque above 0",
			"before c",
			"pass main buffer",
			"Translucent a at 3, depth above 0, opaque above 0",
			"Translucent c at 1, depth above 0, opaque above 0",
			"Translucent d at 0, depth above 0, opaque above 0",
		)
	}
}

// Over terrain, the layers that drape draw in the drapes, and each stack's
// surface draws under its first layer.
@(test)
port__render__renderer__each_stacks_surface_draws_under_its_first_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, TERRAIN, view_of(), tiles = sea_level_dem())
	defer scene_close(&scene)
	a, b, c, d := scene.probes[0], scene.probes[1], scene.probes[2], scene.probes[3]
	a.terrain = On_Terrain_Drapes{}
	b.terrain = On_Terrain_Drapes{}
	c.terrain = Render_Layer_Ground_Depth.Occlusion
	d.terrain = On_Terrain_Drapes{}
	expect_log(
		t,
		only(
			scene_frame(&scene),
			"shaders a",
			"remove",
			"make",
			"upload",
			"before a",
			"pass ground",
			"pass main",
			"4",
			"Translucent",
		),
		"shaders a, globe false, terrain true",
		"remove a",
		"remove b",
		"make c",
		"remove d",
		"upload a",
		"upload b",
		"upload c",
		"upload d",
		"pass ground depth",
		"4 drawn",
		"before a",
		"pass main buffer",
		"4 drawn",
		"Translucent a at 3, depth above 0, opaque above 0",
		"Translucent b at 2, depth above 0, opaque above 0",
		"Translucent c at 1, depth above 0, opaque above 0",
		"4 drawn",
		"Translucent d at 0, depth above 0, opaque above 0",
	)
	// The drapes draw after what their layers draw before the passes.
	drapes := strings.index(strings.to_string(scene.log), "pass drape")
	testing.expect(t, drapes > strings.index(strings.to_string(scene.log), "before d"))
	// Each surface draws with its own stack's drapes, of the tiles' ground.
	count := len(scene.drawn)
	for i in 0 ..< 4 {
		testing.expect(t, scene.drawn[count - 8 + i].bindings != scene.drawn[count - 4 + i].bindings)
	}
	dems := &scene.renderer.renderer.orchestrator.terrain.dems.?
	testing.expect_value(t, len(dems.textures), 4)
	ground := scene.epochs.ground
	// The drapes that nothing changed draw no more, and the ground and its depth
	// stay.
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")
	testing.expect_value(t, scene.epochs.ground, ground)
	c.terrain = Render_Layer_Ground_Depth.None
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")
	testing.expect_value(t, scene.epochs.ground, ground + 1)

	// A 3D layer under the first surface has the surface's depth drawn first; one
	// that also draws onto the ground has a surface under it.
	a.terrain = Render_Layer_Ground_Depth.None
	a.volume = true
	d.terrain = On_Terrain_Flat{}
	expect_log(
		t,
		only(scene_frame(&scene), "4", "Translucent"),
		"4 drawn",
		"Translucent a at 3, depth above 3, opaque above 3",
		"4 drawn",
		"Translucent b at 2, depth above 3, opaque above 3",
		"Translucent c at 1, depth above 3, opaque above 3",
		"Translucent d at 0, depth above 3, opaque above 3",
	)
	a.draws_on_ground = true
	expect_log(
		t,
		only(scene_frame(&scene), "4", "8", "Translucent"),
		"4 drawn",
		"Translucent a at 3, depth above 3, opaque above 3",
		"4 drawn",
		"Translucent b at 2, depth above 3, opaque above 3",
		"Translucent c at 1, depth above 3, opaque above 3",
		"Translucent d at 0, depth above 3, opaque above 3",
	)
	// Without a surface, a 3D layer needs no depth drawn before it.
	a.draws_on_ground = false
	b.terrain = On_Terrain_Flat{}
	testing.expect_value(t, only(scene_frame(&scene), "4"), "")
	b.terrain = On_Terrain_Drapes{}
	// A routed layer that drapes draws in its target, and starts no stack.
	a.draws_on_ground = false
	a.volume = false
	d.terrain = On_Terrain_Drapes{}
	route(&scene, {"x"}, nil, {{1, 0}})
	expect_log(
		t,
		only(scene_frame(&scene), "make", "remove", "pass shared", "pass main", "4", "Translucent"),
		"make a",
		"make b",
		"make c",
		"remove d",
		"pass shared target",
		"Translucent b at 0, depth above 0, opaque above 0",
		"pass main buffer",
		"Translucent a at 3, depth above 0, opaque above 0",
		"Translucent c at 1, depth above 0, opaque above 0",
		"4 drawn",
		"Translucent d at 0, depth above 0, opaque above 0",
	)
	// Unless it reads the target, which drapes it after all.
	b.reads = "x"
	expect_log(
		t,
		only(scene_frame(&scene), "make b", "remove b", "4", "Translucent"),
		"make b",
		"remove b",
		"Translucent a at 3, depth above 0, opaque above 0",
		"4 drawn",
		"Translucent b at 2, depth above 0, opaque above 0",
		"Translucent c at 1, depth above 0, opaque above 0",
		"4 drawn",
		"Translucent d at 0, depth above 0, opaque above 0",
	)
}

// Each input that the draws of every layer read moves the frame's epoch, once.
@(test)
port__render__renderer__each_draw_wide_input_moves_its_epoch :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	expect_moves :: proc(t: ^testing.T, scene: ^Scene, what: string, loc := #caller_location) {
		before := scene.epochs
		scene_frame(scene)
		testing.expectf(t, scene.epochs.base == before.base + 1, "%s", what, loc = loc)
		scene_frame(scene)
		testing.expectf(t, scene.epochs.base == before.base + 1, "%s, unchanged", what, loc = loc)
		testing.expect_value(t, scene.epochs.ground, before.ground, loc = loc)
		testing.expect_value(t, scene.epochs.shadow, before.shadow, loc = loc)
	}
	scene_frame(&scene)
	testing.expect(t, scene.with_depth)
	view_destroy(&scene.parameters.view)
	scene.parameters.view = view_of(true)
	expect_moves(t, &scene, "the view")
	renderer_set_pixel_ratio(&scene.renderer.renderer, 2.0)
	expect_moves(t, &scene, "the pixel ratio")
	scene.parameters.camera_moving = true
	expect_moves(t, &scene, "a moving camera")
	scene.renderer.window_attachments = true
	expect_moves(t, &scene, "a window's depth")
	testing.expect(t, !scene.with_depth)
	target := mln_gfx.offscreen_target_make({128, 128})
	mln_gfx.frame_target_tear_down(&scene.renderer.target.frame_target, &scene.renderer.gpu.gpu)
	scene.renderer.target = target
	expect_moves(t, &scene, "the frame's size")
	(&scene.renderer.renderer.orchestrator.draw_frame_state.?).terrain = true
	expect_moves(t, &scene, "terrain")
}

// The frustum's offset insets the scissor by device pixels on each side.
@(test)
port__render__renderer__the_scissor_is_inset_on_each_side_in_device_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {SIDE, SIDE}) == nil)
	offset := Edge_Insets {
		top    = 10.0,
		left   = 20.0,
		bottom = 30.0,
		right  = 45.0,
	}
	transform_set_frustum_offset(&transform, &offset)
	view_destroy(&scene.parameters.view)
	scene.parameters.view = view_clone(&transform.state.view)
	renderer_set_pixel_ratio(&scene.renderer.renderer, 1.5)
	scene_frame(&scene)
	left, right := offset.left * 1.5, (offset.left + offset.right) * 1.5
	testing.expect_value(
		t,
		scene.scissor,
		mln_gfx.Scissor {
			x = support.saturating_cast(u32, left),
			y = support.saturating_cast(u32, offset.top * 1.5),
			width = SIDE - support.saturating_cast(u32, right),
			height = SIDE - support.saturating_cast(u32, (offset.top + offset.bottom) * 1.5),
		},
	)
}

// What a renderer reports of its frames, in order, and their stats.
@(test)
port__render__renderer__frames_report_the_map_started_once_and_finished_when_full :: proc(t: ^testing.T) {
	testkit.begin(t)
	kinds :: proc(events: []Renderer_Event) -> string {
		b := strings.builder_make(context.temp_allocator)
		for &event in events {
			#partial switch &e in event {
			case Renderer_Event_Render_Map_Started:
				strings.write_string(&b, "map started; ")
			case Renderer_Event_Render_Frame_Started:
				strings.write_string(&b, "started; ")
			case Renderer_Event_Render_Frame_Finished:
				fmt.sbprintf(&b, "%v; ", e.mode)
			case Renderer_Event_Render_Map_Finished:
				strings.write_string(&b, "map finished; ")
			}
		}
		return strings.to_string(b)
	}
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({SIDE, SIDE}, &pool_)
	defer test_renderer_destroy(&renderer)
	update_ := support.arc_create(
		update_parameters(mln_style.shared_style_create(style_of(STYLE)), view_of(), .Continuous),
		update_parameters_destroy,
	)
	defer support.arc_release(update_)
	frame :: proc(
		renderer: ^Test_Renderer,
		update_: ^Update_Parameters,
	) -> (
		text: string,
		stats: mln_gfx.Rendering_Stats,
	) {
		events := test_renderer_frame(renderer, update_)
		defer test_renderer_events_destroy(events)
		return kinds(events[:]), finished_of(events[:]).stats.rendering_stats
	}
	text, stats := frame(&renderer, update_)
	testing.expect_value(t, text, "map started; started; Partial; ")
	testing.expect_value(t, stats.num_frames, 1)
	text, _ = frame(&renderer, update_)
	testing.expect_value(t, text, "started; Partial; ")
	for !strings.contains(text, "Full") {
		pool_run_all(&pool_)
		text, _ = frame(&renderer, update_)
	}
	testing.expect_value(t, text, "started; Full; map finished; ")
	text, stats = frame(&renderer, update_)
	testing.expect_value(t, text, "started; Full; ")
	drawn := stats.num_draw_calls
	testing.expect(t, drawn > 0)
	next: mln_gfx.Rendering_Stats
	began := mln_style.clock_now(nil)
	_, next = frame(&renderer, update_)
	whole := time.duration_seconds(time.tick_diff(began, mln_style.clock_now(nil)))
	testing.expect_value(t, next.num_draw_calls, drawn)
	testing.expect_value(t, next.num_frames, stats.num_frames + 1)
	testing.expect_value(t, next.num_frame_buffers, 1) // An offscreen frame is read back.
	testing.expect(t, next.rendering_time > 0 && next.encoding_time > 0)
	testing.expect(t, next.rendering_time + next.encoding_time <= whole, "the two don't overlap")
	timings := renderer.renderer.encoder.timings
	testing.expect(t, timings.sources > 0)
	testing.expect(t, timings.symbols > 0)
	testing.expect(t, timings.layers > 0)
	testing.expect(t, timings.upload > 0)
	testing.expect(t, timings.draw > 0)
	// Its map finishes again after a frame that lacked something.
	support.arc_release(update_)
	update_ = support.arc_create(
		update_parameters(mln_style.shared_style_create(style_of(TERRAIN)), view_of(), .Continuous),
		update_parameters_destroy,
	)
	text, _ = frame(&renderer, update_)
	testing.expect_value(t, text, "started; Partial; ")
}

// The events of a renderer without a queue, which it buffers where asked to and
// hands to the queue it gets.
@(test)
port__render__renderer__buffered_events_go_to_the_queue_it_gets :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({SIDE, SIDE}, &pool_)
	defer test_renderer_destroy(&renderer)
	renderer_set_event_queue(&renderer.renderer, nil)
	update_ := support.arc_create(
		update_parameters(mln_style.shared_style_create(style_of(STYLE)), view_of(), .Continuous),
		update_parameters_destroy,
	)
	defer support.arc_release(update_)
	test_renderer_events_destroy(test_renderer_frame(&renderer, update_)) // Nobody keeps its events.
	renderer_set_event_buffering(&renderer.renderer, true)
	test_renderer_events_destroy(test_renderer_frame(&renderer, update_))
	taken := renderer_take_events(&renderer.renderer)
	testing.expect(t, len(taken) >= 2)
	test_renderer_events_destroy(taken)
	taken = renderer_take_events(&renderer.renderer)
	testing.expect_value(t, len(taken), 0)
	test_renderer_events_destroy(taken)
	test_renderer_events_destroy(test_renderer_frame(&renderer, update_))
	renderer_set_event_queue(&renderer.renderer, event_queue_clone(&renderer.events))
	queued := event_queue_take(&renderer.events)
	testing.expect(t, len(queued) >= 2)
	test_renderer_events_destroy(queued)
	taken = renderer_take_events(&renderer.renderer)
	testing.expect_value(t, len(taken), 0)
	test_renderer_events_destroy(taken)
}

// Draws a frame that the GPU draws but doesn't submit, and returns its events.
scene_unsubmitted :: proc(scene: ^Scene, during: proc(scene: ^Scene)) -> [dynamic]Renderer_Event {
	renderer, gpu, target := &scene.renderer.renderer, &scene.renderer.gpu.gpu, &scene.renderer.target.frame_target
	update_ := support.arc_create(update_parameters_clone(&scene.parameters), update_parameters_destroy)
	defer support.arc_release(update_)
	frame, updated := renderer_update(renderer, gpu, update_)
	fmt.assertf(updated, "a continuous map's frame")
	image, begun := mln_gfx.frame_target_begin_frame(target, gpu)
	fmt.assertf(begun, "the frame's image")
	drawn := renderer_render(renderer, gpu, &image, frame)
	during(scene)
	_, _ = mln_gfx.frame_target_end_frame(target, gpu)
	renderer_finish_frame(renderer, gpu, drawn, {}, mln_gfx.error_failed("the device went"))
	return event_queue_take(&scene.renderer.events)
}

// After a frame that wasn't submitted, the next one draws again what that one
// drew, and the frame's event has the error.
@(test)
port__render__renderer__a_frame_after_a_failed_submission_draws_everything_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, TERRAIN, view_of(), tiles = sea_level_dem())
	defer scene_close(&scene)
	scene.probes[0].terrain = On_Terrain_Drapes{}
	scene_frame(&scene)
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")
	before := scene.epochs
	context_ := &scene.renderer.renderer.encoder.context_
	writes := context_.device.write_failure_epoch

	@(thread_local)
	target: Target
	target = target_make(context_, {4, 4}, .Unsigned_Byte, mln_gfx.RGBA_TRANSPARENT)
	defer target_destroy(&target)
	write :: proc(scene: ^Scene) {
		context_ := &scene.renderer.renderer.encoder.context_
		draw_context_declare_target(context_, &target)
		draw_context_target(context_, &target).drawn = true
	}
	events := scene_unsubmitted(&scene, write)
	finished := finished_of(events[:])
	text := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&text, finished.error)
	testing.expect_value(t, strings.to_string(text), "the device went")
	testing.expect_value(t, finished.stats.rendering_stats.num_frame_buffers, 0)
	test_renderer_events_destroy(events)
	testing.expect(t, !draw_context_target(context_, &target).holds)
	testing.expect_value(t, context_.device.write_failure_epoch, writes + 1)

	log := scene_frame(&scene)
	testing.expect(t, strings.contains(log, "pass drape"))
	testing.expect(t, scene.epochs.base > before.base)
	testing.expect_value(t, context_.device.write_failure_epoch, writes + 1)
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")

	// A frame that is submitted keeps what it drew into its targets.
	write(&scene)
	scene_frame(&scene)
	testing.expect(t, draw_context_target(context_, &target).holds)
}

// The work after the GPU of a renderer runs as finished once the GPU is, with an
// update and a tear-down, and as lost with its context.
@(test)
port__render__renderer__work_after_the_gpu_ends_with_the_frame_or_the_context :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	renderer, gpu := &scene.renderer.renderer, &scene.renderer.gpu
	ends := make([dynamic]Gpu_End)
	defer delete(ends)
	push :: proc(renderer: ^Renderer, ends: ^[dynamic]Gpu_End) {
		handle := &renderer.encoder.context_.after_gpu.handle
		after_gpu_push(handle, support.task_make(ends, proc(ends: ^^[dynamic]Gpu_End, end: Gpu_End) {
				append(ends^, end)
			}))
	}
	push(renderer, &ends)
	flushes := gpu.flushes
	scene_frame(&scene)
	testing.expect(t, slice.equal(ends[:], []Gpu_End{.Finished}))
	testing.expect(t, gpu.flushes > flushes)

	push(renderer, &ends)
	renderer_clear_data(renderer, &gpu.gpu)
	testing.expect(t, slice.equal(ends[:], []Gpu_End{.Finished, .Finished}))

	flushes = gpu.flushes
	renderer_reduce_memory_use(renderer, &gpu.gpu)
	testing.expect_value(t, gpu.flushes, flushes + 1)

	scene_frame(&scene)
	testing.expect_value(t, len(renderer.orchestrator.layers), 4)
	push(renderer, &ends)
	renderer_lose_context(renderer)
	testing.expect(t, slice.equal(ends[:], []Gpu_End{.Finished, .Finished, .Lost}))
	testing.expect_value(t, len(renderer.orchestrator.layers), 0)

	push(renderer, &ends)
	stats := renderer_tear_down(renderer^, &gpu.gpu)
	renderer^ = {}
	testing.expect(t, slice.equal(ends[:], []Gpu_End{.Finished, .Finished, .Lost, .Finished}))
	testing.expect_value(t, stats.num_buffers, 0)
	testing.expect_value(t, stats.num_active_textures, 0)
}

// `ready`, `terrain` and the message of a frame's sources, for a video that has
// no frame yet, one, and none to come.
@(test)
port__render__renderer__a_videos_frames_keep_the_sources_waiting_or_draw_the_drapes_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	style, _ := strings.replace_all(
		TERRAIN,
		`"sources": {`,
		`"sources": {"video": {"type": "image", "coordinates": [[0, 1], [1, 1], [1, 0], [0, 0]]},`,
		context.temp_allocator,
	)
	style, _ = strings.replace_all(
		style,
		`"layers": [`,
		`"layers": [{"id": "video", "type": "raster", "source": "video"}, `,
		context.temp_allocator,
	)
	scene_open(&scene, style, view_of(), tiles = sea_level_dem())
	defer scene_close(&scene)
	scene.probes[0].terrain = On_Terrain_Drapes{}
	frame :: proc() -> mln_style.Premultiplied_Image {
		return mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
	}
	images := make(Image_Frames)
	images[strings.clone("video")] = shared_image_frame_create(frame())
	support.arc_release(scene.parameters.image_source_frames)
	scene.parameters.image_source_frames = shared_image_frames_create(images)
	scene_frame(&scene)
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")

	renderer, gpu := &scene.renderer.renderer, &scene.renderer.gpu.gpu
	orchestrator, context_ := &renderer.orchestrator, &renderer.encoder.context_
	image, _ := &render_orchestrator_render_source(orchestrator, "video").(Render_Image_Source)
	testing.expect(t, image.tile != nil && image.base.enabled)
	slot := frame_slot_create()
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	defer frame_sink_destroy(&sink)
	image.video = new_clone(video_texture_make(slot, image.allocator), image.allocator)
	testing.expect(t, !render_orchestrator_upload_sources(orchestrator, gpu, context_, true), "a pending video")

	frame_sink_push(&sink, Video_Frame{size = {2, 2}, pixels = Video_Pixels_Image{Image_Frame(frame())}})
	testing.expect(t, render_orchestrator_upload_sources(orchestrator, gpu, context_, true), "a frame")
	testing.expect(t, strings.contains(scene_frame(&scene), "pass drape"))

	frame_sink_fail(&sink, "no decoder")
	testing.expect(t, image.video == nil) // The source plays no video.
	image.video = new_clone(video_texture_make(support.arc_clone(slot), image.allocator), image.allocator)
	testing.expect(t, render_orchestrator_upload_sources(orchestrator, gpu, context_, false))
	testing.expect_value(t, resources_device_take_failure(&context_.device), nil)
	testing.expect(t, render_orchestrator_upload_sources(orchestrator, gpu, context_, true))
	message, failed := resources_device_take_failure(&context_.device).?
	testing.expect(t, failed)
	testing.expect_value(t, message, `Source "video" failed: no decoder`)
	video_texture_destroy(image.video)
	free(image.video, image.allocator)
	image.video = nil

	// A frame that waits for the video doesn't show the whole map.
	scene.parameters.elevation = elevation_retain(&orchestrator.terrain.elevation.elevation)
	update_ := support.arc_create(update_parameters_clone(&scene.parameters), update_parameters_destroy)
	defer support.arc_release(update_)
	target := &scene.renderer.target.frame_target
	for pending in ([2]bool{false, true}) {
		shown, updated := renderer_update(renderer, gpu, update_)
		testing.expect(t, updated)
		if pending {
			image.video = new_clone(video_texture_make(frame_slot_create(), image.allocator), image.allocator)
		}
		target_image, _ := mln_gfx.frame_target_begin_frame(target, gpu)
		drawn := renderer_render(renderer, gpu, &target_image, shown)
		handoff, handoff_err := mln_gfx.frame_target_end_frame(target, gpu)
		renderer_finish_frame(renderer, gpu, drawn, handoff, handoff_err)
		events := event_queue_take(&scene.renderer.events)
		testing.expect_value(t, finished_of(events[:]).mode, Render_Mode.Partial if pending else .Full)
		test_renderer_events_destroy(events)
	}

	image.base.enabled = false
	testing.expect(t, render_orchestrator_upload_sources(orchestrator, gpu, context_, true))
	testing.expect_value(t, resources_device_take_failure(&context_.device), nil)
}

// The features that a query of the frame's center finds, as `<layer> <id>`.
found :: proc(scene: ^Scene, options: ^Rendered_Query_Options) -> string {
	center := Screen_Coordinate{f64(SIDE) / 2 + 3, f64(SIDE) / 2 + 3}
	features, err := renderer_query_rendered_features_at_point(&scene.renderer.renderer, &center, options)
	fmt.assertf(err == nil, "the query")
	b := strings.builder_make(context.temp_allocator)
	for &feature in features {
		if strings.builder_len(b) > 0 {
			strings.write_string(&b, ", ")
		}
		fmt.sbprintf(&b, "%s %s", feature.source, feature.layer)
		if id, ok := feature.id.(u64); ok {
			fmt.sbprintf(&b, " %d", id)
		}
		tile_feature_destroy(&feature)
	}
	delete(features)
	return strings.to_string(b)
}

// Free it with `rendered_query_options_destroy`.
options_of :: proc(filter: string, layer_ids: ..string) -> Rendered_Query_Options {
	ids: Maybe([dynamic]string)
	if len(layer_ids) > 0 {
		list := make([dynamic]string)
		for id in layer_ids {
			append(&list, strings.clone(id))
		}
		ids = list
	}
	if filter == "" {
		return rendered_query_options_make(ids, nil)
	}
	value, json_err := serde_json.from_str(filter)
	defer serde_json.value_destroy(&value)
	fmt.assertf(json_err == nil, "the filter's JSON")
	convertible := mln_style.convertible_from_t(&value)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	converted, ok := mln_style.convert_filter(&convertible, functions, &error)
	fmt.assertf(ok, "the filter")
	return rendered_query_options_make(ids, converted)
}

// Results go from the topmost layer down, a 3D layer's at the place of the
// lowest 3D layer they are nearer than, and what a layer hits of its own after
// what it hits of its tiles.
@(test)
port__render__renderer__a_query_finds_3d_features_nearest_first_and_others_top_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	a, b, c, d := scene.probes[0], scene.probes[1], scene.probes[2], scene.probes[3]
	all := Rendered_Query_Options{}
	testing.expect_value(t, found(&scene, &all), "")
	a.hit = Hit_In_Place{}
	b.hit = Hit_In_Place{}
	c.hit = Hit_In_Place{}
	d.hit = Hit_In_Place{}
	testing.expect_value(t, found(&scene, &all), "shapes d, shapes c, shapes b, shapes a")
	b.volume = true
	d.volume = true
	b.hit = 5.0
	d.hit = 9.0
	testing.expect_value(t, found(&scene, &all), "shapes c, shapes b, shapes d, shapes a")
	d.hit = 4.0
	testing.expect_value(t, found(&scene, &all), "shapes d, shapes c, shapes b, shapes a")
	// Those as near as each other in their layers' order, and those at no
	// distance last.
	d.hit = 5.0
	testing.expect_value(t, found(&scene, &all), "shapes d, shapes c, shapes b, shapes a")
	b.frame_hits = 1
	d.frame_hits = 2
	testing.expect_value(
		t,
		found(&scene, &all),
		"shapes d, shapes c, shapes b, shapes d 0, shapes d 1, shapes b 0, shapes a",
	)
	d.frame_hits = 0
	b.frame_hits = 0
	// Only the layers asked for, once each, that draw at the zoom.
	some := options_of("", "a", "c", "gone", "a")
	testing.expect_value(t, found(&scene, &some), "shapes c, shapes a")
	rendered_query_options_destroy(&some)
	none := options_of("", "gone")
	testing.expect_value(t, found(&scene, &none), "")
	rendered_query_options_destroy(&none)
	restyle(&scene, mln_style.Edit_Set_Layer_Zoom_Range{layer = strings.clone("c"), min = 5.0, max = 9.0})
	restyle(&scene, mln_style.Edit_Set_Layer_Visibility{layer = strings.clone("a"), visibility = .None})
	scene_frame(&scene)
	testing.expect_value(t, found(&scene, &all), "shapes d, shapes b")
}

// Over terrain, the layers that drape are hit where the line of sight meets the
// ground, those that stand on it anywhere in a tile, those that draw in 3D along
// the line, and flat ones as on a flat map.
@(test)
port__render__renderer__a_query_over_terrain_hits_each_kind_of_layer_its_way :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, TERRAIN, view_of(), tiles = sea_level_dem())
	defer scene_close(&scene)
	scene.probes[0].terrain = On_Terrain_Drapes{}
	scene.probes[2].terrain = Render_Layer_Ground_Depth.None
	scene.probes[3].terrain = Render_Layer_Ground_Depth.None
	scene.probes[3].volume = true
	scene_frame(&scene)
	scene_begin(&scene)
	all := Rendered_Query_Options{}
	testing.expect_value(t, found(&scene, &all), "")
	lines := strings.split_lines(only(strings.to_string(scene.log), "hit"), context.temp_allocator)
	slice.sort(lines)
	expect_log(
		t,
		strings.join(lines, "\n", context.temp_allocator),
		"hit a at 1, ground true, whole tile false",
		"hit b at 1, ground false, whole tile false",
		"hit c at 1, ground true, whole tile true",
		"hit c at 1, ground true, whole tile true",
		"hit c at 1, ground true, whole tile true",
		"hit c at 1, ground true, whole tile true",
		"hit d at 2, ground true, whole tile false",
		"hit frame a, ground true",
		"hit frame b, ground true",
		"hit frame c, ground true",
		"hit frame d, ground true",
	)

	// The sides of a box bend with the ground, so the query traces them.
	scene_begin(&scene)
	features, err := renderer_query_rendered_features_in_box(
		&scene.renderer.renderer,
		&{f64(SIDE) / 2 + 3, f64(SIDE) / 2 + 3},
		&{f64(SIDE) / 2 + 9, f64(SIDE) / 2 + 9},
		&all,
	)
	delete(features)
	testing.expect(t, err == nil)
	log := strings.to_string(scene.log)
	testing.expect(t, strings.contains(log, "hit b at "))
	testing.expect(t, !strings.contains(log, "hit b at 5,"))
}

// The query's filter takes what a layer hits of its own, too, read in a tile
// that holds it.
@(test)
port__render__renderer__a_querys_filter_reads_the_frames_hits_in_a_tile_of_theirs :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	scene.probes[1].frame_hits = 3
	scene.probes[2].frame_hits = 1
	odd := options_of(`["==", ["id"], 1]`)
	testing.expect_value(t, found(&scene, &odd), "shapes b 1")
	rendered_query_options_destroy(&odd)
	within := options_of(
		`["within", {"type": "Polygon", "coordinates": [[[0, 0], [20, 0], [20, 20], [0, 20], [0, 0]]]}]`,
	)
	testing.expect_value(t, found(&scene, &within), "shapes c 0, shapes b 0, shapes b 1, shapes b 2")
	rendered_query_options_destroy(&within)
}

// Five labels, of which the last two are in one tile.
SYMBOLS :: `"sources": {"shapes": {"type": "geojson", "data": {"type": "FeatureCollection", "features": [
        {"type": "Feature", "id": 1, "properties": {}, "geometry": {"type": "Point", "coordinates": [-45, 45]}},
        {"type": "Feature", "id": 2, "properties": {}, "geometry": {"type": "Point", "coordinates": [45, 45]}},
        {"type": "Feature", "id": 3, "properties": {}, "geometry": {"type": "Point", "coordinates": [-45, -45]}},
        {"type": "Feature", "id": 4, "properties": {}, "geometry": {"type": "Point", "coordinates": [45, -45]}},
        {"type": "Feature", "id": 5, "properties": {}, "geometry": {"type": "Point", "coordinates": [50, -50]}}
      ]}},
      "dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "tileSize": 256, "maxzoom": 10}},
      "layers": [{"id": "dots", "type": "circle", "source": "shapes"},
                 {"id": "labels", "type": "symbol", "source": "shapes"}]}`

// Starts over the placement's collision index, which is empty until a layer's
// tiles have symbols to place.
open_placement :: proc(scene: ^Scene) {
	collisions := &scene.renderer.renderer.orchestrator.placements.controller.placement.collision_index
	collision_index_destroy(collisions)
	collisions^ = collision_index_make(&scene.parameters.view, .Continuous)
}

// Places the feature `index` of `tile` at the view's center, as the bucket of
// `record` does, whose features draw in `order` if it sorts them. `height` is
// the label's over the ground, where it stands on it.
place :: proc(
	scene: ^Scene,
	record: u32,
	tile: Unwrapped_Tile_ID,
	index: int,
	order: []int = nil,
	height: Maybe(f64) = nil,
) {
	orchestrator := &scene.renderer.renderer.orchestrator
	collisions := &orchestrator.placements.controller.placement.collision_index
	center := f32(SIDE) / 2 + collisions.viewport_padding
	feature := Indexed_Subfeature {
		index             = index,
		source_layer_name = support.shared_string_create(""),
		bucket_leader_id  = support.shared_string_create("labels"),
		sort_index        = index,
	}
	defer indexed_subfeature_destroy(&feature)
	stands_at: Maybe(Item_Stands_At)
	if meters, stands := height.?; stands {
		stands_at = Item_Stands_At{{8000, 8000}, meters}
	}
	collision_index_insert(
		collisions,
		[]Maybe(Shape){Shape(Grid_Aabb{min = {center - 9, center - 9}, max = {center + 9, center + 9}})},
		&Item{feature = &feature, record = record, overlap = .Never, stands_at = stands_at},
		COLLISION_GROUP_ALL,
	)
	query_data :: proc(scene: ^Scene, record: u32, place: Unwrapped_Tile_ID) -> Retained_Query_Data {
		tiles := render_orchestrator_source_tiles(&scene.renderer.renderer.orchestrator, "shapes")
		it := source_tiles_rendered(tiles)
		for tile in source_tiles_rendered_next(&it) {
			if tile.id.canonical != place.canonical {
				continue
			}
			contents, _ := source_tiles_contents_at(tiles, tile.tile.id, tile.slot).(^Geometry_Contents)
			key, _ := render_source_tiles(
				render_orchestrator_render_source(&scene.renderer.renderer.orchestrator, "shapes"),
			)
			return {
				bucket_instance_id = record,
				feature_index = support.arc_clone(contents.result.feature_index),
				tile_id = overscaled_tile_id_make(2, place.wrap, place.canonical),
				source = key,
			}
		}
		fmt.panicf("no tile %v", place)
	}
	if !collision_index_retains(collisions, record) {
		collision_index_retain(collisions, record, query_data(scene, record, tile))
	}
	if order != nil {
		sorted := support.shared_slice_from_dynamic(slice.clone_to_dynamic(order), nil)
		defer support.arc_release(sorted)
		collision_index_set_query_order(collisions, record, sorted)
	}
}

// The labels that a query finds, by the order of their tiles and of each
// bucket's draws, with their state.
@(test)
port__render__renderer__a_query_finds_labels_in_the_order_of_their_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, `{"version": 8, "transition": {"duration": 0}, ` + SYMBOLS, view_of())
	defer scene_close(&scene)
	tile :: proc(x, y: u32, wrap: i16 = 0) -> Unwrapped_Tile_ID {
		return {wrap = wrap, canonical = {z = 2, x = x, y = y}}
	}
	open_placement(&scene)
	all := Rendered_Query_Options{}
	place(&scene, 9, tile(2, 2), 0, {1, 0})
	place(&scene, 9, tile(2, 2), 1)
	place(&scene, 8, tile(1, 2), 0)
	place(&scene, 7, tile(1, 1, 1), 0)
	place(&scene, 6, tile(2, 1), 0)
	place(&scene, 5, tile(1, 1), 0)
	testing.expect_value(
		t,
		found(&scene, &all),
		"shapes labels 1, shapes labels 2, shapes labels 1, shapes labels 3, shapes labels 4, shapes labels 5",
	)
	three := options_of(`["==", ["id"], 3]`, "labels")
	testing.expect_value(t, found(&scene, &three), "shapes labels 3")
	rendered_query_options_destroy(&three)
	dots := options_of("", "dots")
	testing.expect_value(t, found(&scene, &dots), "")
	rendered_query_options_destroy(&dots)

	state := mln_style.value_object_make()
	defer mln_style.sorted_map_destroy(&state)
	_, _ = mln_style.sorted_map_insert(&state, strings.clone("hover"), mln_style.Feature_Value(true))
	renderer_set_feature_state(&scene.renderer.renderer, "shapes", nil, "2", &state)
	center := Screen_Coordinate{f64(SIDE) / 2, f64(SIDE) / 2}
	features, err := renderer_query_rendered_features_at_point(&scene.renderer.renderer, &center, &all)
	testing.expect(t, err == nil && len(features) == 6)
	for &feature, i in features {
		testing.expect_value(t, mln_style.sorted_map_len(&feature.state), 1 if i == 1 else 0)
		tile_feature_destroy(&feature)
	}
	delete(features)
}

// Over terrain, a label under the ground is not found.
@(test)
port__render__renderer__a_query_finds_no_label_that_the_ground_hides :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(
		&scene,
		`{"version": 8, "transition": {"duration": 0}, "terrain": {"source": "dem"}, ` + SYMBOLS,
		view_of(),
		tiles = sea_level_dem(),
	)
	defer scene_close(&scene)
	open_placement(&scene)
	all := Rendered_Query_Options{}
	hidden := Unwrapped_Tile_ID {
		wrap = 0,
		canonical = {z = 2, x = 1, y = 1},
	}
	place(&scene, 1, hidden, 0, height = -500000)
	testing.expect_value(t, found(&scene, &all), "")
	place(&scene, 1, hidden, 0, height = 1000)
	testing.expect_value(t, found(&scene, &all), "shapes labels 1")
}

// Every pipeline that the layers of a flat frame draw with was prepared before
// its passes: those of the layers under a 3D one, which test no depth, too.
@(test)
port__render__renderer__the_passes_make_no_pipeline_that_was_not_prepared :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	style, _ := strings.replace_all(
		STYLE,
		`"id": "c", "type": "fill"`,
		`"id": "c", "type": "fill-extrusion"`,
		context.temp_allocator,
	)
	style, _ = strings.replace_all(
		style,
		`"id": "a", "type": "fill"`,
		`"id": "a", "type": "fill", "paint": {"fill-layer-opacity": 0.5}`,
		context.temp_allocator,
	)
	scene_open(&scene, style, view_of())
	defer scene_close(&scene)
	testing.expect_value(t, unprepared_pipelines(&scene.renderer.gpu), 0)
}

// How many of the pipelines that the GPU made weren't prepared before.
unprepared_pipelines :: proc(fake: ^Fake_Gpu) -> int {
	created, unprepared := 0, 0
	calls := fake.shader_calls[:]
	for &call in calls {
		made := (&call.(Shader_Call_Create_Pipeline)) or_continue
		created += 1
		prepared := false
		for &other in calls {
			if key, ok := &other.(Shader_Call_Prepare_Pipeline); ok {
				prepared ||= mln_gfx.pipeline_key_equal((^mln_gfx.Pipeline_Key)(made), (^mln_gfx.Pipeline_Key)(key))
			}
		}
		unprepared += 0 if prepared else 1
	}
	fmt.assertf(created >= 2, "the frames made pipelines")
	return unprepared
}

// The pipelines of the masks that a group clips to are prepared too, for the
// frame's targets.
@(test)
port__render__renderer__the_masks_of_a_group_are_prepared :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	prepared :: proc(scene: ^Scene) -> int {
		count := 0
		for call in scene.renderer.gpu.shader_calls {
			_, ok := call.(Shader_Call_Prepare_Pipeline)
			count += int(ok)
		}
		return count
	}
	scene_frame(&scene)
	before := prepared(&scene)
	append(&scene.probes[0].groups[0].stencil_tiles, Unwrapped_Tile_ID{wrap = 0, canonical = {z = 2, x = 1, y = 1}})
	scene_frame(&scene)
	testing.expect_value(t, prepared(&scene), before + 1)
}

// A composited group draws into a texture of the renderer's own format, whose
// pipelines are prepared where the frame's differs, its masks' too.
@(test)
port__render__renderer__a_composited_groups_pipelines_are_prepared_for_its_own_format :: proc(t: ^testing.T) {
	testkit.begin(t)
	style, _ := strings.replace_all(
		STYLE,
		`"id": "a", "type": "fill"`,
		`"id": "a", "type": "fill", "paint": {"fill-layer-opacity": 0.5}`,
		context.temp_allocator,
	)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({SIDE, SIDE}, &pool_)
	defer test_renderer_destroy(&renderer)
	update_ := support.arc_create(
		update_parameters(mln_style.shared_style_create(style_of(style)), view_of(), .Continuous),
		update_parameters_destroy,
	)
	defer support.arc_release(update_)
	frame :: proc(renderer: ^Test_Renderer, update_: ^Update_Parameters) -> Render_Mode {
		gpu, target := &renderer.gpu.gpu, &renderer.target.frame_target
		frame, updated := renderer_update(&renderer.renderer, gpu, update_)
		fmt.assertf(updated, "a frame")
		image, _ := mln_gfx.frame_target_begin_frame(target, gpu)
		image.targets.color = .Bgra8_Unorm
		drawn := renderer_render(&renderer.renderer, gpu, &image, frame)
		handoff, handoff_err := mln_gfx.frame_target_end_frame(target, gpu)
		renderer_finish_frame(&renderer.renderer, gpu, drawn, handoff, handoff_err)
		events := event_queue_take(&renderer.events)
		defer test_renderer_events_destroy(events)
		return finished_of(events[:]).mode
	}
	for frame(&renderer, update_) != .Full {
		pool_run_all(&pool_)
	}
	testing.expect_value(t, unprepared_pipelines(&renderer.gpu), 0)
	// Its draws clip to a tile from now on.
	Clipped :: struct {
		vtable: Render_Layer_VTable,
		inner:  ^Render_Layer_VTable, // Borrowed: static.
	}
	layer := renderer.renderer.orchestrator.layers[0]
	clipped := Clipped{layer.vtable^, layer.vtable}
	clipped.vtable.draw_groups = proc(self: ^Render_Layer) -> []Group {
		groups := container_of(self.vtable, Clipped, "vtable").inner.draw_groups(self)
		for &group in groups {
			if len(group.stencil_tiles) == 0 {
				tile := Unwrapped_Tile_ID {
					wrap = 0,
					canonical = {z = 2, x = 1, y = 1},
				}
				append(&group.stencil_tiles, tile)
			}
		}
		return groups
	}
	layer.vtable = &clipped.vtable
	defer layer.vtable = clipped.inner
	made := len(renderer.renderer.encoder.clip_masks.pipelines)
	frame(&renderer, update_)
	// The group has no draws in the opaque pass, so its masks draw in its own alone.
	pipelines := renderer.renderer.encoder.clip_masks.pipelines[made:]
	testing.expect_value(t, len(pipelines), 1)
	testing.expect_value(t, pipelines[0].formats.color, mln_gfx.Texture_Format.Rgba8_Unorm)
	testing.expect_value(t, unprepared_pipelines(&renderer.gpu), 0)
}

// A dynamic style image that a drape samples draws the drapes again with each
// frame it gets.
@(test)
port__render__renderer__a_style_images_new_frame_draws_the_drapes_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, TERRAIN, view_of(), tiles = sea_level_dem())
	defer scene_close(&scene)
	scene.probes[0].terrain = On_Terrain_Drapes{}
	scene_frame(&scene)
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")

	renderer, gpu := &scene.renderer.renderer, &scene.renderer.gpu.gpu
	context_ := &renderer.encoder.context_
	images := image_store_default()
	defer image_store_destroy(&images)
	size := mln_style.Size{2, 2}
	image, err := mln_style.style_image_make(strings.clone("dynamic"), size, 1, false, {}, {}, nil, nil, nil)
	testing.expectf(t, err == nil, "an image: %v", err)
	image_store_add_image(&images, support.arc_create(image, mln_style.style_image_destroy))
	// The atlas's upload reads the orchestrator's images.
	upload :: proc(scene: ^Scene, images: ^Image_Store) {
		orchestrator := &scene.renderer.renderer.orchestrator
		store := &orchestrator.tile_store.ctx.images
		store^, images^ = images^, store^
		defer store^, images^ = images^, store^
		render_orchestrator_upload_atlas(
			orchestrator,
			&scene.renderer.gpu.gpu,
			&scene.renderer.renderer.encoder.context_,
		)
	}
	unchanged, _ := draw_context_style_image_texture(context_, gpu, &images, "dynamic")
	defer store_shared_destroy(&unchanged)
	upload(&scene, &images)
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")

	// That frame, whose style has no such image, forgot the texture.
	texture, ok := draw_context_style_image_texture(context_, gpu, &images, "dynamic")
	defer store_shared_destroy(&texture)
	testing.expect(t, ok, "a texture")
	frames := make(Image_Frames)
	frames[strings.clone("dynamic")] = shared_image_frame_create(
		Image_Frame(mln_style.bitmap_image_make(mln_style.Premultiplied, size)),
	)
	shared := shared_image_frames_create(frames)
	defer support.arc_release(shared)
	image_store_set_frames(&images, shared)
	upload(&scene, &images)
	testing.expect(t, strings.contains(scene_frame(&scene), "pass drape"))
	testing.expect_value(t, only(scene_frame(&scene), "pass"), "pass main buffer")
}

// The shadow map covers what a source's tiles raise above the ground, such as
// the heights of an expression, which no layer's own bounds tell.
@(test)
port__render__renderer__shadows_reach_to_the_content_of_the_layers_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	cast_shadows(&scene)
	scene.probes[1].casts_shadow = true
	scene_frame(&scene)
	epoch := scene.epochs.shadow
	scene_frame(&scene)
	testing.expect_value(t, scene.epochs.shadow, epoch)

	orchestrator := &scene.renderer.renderer.orchestrator
	source := render_orchestrator_source_tiles(orchestrator, "shapes")
	source.max_content_elevation = 5000.0
	scene_frame(&scene)
	testing.expect_value(t, source.max_content_elevation, 5000.0)
	testing.expect_value(t, scene.epochs.shadow, epoch + 1)
}

// A frame whose target keeps no alpha draws into a copy that does, where a draw
// blends by it.
@(test)
port__render__renderer__a_target_without_alpha_is_copied_for_the_draws_that_blend_by_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	context_, composite := &scene.renderer.renderer.encoder.context_, &scene.renderer.renderer.encoder.layer_composite
	// The style's own layer draws, not its probe.
	probe := scene.probes[0]
	layers := scene.renderer.renderer.orchestrator.layers[:]
	layers[0] = probe.inner
	defer layers[0] = &probe.render_layer
	scene.vtable.preserves_alpha = proc(gpu: ^mln_gfx.Gpu, color: mln_gfx.Texture_Id) -> bool {return false}
	scene_frame(&scene)
	testing.expect_value(t, layer_composite_frame_texture(composite), nil)
	blended := 0
	for &group in render_layer_draw_groups(probe.inner) {
		for &draw in group.draws {
			draw_context_mesh(context_, &draw.mesh).color_mode = mln_gfx.COLOR_MODE_DESTINATION_OVER
			blended += 1
		}
	}
	testing.expect(t, blended > 0, "the layer draws")
	scene_frame(&scene)
	testing.expect(t, layer_composite_frame_texture(composite) != nil, "no copy")
	scene.vtable.preserves_alpha = nil
	scene_frame(&scene)
	testing.expect_value(t, layer_composite_frame_texture(composite), nil)
}

// Above the horizon, the sky draws behind every layer's depth.
@(test)
port__render__renderer__the_sky_draws_behind_the_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_set_limits(&transform, camera_limits_widest()) == nil)
	testing.expect(t, transform_resize(&transform, {SIDE, SIDE}) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 2.0, pitch = 80.0})
	scene: Scene
	style, _ := strings.replace_all(STYLE, `"sources"`, `"sky": {}, "sources"`, context.temp_allocator)
	scene_open(&scene, style, view_clone(&transform.state.view))
	defer scene_close(&scene)
	log := scene_frame(&scene)
	testing.expect_value(t, only(log, "upload b"), "upload b") // The horizon shows.
	if !testing.expect_value(t, len(scene.drawn), 1) {
		return
	}
	depth := layer_depth_layout_sublayer_depth(scene.layout, 5, .L0)
	testing.expect(t, depth > layer_depth_layout_sublayer_depth(scene.layout, 4, .L0))
	range := scene.drawn[0].dynamic_.depth_range
	testing.expect_value(t, range.far, support.clamp_nan(depth, 0.0, 1.0))
}

// Over terrain whose surface draws, its depth is the planet's.
@(test)
port__render__renderer__a_globes_surface_stands_for_the_planets_depth :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	style, _ := strings.replace_all(
		TERRAIN,
		`"sources"`,
		`"sky": {"atmosphere-blend": 1}, "sources"`,
		context.temp_allocator,
	)
	scene_open(&scene, style, view_of(true), tiles = sea_level_dem())
	defer scene_close(&scene)
	scene.probes[0].terrain = On_Terrain_Drapes{}
	scene_frame(&scene)
	main_pass :: proc(scene: ^Scene) -> int {
		scene_frame(scene)
		drawn := 0
		passes := scene.renderer.gpu.passes[:]
		for draw in scene.renderer.gpu.scissors {
			if draw.pass_index == len(passes) - 1 {
				drawn += 1
			}
		}
		return drawn
	}
	tiles := len((&scene.renderer.renderer.orchestrator.terrain.cover.?).tiles)
	testing.expect_value(t, main_pass(&scene), tiles + 1) // The surface and atmosphere.
	scene.probes[0].terrain = On_Terrain_Flat{}
	testing.expect(t, main_pass(&scene) > 1) // The planet and atmosphere.
}

// What a stage of a frame let go of goes before the next stage makes more, and
// what the passes did with the end of the frame, or with the memory's.
@(test)
port__render__renderer__what_a_stage_released_goes_before_the_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	scene_frame(&scene)
	a := scene.probes[0]
	live := fake_gpu_live(&scene.renderer.gpu)
	a.drops = true
	scene_frame(&scene)
	testing.expect_value(t, scene.made, live)
	testing.expect_value(t, scene.uploaded, scene.made)
	testing.expect_value(t, scene.rendered, scene.uploaded)
	testing.expect_value(t, fake_gpu_live(&scene.renderer.gpu), live)
	drop_texture(a, &scene.renderer.gpu.gpu, &scene.renderer.renderer.encoder.context_, &scene.made)
	testing.expect_value(t, fake_gpu_live(&scene.renderer.gpu), live + 1)
	renderer_reduce_memory_use(&scene.renderer.renderer, &scene.renderer.gpu.gpu)
	testing.expect_value(t, fake_gpu_live(&scene.renderer.gpu), live)
}

// A frame whose pass doesn't end has the error, and the next draws again.
@(test)
port__render__renderer__a_frame_whose_pass_fails_reports_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	scene_frame(&scene)
	context_ := &scene.renderer.renderer.encoder.context_
	writes, base := context_.device.write_failure_epoch, scene.epochs.base
	scene.fails = true
	events := scene_events(&scene)
	text := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&text, finished_of(events[:]).error)
	test_renderer_events_destroy(events)
	testing.expectf(
		t,
		strings.has_prefix(strings.to_string(text), "Ending the frame's pass failed: ") &&
		strings.has_suffix(strings.to_string(text), "no room"),
		"%s",
		strings.to_string(text),
	)
	testing.expect_value(t, context_.device.write_failure_epoch, writes + 1)
	scene.fails = false
	scene_frame(&scene)
	testing.expect(t, scene.epochs.base > base)
}

// A layer that drapes asks for the next frame, as one of the map's own does; a
// tile map's layers ask for none.
@(test)
port__render__renderer__layers_ask_for_the_next_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, TERRAIN, view_of(), tiles = sea_level_dem())
	defer scene_close(&scene)
	repaints :: proc(scene: ^Scene) -> bool {
		events := scene_events(scene)
		defer test_renderer_events_destroy(events)
		_, now := finished_of(events[:]).repaint.(Repaint_Now)
		return now
	}
	b := scene.probes[1]
	testing.expect(t, !repaints(&scene))
	b.repaint = Repaint_Now{}
	testing.expect(t, repaints(&scene))
	b.terrain = On_Terrain_Drapes{}
	testing.expect(t, repaints(&scene))
	b.repaint = Repaint_Idle{}
	testing.expect(t, !repaints(&scene))
	// One that asks for it as it draws into a drape.
	b.terrain = On_Terrain_Flat{}
	testing.expect(t, !repaints(&scene))
	b.terrain = On_Terrain_Drapes{}
	b.repaints_drapes = true
	testing.expect(t, repaints(&scene))
	scene.parameters.mode = .Tile
	testing.expect(t, !repaints(&scene))
	b.terrain = On_Terrain_Flat{}
	testing.expect(t, !repaints(&scene))
}

// The host that reads the frame's depth finds it stored.
@(test)
port__render__renderer__a_kept_depth_is_stored :: proc(t: ^testing.T) {
	testkit.begin(t)
	for keeps in ([2]bool{false, true}) {
		scene: Scene
		style, _ := strings.replace_all(
			STYLE,
			`"id": "a", "type": "fill"`,
			`"id": "a", "type": "fill", "paint": {"fill-layer-blend": "multiply"}`,
			context.temp_allocator,
		)
		scene_open(&scene, style, view_of())
		defer scene_close(&scene)
		// The style's own layers draw.
		orchestrator := &scene.renderer.renderer.orchestrator
		for probe, i in scene.probes {
			orchestrator.layers[i] = probe.inner
		}
		defer for probe, i in scene.probes {
			orchestrator.layers[i] = &probe.render_layer
		}
		renderer, gpu, target := &scene.renderer.renderer, &scene.renderer.gpu.gpu, &scene.renderer.target.frame_target
		update_ := support.arc_create(update_parameters_clone(&scene.parameters), update_parameters_destroy)
		defer support.arc_release(update_)
		frame, updated := renderer_update(renderer, gpu, update_)
		testing.expect(t, updated)
		image, _ := mln_gfx.frame_target_begin_frame(target, gpu)
		image.keeps_depth = keeps
		image.depth_attachable_to_any_color = false
		scene_begin(&scene)
		drawn := renderer_render(renderer, gpu, &image, frame)
		handoff, handoff_err := mln_gfx.frame_target_end_frame(target, gpu)
		renderer_finish_frame(renderer, gpu, drawn, handoff, handoff_err)
		passes := scene.renderer.gpu.passes[scene.passes:]
		// The frame draws into the composite's texture, then copied, unless the
		// host reads the depth, which draws only with the frame's own color.
		last := passes[len(passes) - 1]
		testing.expect_value(t, last.depth_stencil != nil, keeps)
		resumed := last if keeps else passes[len(passes) - 2]
		testing.expect_value(t, resumed.label, "main buffer")
		depth, _ := resumed.depth_stencil.?
		testing.expect_value(t, depth.depth_store, mln_gfx.Store_Op.Store if keeps else .Discard)
		testing.expect_value(t, depth.texture == image.depth_stencil.?, keeps)
		testing.expect_value(t, unprepared_pipelines(&scene.renderer.gpu), 0)
	}
}

// A query answers from the tiles that arrived since the last frame.
@(test)
port__render__renderer__a_query_takes_in_the_tiles_that_arrived :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	scene_open(&scene, STYLE, view_of())
	defer scene_close(&scene)
	for probe in scene.probes {
		probe.hit = Hit_In_Place{}
	}
	all := Rendered_Query_Options{}
	none := options_of(`["==", ["get", "class"], "road"]`)
	defer rendered_query_options_destroy(&none)
	filter := mln_style.filter_clone(&none.filter.?)
	restyle(&scene, mln_style.Edit_Set_Layer_Filter{strings.clone("b"), filter})
	scene_frame(&scene)
	testing.expect_value(t, found(&scene, &all), "shapes d, shapes c, shapes b, shapes a")
	// The worker answers with the tiles' data, then with their layout.
	for _ in 0 ..< 2 {
		pool_run_all(&scene.pool)
		found(&scene, &all)
	}
	testing.expect_value(t, found(&scene, &all), "shapes d, shapes c, shapes a")

	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({SIDE, SIDE}, &pool_)
	defer test_renderer_destroy(&renderer)
	update_ := support.arc_create(update_parameters_clone(&scene.parameters), update_parameters_destroy)
	defer support.arc_release(update_)
	for round in 0 ..< 2 {
		test_renderer_events_destroy(test_renderer_frame(&renderer, update_))
		pool_run_all(&pool_)
		features, err := renderer_query_source_features(&renderer.renderer, "shapes", &Source_Query_Options{})
		testing.expect(t, err == nil)
		testing.expect_value(t, len(features), 4 if round == 1 else 0)
		support.destroy_list(&features, tile_feature_destroy)
	}
}
