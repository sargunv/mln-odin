#+test
#+private file
package mln_plugins_gltf

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
layer__tests__layer_descriptor_matches_3d_model_contracts :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := Gltf_Plugin{}
	defer gltf_plugin_destroy(&plugin)
	desc := gltf_plugin_type.desc(&plugin)
	testing.expect_value(t, desc.name, LAYER_TYPE)
	testing.expect_value(t, desc.input, mln_plugin.Layer_Input.Geometry_Tiles)
	testing.expect_value(t, desc.terrain_mode, mln_plugin.Terrain_Mode.Stands)
	testing.expect(t, desc.is_volume)
	testing.expect(t, desc.reports_content_elevation)
	testing.expect(t, !desc.reads_style_images)
	testing.expect(t, !desc.participates_in_placement)
	if !testing.expect_value(t, len(desc.properties), 11) do return
	testing.expect_value(t, desc.properties[0].name, "model-url")
	resource, is_resource := desc.properties[0].default.(mln_plugin.Property_Default_Resource)
	testing.expect(t, is_resource && resource.default_url == "" && resource.kind == 0 && resource.usage == {.Draw})
	testing.expect_value(t, desc.properties[10].name, "model-material-colors")
	entry, is_map := desc.properties[10].default.(^mln_plugin.Property_Default)
	if !testing.expect(t, is_map) do return
	color, is_color := entry.(mln_plugin.Color)
	testing.expect(t, is_color && mln_plugin.color_is_none(color))
}

@(test)
layer__tests__registers_on_engine_registry_and_parses_style_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_builtins.register_builtins(&builder)
	if builtins_err != nil do mln_style.register_error_format(&b, builtins_err)
	if !testing.expectf(t, builtins_err == nil, "builtins: %s", strings.to_string(b)) do return
	plugin_err := mln_engine.registry_builder_add_layer_plugin(&builder, Gltf_Plugin{}, &gltf_plugin_type)
	if plugin_err != nil do mln_plugin.error_format(&b, plugin_err)
	if !testing.expectf(t, plugin_err == nil, "register gltf plugin: %s", strings.to_string(b)) do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	style_json := `{
            "version": 8,
            "sources": {
                "pts": {
                    "type": "geojson",
                    "data": {
                        "type": "Feature",
                        "geometry": { "type": "Point", "coordinates": [0, 0] },
                        "properties": { "url": "https://example.com/a.glb", "hdg": 90 }
                    }
                }
            },
            "layers": [{
                "id": "models",
                "type": "org.maplibre.mlnrs.plugin.gltf",
                "source": "pts",
                "layout": { "model-url": ["get", "url"] },
                "paint": {
                    "model-heading": ["get", "hdg"],
                    "model-pitch": 10,
                    "model-roll": -5,
                    "model-scale": 24,
                    "model-scale-mode": "viewport",
                    "model-altitude": 15,
                    "model-color": "#ff8844",
                    "model-material-colors": {
                        "body": ["get", "brand_color"],
                        "glass": "rgba(20, 30, 40, 0.6)"
                    },
                    "model-opacity": 0.75,
                    "model-occlusion": false
                }
            }]
        }`
	style, style_err := mln_style.style_from_json(registry.style, style_json)
	defer mln_style.style_destroy(&style)
	if style_err != nil do mln_style.error_format(&b, style_err)
	testing.expectf(t, style_err == nil, "valid org.maplibre.mlnrs.plugin.gltf style: %s", strings.to_string(b))
}

// ---- Golden tests (testdata/layer/README.md): the layer's callbacks, run on a
// recording host whose answers come from random numbers, make the calls the
// oracle's make, in their order and with their arguments.

@(test)
port__layer__the_plugin_and_its_program_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "plugin")
}

@(test)
port__layer__decode_resource_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "decode")
}

@(test)
port__layer__build_tile_geometry_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "build")
}

@(test)
port__layer__query_radius_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "query_radius")
}

@(test)
port__layer__evaluate_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "evaluate")
}

@(test)
port__layer__update_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "update")
}

@(test)
port__layer__create_tile_resources_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "tile")
}

@(test)
port__layer__prepare_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "prepare")
}

@(test)
port__layer__hit_does_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "hit")
}

@(test)
port__lib__register_adds_the_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	Registrar :: struct {
		plugin_registrar: mln_plugin.Plugin_Registrar,
		added:            int,
		refuses:          bool,
	}
	@(static, rodata)
	vtable := mln_plugin.Plugin_Registrar_VTable {
		add_layer_plugin = proc(
			registrar: ^mln_plugin.Plugin_Registrar,
			plugin: support.Erased,
			table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
		) -> (
			err: mln_plugin.Error,
		) {
			plugin := plugin
			defer support.erased_destroy(&plugin)
			self := container_of(registrar, Registrar, "plugin_registrar")
			if table.desc((^struct{})(plugin.ptr)).name == LAYER_TYPE {
				self.added += 1
			}
			return mln_plugin.error_already_exists(LAYER_TYPE) if self.refuses else nil
		},
	}
	registrar := Registrar {
		plugin_registrar = {vtable = &vtable},
	}
	testing.expect(t, register(&registrar.plugin_registrar) == nil)
	testing.expect_value(t, registrar.added, 1)
	registrar.refuses = true
	testing.expect_value(
		t,
		error_text(register(&registrar.plugin_registrar)),
		"AlreadyExists: org.maplibre.mlnrs.plugin.gltf",
	)
	testing.expect_value(t, registrar.added, 2)
}

// The recording host: every call a callback makes on it is a line of the trace,
// and its answers come from the scene's random numbers, drawn in call order.
// The oracle's host does the same, call for call. The ids of its loaded
// resources and textures are not in the trace.
Fake :: struct {
	host_backend:     mln_plugin.Host,
	evaluated:        mln_plugin.Evaluated_Layer,
	evaluate:         mln_plugin.Evaluate_Cx,
	view:             mln_plugin.View,
	frame:            mln_plugin.Frame,
	update:           mln_plugin.Update_Cx_Read_Backend,
	bounds:           mln_plugin.Update_Cx_Backend,
	read:             mln_plugin.Prepare_Cx_Read_Backend,
	write:            mln_plugin.Prepare_Cx_Backend,
	resources:        mln_plugin.Resources,
	paint_resources:  mln_plugin.Paint_Resources_Backend,
	draws:            mln_plugin.Draws,
	group:            mln_plugin.Draw_Group,
	decode:           mln_plugin.Resource_Decode_Cx,
	resource_builder: mln_plugin.Resource_Builder,
	build:            mln_plugin.Tile_Build_Cx,
	builder:          mln_plugin.Tile_Geometry_Builder,
	hit:              mln_plugin.Hit_Cx,
	trace:            strings.Builder, // In temp memory, as every string and ring here.
	rng:              u64,
	fail:             u64, // How many of 100 calls fail.
	force:            bool, // No call fails and nothing is absent.
	whole:            bool, // Its numbers are whole (WHOLE_SEEDS).
	next_id:          u32,
	handles:          runtime.Allocator, // The host's handles.
	env:              Env,
	models:           []Fake_Model,
	tiles:            []Maybe(Fake_Tile),
	kept:             [dynamic]Kept,
	other:            u32,
	file:             []u8,
	screen:           []mln_plugin.Screen_Point,
}

// What stays the same from one call to the next, until a scene changes it.
Env :: struct {
	variant:    mln_plugin.Projection_Variant,
	opacity:    f32,
	occlusion:  bool,
	scale_mode: u32,
	terrain:    bool,
	composites: bool,
	has_ground: bool,
	shadow:     bool,
	shadow_map: u64,
}

// What the layer made of a tile.
Kept :: struct {
	id:        mln_plugin.Tile_Id,
	resources: Maybe(Gltf_Tile_Resources),
}

Fake_Tile :: struct {
	tile_backend: mln_plugin.Tile,
	fake:         ^Fake,
	id:           mln_plugin.Tile_Id,
	draw_id:      mln_plugin.Tile_Id,
	geometry:     Maybe(Fake_Geometry),
}

Fake_Geometry :: struct {
	geometry_backend: mln_plugin.Tile_Geometry,
	fake:             ^Fake,
	metadata:         []u8,
}

// A file the tiles' resources load.
Fake_Model :: struct {
	id:      mln_plugin.Resource_Id,
	alive:   bool,
	buffers: [][]u8, // nil for a buffer the resource lacks or that is empty.
	images:  []Maybe(mln_plugin.Decoded_Image),
}

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)

// FNV-1a.
fnv_hash :: proc(bytes_: []u8, seed := FNV_OFFSET) -> u64 {
	hash_ := seed
	for byte_ in bytes_ {
		hash_ = (hash_ ~ u64(byte_)) * 0x0000_0100_0000_01b3
	}
	return hash_
}

// The hash of words, with every NaN alike.
hash_words :: proc(bytes_: []u8) -> u64 {
	copy_ := slice.clone(bytes_, context.temp_allocator)
	for i := 0; i + 4 <= len(copy_); i += 4 {
		word := (^[4]u8)(&copy_[i])
		if x := transmute(f32)word^; x != x {
			word^ = transmute([4]u8)NAN
		}
	}
	return fnv_hash(copy_)
}

// Runs the golden's scenes of `kind`: one scene's trace in full, or the line
// count and hash of a block of scenes'.
replay :: proc(t: ^testing.T, kind: string) {
	path := testkit.package_file("testdata/layer/scenes.txt")
	golden, err := os.read_entire_file(path, context.allocator)
	defer delete(golden)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return
	}
	lines := strings.split_lines(strings.trim_suffix(string(golden), "\n"))
	defer delete(lines)
	ran := 0
	for i := 0; i < len(lines); {
		fields := strings.fields(strings.trim_prefix(lines[i], "< "), context.temp_allocator)
		start := i + 1
		i = start
		for i < len(lines) && strings.has_prefix(lines[i], "> ") {
			i += 1
		}
		if fields[0] != kind {
			continue
		}
		ran += 1
		seed, _ := strconv.parse_u64(fields[1])
		if len(fields) == 2 {
			done := strings.split_lines(strings.trim_suffix(scene(kind, seed), "\n"), context.temp_allocator)
			for line_, j in done {
				rust := strings.trim_prefix(lines[start + j], "> ") if start + j < i else "<nothing>"
				if !testing.expectf(
					t,
					testkit.golden_text(line_, rust),
					"%s %d, line %d:\n  Rust: %s\n  Odin: %s",
					kind,
					seed,
					j + 1,
					rust,
					line_,
				) {
					return
				}
			}
			testing.expectf(
				t,
				len(done) == i - start,
				"%s %d: %d of Rust's %d lines",
				kind,
				seed,
				len(done),
				i - start,
			)
		} else {
			count, _ := strconv.parse_u64(fields[2])
			total, hash_ := 0, FNV_OFFSET
			for n in seed ..< seed + count {
				trace := scene(kind, n)
				total += strings.count(trace, "\n")
				hash_ = fnv_hash(transmute([]u8)trace, hash_)
				free_all(context.temp_allocator)
			}
			testing.expectf(
				t,
				testkit.golden_text(fmt.tprintf("> %d %016x", total, hash_), lines[start], hashes = true),
				"%s %d %d: %d %016x, Rust %s (testdata/layer/README.md says how to see Rust's lines)",
				kind,
				seed,
				count,
				total,
				hash_,
				lines[start],
			)
		}
		free_all(context.temp_allocator)
	}
	testing.expect(t, ran > 1)
}

@(rodata)
models := [?]string{"arrow", "invalid", "named-box", "quantized-pyramid", "textured-cube"}

// The scenes from this seed on draw whole numbers, so that points fall on the
// edges of the shapes the layer tests them against, and for a fraction the
// last value of sRGB's linear part.
WHOLE_SEEDS :: u64(1_000_000)

// The trace of a scene, in temp memory.
scene :: proc(kind: string, seed: u64) -> string {
	f := &Fake {
		host_backend = {&fake_host_vtable},
		evaluated = {&fake_evaluated_vtable},
		evaluate = {&fake_evaluate_vtable},
		view = {&fake_view_vtable},
		frame = {&fake_frame_vtable},
		update = {&fake_update_vtable},
		bounds = {&fake_bounds_vtable},
		read = {&fake_read_vtable},
		write = {&fake_write_vtable},
		resources = {&fake_resources_vtable},
		paint_resources = {&fake_paint_resources_vtable},
		draws = {&fake_draws_vtable},
		group = {&fake_group_vtable},
		decode = {&fake_decode_vtable},
		resource_builder = {&fake_resource_builder_vtable},
		build = {&fake_build_vtable},
		builder = {&fake_builder_vtable},
		hit = {&fake_hit_vtable},
		trace = strings.builder_make(context.temp_allocator),
		rng = seed,
		whole = seed >= WHOLE_SEEDS,
		handles = context.allocator,
		kept = make([dynamic]Kept, context.temp_allocator),
	}
	fail := [4]u64{0, 0, 3, 20}
	f.fail = fail[next(f) % 4]
	change_env(f, 100)
	table := &gltf_plugin_type
	evaluated := &f.evaluated
	host := &f.host_backend

	switch kind {
	case "plugin":
		plugin := Gltf_Plugin{}
		describe(f, table.desc(&plugin))
		last, err := table.create_instance(&plugin, evaluated)
		report(f, err)
		for _ in 0 ..< 4 {
			line(f, "init")
			report(f, table.init(&plugin, host))
			line(f, "create")
			created, create_err := table.create_instance(&plugin, evaluated)
			report(f, create_err)
			table.instance_type.destroy(&last)
			last = created
		}
		line(f, "drop plugin")
		// A second destroy does nothing.
		table.destroy(&plugin)
		table.destroy(&plugin)
		line(f, "drop instance")
		table.instance_type.destroy(&last)
		table.instance_type.destroy(&last)
	case "decode":
		plugin := Gltf_Plugin{}
		model := models[next(f) % 5]
		path := testkit.crate_file("crates/plugins/gltf", fmt.tprintf("render-tests/assets/models/%s.glb", model))
		file, read_err := os.read_entire_file(path, context.temp_allocator)
		assert(read_err == nil)
		// Now and then with a byte overwritten.
		if chance(f, 30) {
			at := next(f) % u64(len(file))
			file[at] = u8(next(f))
		}
		line(f, "decode %s %016x", model, fnv_hash(file))
		f.file = file
		cx := &f.decode
		out := &f.resource_builder
		err := table.decode_resource(&plugin, cx, out)
		report(f, err)
		line(f, "ok" if err == nil else "failed")
	case "build":
		plugin := Gltf_Plugin{}
		cx := &f.build
		out := &f.builder
		err := table.build_tile_geometry(&plugin, cx, out)
		report(f, err)
		line(f, "ok" if err == nil else "failed")
	case "query_radius":
		plugin := Gltf_Plugin{}
		geometry := geometry_make(f)
		radius := table.query_radius(&plugin, &geometry.geometry_backend, evaluated)
		line(f, "radius %s", b32(radius))
	case "evaluate":
		plugin, instance := made(f)
		e := table.instance_type.evaluate(&instance, &f.evaluate)
		assert(e == mln_plugin.Evaluation{passes = e.passes, casts_shadow = e.casts_shadow})
		line(f, "passes %d casts_shadow %d", transmute(u32)e.passes, int(e.casts_shadow))
		table.instance_type.destroy(&instance)
		table.destroy(&plugin)
	case "update":
		plugin, instance := made(f)
		f.models = models_make(f, 3)
		f.tiles = tiles_make(f)
		cx := mln_plugin.Update_Cx {
			ro = &f.update,
			rw = &f.bounds,
		}
		table.instance_type.update(&instance, &cx)
		line(f, "updated")
		table.instance_type.destroy(&instance)
		table.destroy(&plugin)
	case "tile":
		plugin, instance := made(f)
		table.destroy(&plugin)
		f.models = models_make(f, 3)
		// The second tile finds what the first uploaded.
		first_tile := tile_make(f)
		first := tile_resources(f, &instance, &first_tile)
		second_tile := tile_make(f)
		second := tile_resources(f, &instance, &second_tile)
		line(f, "drop first")
		tile_resources_destroy(&first)
		line(f, "drop instance")
		table.instance_type.destroy(&instance)
		table.instance_type.destroy(&instance)
		line(f, "drop second")
		tile_resources_destroy(&second)
	case "prepare":
		plugin, instance := made(f)
		f.models = models_make(f, 4)
		f.tiles = tiles_make(f)
		for &tile in f.tiles {
			if value, ok := &tile.?; ok {
				append(&f.kept, Kept{id = value.id, resources = tile_resources(f, &instance, value)})
			}
		}
		// From one frame to the next some of what the layer reads changes, or
		// nothing does.
		for _ in 0 ..< 3 {
			line(f, "prepare")
			cx := mln_plugin.Prepare_Cx(Gltf_Tile_Resources) {
				evaluated          = evaluated,
				frame              = &f.frame,
				projection_variant = f.env.variant,
				ro                 = &f.read,
				rw                 = &f.write,
			}
			draws := &f.draws
			table.instance_type.prepare(&instance, &cx, draws)
			line(f, "prepared")
			change_env(f, pick(f, []u64{0, 5, 40}))
			for &model in f.models {
				if chance(f, 25) {
					model.alive = chance(f, 40)
				}
			}
		}
		line(f, "drop tiles")
		for &kept in f.kept {
			tile_resources_destroy(&kept.resources)
		}
		line(f, "drop instance")
		table.instance_type.destroy(&instance)
		table.destroy(&plugin)
	case "hit":
		plugin, instance := made(f)
		f.screen = make([]mln_plugin.Screen_Point, int(next(f) % 6), context.temp_allocator)
		for &p in f.screen {
			p.x = double(f, 0.0, 60.0)
			p.y = double(f, 0.0, 60.0)
		}
		switch _ in table.instance_type.hit(&instance, &f.hit) {
		case mln_plugin.Hit_Miss:
			line(f, "miss")
		case mln_plugin.Hit_In_Place:
			line(f, "in place")
		case f64:
			line(f, "at a distance")
		}
		table.instance_type.destroy(&instance)
		table.destroy(&plugin)
	}
	return strings.to_string(f.trace)
}

// Changes each part of the environment, with a chance of `percent` for each.
change_env :: proc(f: ^Fake, percent: u64) {
	e := &f.env
	if chance(f, percent) {
		e.variant = mln_plugin.Projection_Variant(next(f) % 4)
	}
	if chance(f, percent) {
		e.opacity = pick(f, units[:]) if chance(f, 50) else float(f, 0.0, 1.0)
	}
	if chance(f, percent) {
		e.occlusion = chance(f, 75)
	}
	if chance(f, percent) {
		e.scale_mode = 0 if chance(f, 65) else u32(next(f) % 3)
	}
	if chance(f, percent) {
		e.terrain = chance(f, 50)
	}
	if chance(f, percent) {
		e.composites = chance(f, 50)
	}
	if chance(f, percent) {
		e.has_ground = chance(f, 50)
	}
	if chance(f, percent) {
		e.shadow = chance(f, 60)
	}
	if chance(f, percent) {
		e.shadow_map = 1000 + next(f) % 3
	}
}

// A plugin and its instance, whose making isn't recorded.
made :: proc(f: ^Fake) -> (plugin: Gltf_Plugin, instance: Gltf_Instance) {
	f.force = true
	table := &gltf_plugin_type
	host := &f.host_backend
	plugin = Gltf_Plugin{}
	err := table.init(&plugin, host)
	assert(err == nil)
	instance, err = table.create_instance(&plugin, &f.evaluated)
	assert(err == nil)
	strings.builder_reset(&f.trace)
	f.force = false
	return plugin, instance
}

tile_resources :: proc(f: ^Fake, instance: ^Gltf_Instance, tile: ^Fake_Tile) -> Maybe(Gltf_Tile_Resources) {
	line(f, "create_tile_resources")
	cx := mln_plugin.Tile_Cx {
		evaluated          = &f.evaluated,
		projection_variant = f.env.variant,
		frame              = &f.frame,
		tile               = &tile.tile_backend,
		resources          = &f.resources,
		paint_resources    = &f.paint_resources,
	}
	resources, err := gltf_plugin_type.instance_type.create_tile_resources(instance, &cx, nil)
	report(f, err)
	line(f, "made" if resources != nil else "nothing")
	return resources
}

// A second destroy does nothing.
tile_resources_destroy :: proc(resources: ^Maybe(Gltf_Tile_Resources)) {
	if value, ok := &resources.?; ok {
		gltf_plugin_type.instance_type.destroy_tile_resources(value)
		gltf_plugin_type.instance_type.destroy_tile_resources(value)
	}
}

describe :: proc(f: ^Fake, desc: mln_plugin.Layer_Desc) {
	default_text :: proc(default: mln_plugin.Property_Default) -> string {
		#partial switch value in default {
		case mln_plugin.Property_Default_Float:
			return fmt.tprintf("float %s", b32(f32(value)))
		case bool:
			return fmt.tprintf("bool %d", int(value))
		case mln_plugin.Color:
			return fmt.tprintf("color %s", color_text(value))
		case mln_plugin.Property_Default_Rotation_Degrees:
			return fmt.tprintf("rotation %s", b32(f32(value)))
		case mln_plugin.Property_Default_Enum:
			variants := strings.join(value.variants, ",", context.temp_allocator)
			return fmt.tprintf("enum %s %d", variants, value.default_index)
		case mln_plugin.Property_Default_Resource:
			return fmt.tprintf("resource '%s' %d", value.default_url, value.kind)
		case ^mln_plugin.Property_Default:
			return fmt.tprintf("map %s", default_text(value^))
		}
		return "?"
	}
	line(
		f,
		"layer %s %d %d %d %d %d %d %d",
		desc.name,
		int(desc.input),
		int(desc.tile_order),
		int(desc.terrain_mode),
		int(desc.is_volume),
		int(desc.reports_content_elevation),
		int(desc.reads_style_images),
		int(desc.participates_in_placement),
	)
	for p in desc.properties {
		line(
			f,
			"property %s %d %d %d '%s' %d %s",
			p.name,
			int(p.scope),
			int(p.data_driven),
			int(p.paint_lays_out),
			p.attribute_name,
			int(p.transitions),
			default_text(p.default),
		)
	}
}

line :: proc(f: ^Fake, format: string, args: ..any) {
	fmt.sbprintfln(&f.trace, format, ..args)
}

report :: proc(f: ^Fake, err: mln_plugin.Error) {
	if err != nil {
		line(f, "error %s", error_text(err))
	}
}

error_text :: proc(err: mln_plugin.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}

// SplitMix64.
next :: proc(f: ^Fake) -> u64 {
	f.rng += 0x9e37_79b9_7f4a_7c15
	z := (f.rng ~ (f.rng >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

chance :: proc(f: ^Fake, percent: u64) -> bool {
	return (next(f) >> 32) % 100 < percent
}

// Whether something the host may not have is absent.
absent :: proc(f: ^Fake, percent: u64) -> bool {
	return chance(f, percent) && !f.force
}

fails :: proc(f: ^Fake, call: string) -> mln_plugin.Error {
	if !absent(f, f.fail) {
		return nil
	}
	line(f, "%s fails", call)
	return mln_plugin.error_native("failed")
}

double :: proc(f: ^Fake, lo, hi: f64) -> f64 {
	x := lo + (hi - lo) * (f64(next(f) >> 11) / 9_007_199_254_740_992.0)
	if f.whole {
		return 0.04045 if hi - lo <= 1.0 else math.floor(x)
	}
	return x
}

float :: proc(f: ^Fake, lo, hi: f64) -> f32 {
	return f32(double(f, lo, hi))
}

pick :: proc(f: ^Fake, from: []$T) -> T {
	return from[next(f) % u64(len(from))]
}

NAN :: f32(0h7fc0_0000)
INFINITY :: f32(0h7f80_0000)
NEGATIVE_ZERO :: f32(0h8000_0000)

@(rodata)
units := [?]f32{NAN, -1.0, NEGATIVE_ZERO, 0.0, 0.5, 1.0, 1.5}
@(rodata)
angles := [?]f32{NAN, 0.0, NEGATIVE_ZERO, 1e-6, -1e-6, 1e-5, 90.0, -720.0}
@(rodata)
scales := [?]f32{NAN, -1.0, NEGATIVE_ZERO, 0.0, 1.0, 4.0, 300.0, INFINITY}
@(rodata)
altitudes := [?]f32{NAN, -20.0, NEGATIVE_ZERO, 0.0, 15.0}
@(rodata)
edges := [?]i16{-32768, -32767, -16385, -16384, -16383, -1, 0, 1, 8191, 8192, 16382, 16383, 16384, 32766, 32767}

paint_number :: proc(f: ^Fake, slot: u32) -> f32 {
	switch slot {
	case 0, 1, 2:
		return pick(f, angles[:]) if chance(f, 75) else float(f, -180.0, 180.0)
	case 3:
		return pick(f, scales[:]) if chance(f, 25) else float(f, 0.1, 24.0)
	case 5:
		return pick(f, altitudes[:]) if chance(f, 40) else float(f, -50.0, 200.0)
	case 7:
		return f.env.opacity
	}
	panic("no number at the slot")
}

paint_color :: proc(f: ^Fake) -> (color: mln_plugin.Color) {
	channel :: proc(f: ^Fake) -> f32 {
		return pick(f, units[:]) if chance(f, 30) else float(f, 0.0, 1.0)
	}
	color.r = channel(f)
	color.g = channel(f)
	color.b = channel(f)
	color.a = channel(f)
	return color
}

paint_tile_id :: proc(f: ^Fake) -> (id: mln_plugin.Tile_Id) {
	id.canonical_z = u32(next(f) % 6)
	id.overscaled_z = id.canonical_z + u32(next(f) % 3)
	id.wrap = i32(next(f) % 3) - 1
	id.canonical_x = u32(next(f) % (1 << id.canonical_z))
	id.canonical_y = u32(next(f) % (1 << id.canonical_z))
	return id
}

// Points around a tile's edges and an `i16`'s.
tile_ring :: proc(f: ^Fake, len_: u64) -> [][2]i16 {
	coordinate :: proc(f: ^Fake) -> i16 {
		return pick(f, edges[:]) if chance(f, 30) else i16(i32(next(f) % 9000) - 400)
	}
	ring := make([][2]i16, int(len_), context.temp_allocator)
	for &p in ring {
		p.x = coordinate(f)
		p.y = coordinate(f)
	}
	return ring
}

// Points in a small square, where the shapes of a hit test often meet.
near_ring :: proc(f: ^Fake, len_: u64, allocator := context.temp_allocator) -> [][2]i16 {
	coordinate :: proc(f: ^Fake) -> i16 {
		return pick(f, edges[:]) if chance(f, 4) else i16(next(f) % 60)
	}
	ring := make([][2]i16, int(len_), allocator)
	for &p in ring {
		p.x = coordinate(f)
		p.y = coordinate(f)
	}
	return ring
}

// Floats are their bits in hex, and every NaN `nan`.
b32 :: proc(x: f32) -> string {
	return "nan" if x != x else fmt.tprintf("%08x", transmute(u32)x)
}

b64 :: proc(x: f64) -> string {
	return "nan" if x != x else fmt.tprintf("%016x", transmute(u64)x)
}

floats :: proc(values: []f32) -> string {
	texts := make([]string, len(values), context.temp_allocator)
	for x, i in values {
		texts[i] = b32(x)
	}
	return strings.join(texts, " ", context.temp_allocator)
}

color_text :: proc(color: mln_plugin.Color) -> string {
	return floats({color.r, color.g, color.b, color.a})
}

tile_text :: proc(id: mln_plugin.Tile_Id) -> string {
	return fmt.tprintf("%d/%d/%d/%d/%d", id.overscaled_z, id.wrap, id.canonical_z, id.canonical_x, id.canonical_y)
}

points :: proc(ring: [][2]i16) -> string {
	b := strings.builder_make(context.temp_allocator)
	for p in ring {
		fmt.sbprintf(&b, " %d,%d", p.x, p.y)
	}
	return strings.to_string(b)
}

range_text :: proc(range: mln_plugin.Draw_Range) -> string {
	return fmt.tprintf(
		"%d %d %d %d %d",
		range.first_index,
		range.index_count,
		range.base_vertex,
		range.first_instance,
		range.instance_count,
	)
}

// A uniform block's words.
words :: proc(bytes_: []u8) -> string {
	return floats(slice.reinterpret([]f32, bytes_))
}

// Handles: each has a number, and its drop is a line.
Fake_Handle :: struct($H: typeid) {
	handle: H,
	fake:   ^Fake,
	id:     u32,
	model:  ^Fake_Model, // A loaded resource's.
}

// A handle the plugin shares (`Program`, `Texture`, `Weak_Resource`).
Fake_Shared :: struct($H: typeid) {
	using arc:  support.Arc,
	handle:     H,
	fake:       ^Fake,
	id:         u32,
	model:      ^Fake_Model, // A weak resource's.
	texture_id: u64,
}

new_id :: proc(f: ^Fake) -> u32 {
	f.next_id += 1
	return f.next_id - 1
}

handle_create :: proc(f: ^Fake, vtable: ^$V, $H: typeid) -> (handle: ^H, id: u32) {
	fake := new(Fake_Handle(H), f.handles)
	fake^ = {
		handle = {vtable = vtable},
		fake = f,
		id = new_id(f),
	}
	return &fake.handle, fake.id
}

handle_destroy :: proc(kind: string, handle: ^$H) {
	fake := container_of(handle, Fake_Handle(H), "handle")
	line(fake.fake, "drop %s %d", kind, fake.id)
	free(fake, fake.fake.handles)
}

handle_id :: proc(handle: ^$H) -> u32 {
	return container_of(handle, Fake_Handle(H), "handle").id
}

shared_create :: proc(
	f: ^Fake,
	vtable: ^$V,
	$H: typeid,
	$destroy: proc(self: ^Fake_Shared(H)),
) -> (
	handle: ^H,
	id: u32,
) {
	fake := support.arc_create(
		Fake_Shared(H){handle = {vtable = vtable}, fake = f, id = new_id(f)},
		destroy,
		f.handles,
	)
	fake.handle.owner = &fake.arc
	return &fake.handle, fake.id
}

program_id :: proc(program: ^mln_plugin.Program) -> u32 {
	return container_of(program, Fake_Shared(mln_plugin.Program), "handle").id
}

// Whether the host has an optional handle, saying so when it doesn't.
has :: proc(f: ^Fake, kind: string, percent: u64) -> bool {
	if absent(f, percent) {
		line(f, "no %s", kind)
		return false
	}
	return true
}

texture_number :: proc(texture: ^mln_plugin.Texture) -> u32 {
	return container_of(texture, Fake_Shared(mln_plugin.Texture), "handle").id
}

texture_create :: proc(f: ^Fake, texture_id: Maybe(u64)) -> ^mln_plugin.Texture {
	handle, id := shared_create(
		f,
		&fake_texture_vtable,
		mln_plugin.Texture,
		proc(texture: ^Fake_Shared(mln_plugin.Texture)) {
			line(texture.fake, "drop texture %d", texture.id)
		},
	)
	container_of(handle, Fake_Shared(mln_plugin.Texture), "handle").texture_id = texture_id.? or_else u64(id) + 1
	line(f, "texture %d", id)
	return handle
}

random_bytes :: proc(f: ^Fake, count: u64) -> [dynamic]u8 {
	bytes_ := make([dynamic]u8, 0, int(count) + 1, context.temp_allocator)
	for _ in 0 ..< count {
		append(&bytes_, u8(next(f)))
	}
	return bytes_
}

primitive_make :: proc(f: ^Fake) -> (p: Decoded_Primitive) {
	for &x in p.base_color_factor {
		x = float(f, 0.0, 1.0)
	}
	for &x in p.emissive_factor {
		x = float(f, 0.0, 1.0)
	}
	p.alpha_cutoff = float(f, 0.0, 1.0)
	p.first_vertex = u32(next(f) % 50)
	p.vertex_count = u32(next(f) % 50)
	p.first_index = u32(next(f) % 50)
	p.index_count = 0 if chance(f, 10) else u32(next(f) % 30)
	p.image_index = NO_IMAGE if chance(f, 40) else u32(next(f) % 4)
	p.sampler_flags = transmute(Sampler_Flags)u32(next(f) % 8)
	p.alpha_mode = u8(next(f) % 3)
	p.double_sided = u8(next(f) % 2)
	p.unlit = u8(next(f) % 2)
	p.material_name_index = NO_MATERIAL_NAME if chance(f, 25) else u32(next(f) % 5)
	return p
}

// Models whose ids go down.
models_make :: proc(f: ^Fake, count: int) -> []Fake_Model {
	models := make([]Fake_Model, count, context.temp_allocator)
	for &model, i in models {
		primitive_count := 0 if chance(f, 5) else 1 + next(f) % 4
		primitives := make([dynamic]u8, 0, 64 * 4 + 1, context.temp_allocator)
		for _ in 0 ..< primitive_count {
			p := primitive_make(f)
			append(&primitives, ..slice.bytes_from_ptr(&p, size_of(p)))
		}
		if chance(f, 3) {
			append(&primitives, 0)
		}
		vertices := random_bytes(f, 36 * (0 if chance(f, 5) else 1 + next(f) % 4))
		if chance(f, 10) {
			append(&vertices, 0)
		}
		indices := random_bytes(f, 2 * (0 if chance(f, 5) else 1 + next(f) % 9))
		if chance(f, 3) {
			append(&indices, 0)
		}
		bounds: [3]f32
		bounds[0] = pick(f, altitudes[:]) if chance(f, 20) else float(f, -9.0, 9.0)
		bounds[1] = pick(f, altitudes[:]) if chance(f, 20) else float(f, -9.0, 9.0)
		bounds[2] = pick(f, altitudes[:]) if chance(f, 20) else float(f, 0.0, 9.0)
		bounds_bytes := slice.clone(slice.to_bytes(bounds[:]), context.temp_allocator)
		if chance(f, 10) {
			bounds_bytes = bounds_bytes[:11]
		}
		names := make([]string, int(next(f) % 5), context.temp_allocator)
		for &name in names {
			name = pick(f, []string{"body", "glass", "trim", "", "fen\u00eatre"})
		}
		names_bytes := encode_material_names(names, context.temp_allocator)
		if chance(f, 10) {
			names_bytes = names_bytes[:len(names_bytes) - 1]
		}
		buffers := make([][]u8, 5, context.temp_allocator)
		buffers[0], buffers[1], buffers[2] = primitives[:], vertices[:], indices[:]
		buffers[3], buffers[4] = bounds_bytes, names_bytes
		if chance(f, 10) {
			buffers = buffers[:next(f) % 5]
		}
		images := make([]Maybe(mln_plugin.Decoded_Image), int(next(f) % 4), context.temp_allocator)
		for &image in images {
			if chance(f, 15) {
				continue
			}
			width := u32(next(f) % 4)
			height := u32(next(f) % 4)
			pixels := random_bytes(f, u64(4 * width * height))
			image = mln_plugin.Decoded_Image {
				width  = width,
				height = height,
				alpha  = .Premultiplied,
				pixels = pixels[:],
			}
		}
		model = {
			id      = mln_plugin.Resource_Id(90 - 7 * i),
			alive   = true,
			buffers = buffers,
			images  = images,
		}
	}
	return models
}

@(rodata)
fake_program_vtable := mln_plugin.Program_VTable {
	texture_slot = proc(self: ^mln_plugin.Program, name: string) -> (slot: u32, err: mln_plugin.Error) {
		program := container_of(self, Fake_Shared(mln_plugin.Program), "handle")
		line(program.fake, "texture_slot %d %s", program.id, name)
		fails(program.fake, "texture_slot") or_return
		return 1, nil
	},
}

@(rodata)
fake_texture_vtable := mln_plugin.Texture_VTable {
	id = proc(handle: ^mln_plugin.Texture) -> u64 {
		return container_of(handle, Fake_Shared(mln_plugin.Texture), "handle").texture_id
	},
}

@(rodata)
fake_vertices_vtable := mln_plugin.Vertex_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Vertex_Buffer) {handle_destroy("vertices", handle)},
}

@(rodata)
fake_indexes_vtable := mln_plugin.Index_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Index_Buffer) {handle_destroy("indexes", handle)},
}

@(rodata)
fake_paint_vtable := mln_plugin.Paint_Attributes_VTable {
	destroy = proc(handle: ^mln_plugin.Paint_Attributes) {handle_destroy("paint", handle)},
}

@(rodata)
fake_mesh_vtable := mln_plugin.Mesh_VTable {
	seq = proc(handle: ^mln_plugin.Mesh) -> i64 {return i64(handle_id(handle)) + 1},
	destroy = proc(handle: ^mln_plugin.Mesh) {handle_destroy("mesh", handle)},
}

@(rodata)
fake_heights_vtable := mln_plugin.Ground_Heights_VTable {
	destroy = proc(handle: ^mln_plugin.Ground_Heights) {handle_destroy("heights", handle)},
}

@(rodata)
fake_loaded_vtable := mln_plugin.Loaded_Resource_VTable {
	id = proc(handle: ^mln_plugin.Loaded_Resource) -> mln_plugin.Resource_Id {
		return container_of(handle, Fake_Handle(mln_plugin.Loaded_Resource), "handle").model.id
	},
	buffer = proc(handle: ^mln_plugin.Loaded_Resource, index: int) -> []u8 {
		loaded := container_of(handle, Fake_Handle(mln_plugin.Loaded_Resource), "handle")
		line(loaded.fake, "buffer %d %d", loaded.id, index)
		return loaded.model.buffers[index] if index < len(loaded.model.buffers) else nil
	},
	image_count = proc(handle: ^mln_plugin.Loaded_Resource) -> int {
		loaded := container_of(handle, Fake_Handle(mln_plugin.Loaded_Resource), "handle")
		line(loaded.fake, "image_count %d = %d", loaded.id, len(loaded.model.images))
		return len(loaded.model.images)
	},
	image = proc(handle: ^mln_plugin.Loaded_Resource, index: int) -> (image: mln_plugin.Decoded_Image, ok: bool) {
		loaded := container_of(handle, Fake_Handle(mln_plugin.Loaded_Resource), "handle")
		line(loaded.fake, "image %d %d", loaded.id, index)
		return loaded.model.images[index].?
	},
	downgrade = proc(handle: ^mln_plugin.Loaded_Resource) -> (weak: mln_plugin.Weak_Resource, err: mln_plugin.Error) {
		loaded := container_of(handle, Fake_Handle(mln_plugin.Loaded_Resource), "handle")
		f := loaded.fake
		line(f, "downgrade %d", loaded.id)
		fails(f, "downgrade") or_return
		inner, id := shared_create(
			f,
			&fake_weak_vtable,
			mln_plugin.Weak_Resource_Handle,
			proc(weak: ^Fake_Shared(mln_plugin.Weak_Resource_Handle)) {
				line(weak.fake, "drop weak %d", weak.id)
			},
		)
		container_of(inner, Fake_Shared(mln_plugin.Weak_Resource_Handle), "handle").model = loaded.model
		line(f, "weak %d", id)
		return mln_plugin.Weak_Resource{id = loaded.model.id, handle = inner}, nil
	},
	destroy = proc(handle: ^mln_plugin.Loaded_Resource) {handle_destroy("resource", handle)},
}

@(rodata)
fake_weak_vtable := mln_plugin.Weak_Resource_Handle_VTable {
	is_alive = proc(handle: ^mln_plugin.Weak_Resource_Handle) -> bool {
		weak := container_of(handle, Fake_Shared(mln_plugin.Weak_Resource_Handle), "handle")
		line(weak.fake, "is_alive %d = %d", weak.id, int(weak.model.alive))
		return weak.model.alive
	},
}

@(rodata)
fake_host_vtable := mln_plugin.Host_VTable {
	create_program = fake_create_program,
}

fake_create_program :: proc(
	self: ^mln_plugin.Host,
	desc: ^mln_plugin.Program_Desc,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	variants_text :: proc(variants: mln_plugin.Variants) -> string {
		switch variant in variants {
		case mln_plugin.Variants_All:
			return "all"
		case mln_plugin.Variants_Standing:
			return "standing"
		case mln_plugin.Variants_Per_Vertex:
			return "per-vertex"
		case string:
			return fmt.tprintf("defined %s", variant)
		}
		return "?"
	}
	f := container_of(self, Fake, "host_backend")
	line(f, "create_program")
	fails(f, "create_program") or_return
	handle, id := shared_create(
		f,
		&fake_program_vtable,
		mln_plugin.Program,
		proc(program: ^Fake_Shared(mln_plugin.Program)) {
			line(program.fake, "drop program %d", program.id)
		},
	)
	line(f, "program %d %s", id, desc.name)
	for b in desc.buffers {
		line(
			f,
			"buffer %s %d %d %d %s %d",
			b.name,
			int(b.kind),
			b.slot,
			int(b.stages),
			variants_text(b.variants),
			b.storage_stride,
		)
		block, has_block := b.block.?
		assert(has_block)
		line(f, "block %s %d", block.name, block.byte_size)
		for m in block.members {
			type := "?"
			switch _ in m.ty {
			case mln_plugin.Block_Member_Type_Float:
				type = "float"
			case mln_plugin.Block_Member_Type_Int:
				type = "int"
			case mln_plugin.Block_Member_Type_Uint:
				type = "uint"
			case mln_plugin.Block_Member_Type_Vec2:
				type = "vec2"
			case mln_plugin.Block_Member_Type_Vec3:
				type = "vec3"
			case mln_plugin.Block_Member_Type_Vec4:
				type = "vec4"
			case mln_plugin.Block_Member_Type_Mat4:
				type = "mat4"
			case u32:
				type = "vec4 array"
			}
			line(f, "member %s %s %d", m.name, type, m.offset)
		}
	}
	stages, has_stages := desc.paint_params.?
	line(f, "paint_params %d projection %d", int(stages) if has_stages else -1, int(desc.projection))
	for a in desc.attributes {
		line(f, "attribute %s %d %s", a.name, int(a.format), variants_text(a.variants))
	}
	for a in desc.instance_attributes {
		line(f, "instance attribute %s %d %s", a.name, int(a.format), variants_text(a.variants))
	}
	for t in desc.textures {
		line(f, "texture '%s' %d %d %s", t.name, int(t.read), int(t.stages), variants_text(t.variants))
	}
	line(f, "properties %s", strings.join(desc.properties, " ", context.temp_allocator))
	msl := desc.msl.? or_else {}
	line(
		f,
		"msl %s %s %d %d %016x",
		msl.vertex_main_function,
		msl.fragment_main_function,
		int(msl.fast_math),
		len(msl.source),
		fnv_hash(transmute([]u8)msl.source),
	)
	// The package has no other dialect.
	assert(desc.wgsl == nil && desc.hlsl == nil && desc.spirv == nil && desc.glsl_es == nil)
	return handle, nil
}

@(rodata)
fake_evaluated_vtable := mln_plugin.Evaluated_Layer_VTable {
	id = proc(self: ^mln_plugin.Evaluated_Layer) -> string {
		line(container_of(self, Fake, "evaluated"), "id")
		return "layer-7"
	},
	paint_is_constant = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> bool {
		f := container_of(self, Fake, "evaluated")
		constant := chance(f, 50)
		line(f, "paint_is_constant %d %d", slot, int(constant))
		return constant
	},
	paint_f32 = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: f32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_f32 %d", slot)
		fails(f, "paint_f32") or_return
		value = paint_number(f, slot)
		line(f, "= %s", b32(value))
		return value, nil
	},
	paint_f32_constant_or = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
		fallback: f32,
	) -> (
		value: f32,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_f32_constant_or %d %s", slot, b32(fallback))
		fails(f, "paint_f32_constant_or") or_return
		value = fallback if chance(f, 15) else paint_number(f, slot)
		line(f, "= %s", b32(value))
		return value, nil
	},
	paint_bool = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: bool, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_bool %d", slot)
		fails(f, "paint_bool") or_return
		line(f, "= %d", int(f.env.occlusion))
		return f.env.occlusion, nil
	},
	paint_color = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: mln_plugin.Color,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_color %d", slot)
		fails(f, "paint_color") or_return
		value = paint_color(f)
		line(f, "= %s", color_text(value))
		return value, nil
	},
	paint_color_constant_or = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
		fallback: mln_plugin.Color,
	) -> (
		value: mln_plugin.Color,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_color_constant_or %d %s", slot, color_text(fallback))
		fails(f, "paint_color_constant_or") or_return
		value = fallback if chance(f, 15) else paint_color(f)
		line(f, "= %s", color_text(value))
		return value, nil
	},
	paint_rotation_degrees = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: f32,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_rotation_degrees %d", slot)
		fails(f, "paint_rotation_degrees") or_return
		value = paint_number(f, slot)
		line(f, "= %s", b32(value))
		return value, nil
	},
	paint_enum = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: u32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_enum %d", slot)
		fails(f, "paint_enum") or_return
		value = f.env.scale_mode
		line(f, "= %d", value)
		return value, nil
	},
	paint_map_is_constant = proc(self: ^mln_plugin.Evaluated_Layer, slot: u32, key: string) -> bool {
		f := container_of(self, Fake, "evaluated")
		constant := chance(f, 40)
		line(f, "paint_map_is_constant %d '%s' %d", slot, key, int(constant))
		return constant
	},
	paint_map_color = proc(
		self: ^mln_plugin.Evaluated_Layer,
		slot: u32,
		key: string,
	) -> (
		value: Maybe(mln_plugin.Color),
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "evaluated")
		line(f, "paint_map_color %d '%s'", slot, key)
		fails(f, "paint_map_color") or_return
		if chance(f, 30) {
			line(f, "none")
			return nil, nil
		}
		color := paint_color(f)
		line(f, "= %s", color_text(color))
		return color, nil
	},
}

@(rodata)
fake_evaluate_vtable := mln_plugin.Evaluate_Cx_VTable {
	evaluated = proc(self: ^mln_plugin.Evaluate_Cx) -> ^mln_plugin.Evaluated_Layer {
		return &container_of(self, Fake, "evaluate").evaluated
	},
}

@(rodata)
fake_view_vtable := mln_plugin.View_VTable {
	info = proc(self: ^mln_plugin.View) -> (info: mln_plugin.View_Info) {
		f := container_of(self, Fake, "view")
		info.zoom = double(f, 0.0, 20.0)
		info.height = u32(next(f) % 100)
		info.angle_rad = double(f, -7.0, 7.0)
		info.center.latitude = double(f, -90.0, 90.0)
		info.center.longitude = double(f, -190.0, 190.0)
		line(
			f,
			"view info %s %d %s %s %s",
			b64(info.zoom),
			info.height,
			b64(info.angle_rad),
			b64(info.center.latitude),
			b64(info.center.longitude),
		)
		return info
	},
	globe_extrude_scale = proc(self: ^mln_plugin.View, tile_id: mln_plugin.Tile_Id) -> f32 {
		f := container_of(self, Fake, "view")
		scale := float(f, 0.0, 2.0)
		line(f, "globe_extrude_scale %s = %s", tile_text(tile_id), b32(scale))
		return scale
	},
	height_meters_per_world_unit = proc(self: ^mln_plugin.View) -> f64 {
		f := container_of(self, Fake, "view")
		meters := pick(f, []f64{f64(NAN), -1.0, 0.0, 1e-7}) if chance(f, 20) else double(f, 1.0, 4.1e7)
		line(f, "height_meters_per_world_unit = %s", b64(meters))
		return meters
	},
}

projection_make :: proc(
	f: ^Fake,
	call: string,
	tile_id: mln_plugin.Tile_Id,
	transform: mln_plugin.Tile_Transform,
) -> (
	projection: mln_plugin.Projection_Ubo,
	err: mln_plugin.Error,
) {
	transform := transform
	line(
		f,
		"%s %s %s %d %d %d %s",
		call,
		tile_text(tile_id),
		floats(transform.translate[:]),
		int(transform.translate_anchor),
		int(transform.matrix_),
		int(transform.volume_depth),
		b32(transform.depth_setback),
	)
	fails(f, call) or_return
	for &x in projection.matrix_ {
		x = float(f, -1.0, 1.0)
	}
	projection.projection_transition = float(f, 0.0, 1.0)
	return projection, nil
}

four :: proc(f: ^Fake) -> (out: [4]f32) {
	for &x in out {
		x = float(f, -1.0, 1.0)
	}
	return out
}

@(rodata)
fake_frame_vtable := mln_plugin.Frame_VTable {
	info = proc(self: ^mln_plugin.Frame) -> (info: mln_plugin.Frame_Info) {
		f := container_of(self, Fake, "frame")
		info.terrain = f.env.terrain
		info.composites_with_frame_depth = f.env.composites
		info.has_ground = f.env.has_ground
		line(f, "frame info %d %d %d", int(info.terrain), int(info.composites_with_frame_depth), int(info.has_ground))
		return info
	},
	view = proc(self: ^mln_plugin.Frame) -> ^mln_plugin.View {
		f := container_of(self, Fake, "frame")
		line(f, "frame view")
		return &f.view
	},
	light = proc(self: ^mln_plugin.Frame) -> (light: mln_plugin.Light_Info) {
		f := container_of(self, Fake, "frame")
		light.anchor = .Map if chance(f, 50) else .Viewport
		switch next(f) % 10 {
		case 0:
		case 1:
			light.position = {NAN, 0.0, 1.0}
		case:
			for &x in light.position {
				x = float(f, -2.0, 2.0)
			}
		}
		light.color = paint_color(f)
		light.intensity = pick(f, units[:]) if chance(f, 40) else float(f, 0.0, 1.0)
		ambient: mln_plugin.Ambient_Light
		has_ambient := chance(f, 50)
		if has_ambient {
			ambient.color = paint_color(f)
			ambient.intensity = pick(f, units[:]) if chance(f, 40) else float(f, 0.0, 1.0)
			light.ambient = ambient
		}
		line(
			f,
			"light %d %s %s %s",
			int(light.anchor),
			floats(light.position[:]),
			color_text(light.color),
			b32(light.intensity),
		)
		if has_ambient {
			line(f, "ambient %s %s", color_text(ambient.color), b32(ambient.intensity))
		}
		return light
	},
	tile_projection = proc(
		self: ^mln_plugin.Frame,
		tile_id: mln_plugin.Tile_Id,
		transform: mln_plugin.Tile_Transform,
	) -> (
		projection: mln_plugin.Projection_Ubo,
		err: mln_plugin.Error,
	) {
		return projection_make(container_of(self, Fake, "frame"), "tile_projection", tile_id, transform)
	},
	shadow_frame = proc(
		self: ^mln_plugin.Frame,
	) -> (
		params: mln_plugin.Shadow_Params,
		receiver: mln_plugin.Shadow_Frame_Receiver,
		ok: bool,
	) {
		f := container_of(self, Fake, "frame")
		line(f, "shadow_frame %d", int(f.env.shadow))
		if !f.env.shadow {
			return {}, {}, false
		}
		first := four(f)
		second := four(f)
		params = {
			intensity        = first[0],
			ground_darkening = first[1],
			depth_bias       = first[3],
			penumbra         = second[0],
			texel_size       = second[1],
		}
		receiver.flat_z = four(f)
		for &row in receiver.globe_rows {
			row = four(f)
		}
		return params, receiver, true
	},
	shadow_map_texture = proc(self: ^mln_plugin.Frame) -> (texture: ^mln_plugin.Texture, err: mln_plugin.Error) {
		f := container_of(self, Fake, "frame")
		line(f, "shadow_map_texture")
		fails(f, "shadow_map_texture") or_return
		return texture_create(f, f.env.shadow_map), nil
	},
	shadow_caster_projection = proc(
		self: ^mln_plugin.Frame,
		tile_id: mln_plugin.Tile_Id,
		transform: mln_plugin.Tile_Transform,
	) -> (
		projection: mln_plugin.Projection_Ubo,
		err: mln_plugin.Error,
	) {
		return projection_make(container_of(self, Fake, "frame"), "shadow_caster_projection", tile_id, transform)
	},
	shadow_tile_receiver = proc(
		self: ^mln_plugin.Frame,
		tile_id: mln_plugin.Tile_Id,
		transform: mln_plugin.Tile_Transform,
	) -> (
		receiver: mln_plugin.Shadow_Tile_Receiver,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "frame")
		line(
			f,
			"shadow_tile_receiver %s %d %d",
			tile_text(tile_id),
			int(transform.matrix_),
			int(transform.volume_depth),
		)
		fails(f, "shadow_tile_receiver") or_return
		receiver.flat = four(f)
		receiver.globe = four(f)
		return receiver, nil
	},
}

// A tile's groups and anchors, now and then damaged.
geometry_make :: proc(f: ^Fake) -> Fake_Geometry {
	groups := make([]Resource_Group, int(0 if chance(f, 5) else 1 + next(f) % 3), context.temp_allocator)
	for &group in groups {
		group.resource_idx = u32(next(f) % 4)
		group.first_instance = u32(next(f) % 10)
		group.instance_count = u32(next(f) % 5)
	}
	anchors := tile_ring(f, 0 if chance(f, 5) else 1 + next(f) % 3)
	metadata := encode_tile_metadata(groups, anchors, context.temp_allocator)
	if chance(f, 8) {
		metadata = metadata[:next(f) % u64(len(metadata))]
	}
	return {geometry_backend = {&fake_geometry_vtable}, fake = f, metadata = metadata}
}

@(rodata)
fake_geometry_vtable := mln_plugin.Tile_Geometry_VTable {
	metadata = proc(self: ^mln_plugin.Tile_Geometry) -> []u8 {
		geometry := container_of(self, Fake_Geometry, "geometry_backend")
		line(geometry.fake, "metadata %d", len(geometry.metadata))
		return geometry.metadata
	},
	binder_interpolation_factor = proc(
		self: ^mln_plugin.Tile_Geometry,
		layer_id: string,
		paint_slot: u32,
		zoom: f32,
	) -> f32 {
		f := container_of(self, Fake_Geometry, "geometry_backend").fake
		factor := float(f, 0.0, 1.0)
		line(f, "binder_interpolation_factor %s %d %s = %s", layer_id, paint_slot, b32(zoom), b32(factor))
		return factor
	},
	binder_map_interpolation_factor = proc(
		self: ^mln_plugin.Tile_Geometry,
		layer_id: string,
		paint_slot: u32,
		key: string,
		zoom: f32,
	) -> f32 {
		f := container_of(self, Fake_Geometry, "geometry_backend").fake
		factor := float(f, 0.0, 1.0)
		line(
			f,
			"binder_map_interpolation_factor %s %d '%s' %s = %s",
			layer_id,
			paint_slot,
			key,
			b32(zoom),
			b32(factor),
		)
		return factor
	},
	binder_statistics_max_f32 = proc(
		self: ^mln_plugin.Tile_Geometry,
		layer_id: string,
		paint_slot: u32,
	) -> (
		value: f32,
		ok: bool,
	) {
		f := container_of(self, Fake_Geometry, "geometry_backend").fake
		line(f, "binder_statistics_max_f32 %s %d", layer_id, paint_slot)
		if absent(f, 40) {
			return {}, false
		}
		x := paint_number(f, paint_slot)
		line(f, "= %s", b32(x))
		return x, true
	},
}

tile_make :: proc(f: ^Fake) -> (tile: Fake_Tile) {
	tile.tile_backend = {&fake_tile_vtable}
	tile.fake = f
	tile.id = paint_tile_id(f)
	tile.draw_id = paint_tile_id(f)
	if !absent(f, 5) {
		tile.geometry = geometry_make(f)
	}
	return tile
}

// Up to three tiles, some of them none.
tiles_make :: proc(f: ^Fake) -> []Maybe(Fake_Tile) {
	tiles := make([]Maybe(Fake_Tile), int(next(f) % 4), context.temp_allocator)
	for &tile in tiles {
		if !chance(f, 8) {
			tile = tile_make(f)
		}
	}
	return tiles
}

@(rodata)
fake_tile_vtable := mln_plugin.Tile_VTable {
	id = proc(self: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
		tile := container_of(self, Fake_Tile, "tile_backend")
		line(tile.fake, "tile id %s", tile_text(tile.id))
		return tile.id
	},
	shadow_only = proc(_: ^mln_plugin.Tile) -> bool {return false},
	draw_id = proc(self: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
		tile := container_of(self, Fake_Tile, "tile_backend")
		line(tile.fake, "tile draw_id %s", tile_text(tile.draw_id))
		return tile.draw_id
	},
	has_data_for_pass = proc(self: ^mln_plugin.Tile, pass: mln_plugin.Render_Pass) -> bool {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		has_data := !absent(f, 5)
		line(f, "has_data_for_pass %d %d", int(pass), int(has_data))
		return has_data
	},
	geometry = proc(self: ^mln_plugin.Tile) -> ^mln_plugin.Tile_Geometry {
		tile := container_of(self, Fake_Tile, "tile_backend")
		line(tile.fake, "tile geometry")
		geometry, ok := &tile.geometry.?
		if !ok {
			return nil
		}
		return &geometry.geometry_backend
	},
	geometry_vertices = proc(
		self: ^mln_plugin.Tile,
		stream: mln_plugin.Vertex_Stream_Id,
	) -> ^mln_plugin.Vertex_Buffer {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		line(f, "geometry_vertices %d", u32(stream))
		if !has(f, "vertices", 5) {
			return nil
		}
		handle, id := handle_create(f, &fake_vertices_vtable, mln_plugin.Vertex_Buffer)
		line(f, "vertices %d", id)
		return handle
	},
	paint_attributes = proc(
		self: ^mln_plugin.Tile,
		res: ^mln_plugin.Resources,
		evaluated: ^mln_plugin.Evaluated_Layer,
	) -> ^mln_plugin.Paint_Attributes {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		line(f, "paint_attributes %s", mln_plugin.evaluated_layer_id(evaluated))
		if !has(f, "paint", 20) {
			return nil
		}
		handle, id := handle_create(f, &fake_paint_vtable, mln_plugin.Paint_Attributes)
		line(f, "paint %d", id)
		return handle
	},
	paint_attributes_with_keys = proc(
		self: ^mln_plugin.Tile,
		res: ^mln_plugin.Resources,
		evaluated: ^mln_plugin.Evaluated_Layer,
		keys: []mln_plugin.Tile_Paint_Attributes_With_Keys_Key,
	) -> ^mln_plugin.Paint_Attributes {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		line(f, "paint_attributes_with_keys %s", mln_plugin.evaluated_layer_id(evaluated))
		for key in keys {
			line(f, "key %d '%s'", key.paint_slot, key.key)
		}
		if !has(f, "paint", 20) {
			return nil
		}
		handle, id := handle_create(f, &fake_paint_vtable, mln_plugin.Paint_Attributes)
		line(f, "paint %d", id)
		return handle
	},
	resource = proc(self: ^mln_plugin.Tile, index: int) -> ^mln_plugin.Loaded_Resource {
		f := container_of(self, Fake_Tile, "tile_backend").fake
		line(f, "tile resource %d", index)
		if !has(f, "resource", 10) {
			return nil
		}
		handle, id := handle_create(f, &fake_loaded_vtable, mln_plugin.Loaded_Resource)
		loaded := container_of(handle, Fake_Handle(mln_plugin.Loaded_Resource), "handle")
		loaded.model = &f.models[index % len(f.models)]
		line(f, "resource %d", id)
		return handle
	},
}

@(rodata)
fake_paint_resources_vtable: mln_plugin.Paint_Resources_Backend_VTable

sampler_text :: proc(s: mln_plugin.Sampler_State) -> string {
	return fmt.tprintf(
		"%d %d %d %d %d",
		int(s.filter),
		int(s.wrap_u),
		int(s.wrap_v),
		s.max_anisotropy,
		int(s.mipmapped),
	)
}

@(rodata)
fake_resources_vtable := mln_plugin.Resources_VTable {
	create_ground_heights = proc(
		self: ^mln_plugin.Resources,
	) -> (
		heights: ^mln_plugin.Ground_Heights,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_ground_heights")
		fails(f, "create_ground_heights") or_return
		handle, id := handle_create(f, &fake_heights_vtable, mln_plugin.Ground_Heights)
		line(f, "heights %d", id)
		return handle, nil
	},
	create_vertices = proc(
		self: ^mln_plugin.Resources,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		buffer: ^mln_plugin.Vertex_Buffer,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_vertices %d %d %d %016x", vertex_count, stride, len(bytes_), fnv_hash(bytes_))
		fails(f, "create_vertices") or_return
		handle, id := handle_create(f, &fake_vertices_vtable, mln_plugin.Vertex_Buffer)
		line(f, "vertices %d", id)
		return handle, nil
	},
	create_indexes = proc(
		self: ^mln_plugin.Resources,
		indexes: []u16,
	) -> (
		buffer: ^mln_plugin.Index_Buffer,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_indexes %d %016x", len(indexes), fnv_hash(slice.to_bytes(indexes)))
		fails(f, "create_indexes") or_return
		handle, id := handle_create(f, &fake_indexes_vtable, mln_plugin.Index_Buffer)
		line(f, "indexes %d", id)
		return handle, nil
	},
	create_texture = proc(
		self: ^mln_plugin.Resources,
		format: mln_plugin.Texture_Format,
		sampler: mln_plugin.Sampler_State,
	) -> (
		texture: ^mln_plugin.Texture,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_texture %d %s", int(format), sampler_text(sampler))
		fails(f, "create_texture") or_return
		return texture_create(f, nil), nil
	},
	write_texture = proc(
		self: ^mln_plugin.Resources,
		texture: ^mln_plugin.Texture,
		data: []u8,
		width: u32,
		height: u32,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(f, "write_texture %d %d %d %d %016x", texture_number(texture), width, height, len(data), fnv_hash(data))
		return fails(f, "write_texture")
	},
	create_mesh = fake_create_mesh,
	mesh_set_texture = proc(
		self: ^mln_plugin.Resources,
		mesh: ^mln_plugin.Mesh,
		slot: mln_plugin.Texture_Slot,
		texture: ^mln_plugin.Texture,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		id := fmt.tprint(texture_number(texture)) if texture != nil else "none"
		line(f, "mesh_set_texture %d %d %s", handle_id(mesh), u32(slot), id)
		return fails(f, "mesh_set_texture")
	},
	mesh_set_sampler = proc(
		self: ^mln_plugin.Resources,
		mesh: ^mln_plugin.Mesh,
		slot: mln_plugin.Texture_Slot,
		sampler: mln_plugin.Sampler_State,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(f, "mesh_set_sampler %d %d %s", handle_id(mesh), u32(slot), sampler_text(sampler))
		return fails(f, "mesh_set_sampler")
	},
	mesh_set_paint = proc(
		self: ^mln_plugin.Resources,
		mesh: ^mln_plugin.Mesh,
		paint: ^mln_plugin.Paint_Attributes,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(f, "mesh_set_paint %d %d", handle_id(mesh), handle_id(paint))
		return fails(f, "mesh_set_paint")
	},
	apply_ground_heights = proc(
		self: ^mln_plugin.Resources,
		heights: ^mln_plugin.Ground_Heights,
		mesh: ^mln_plugin.Mesh,
		frame: ^mln_plugin.Frame,
		tile_id: mln_plugin.Tile_Id,
		attribute_name: string,
		centers: [][2]i16,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(
			f,
			"apply_ground_heights %d %d %s %s%s",
			handle_id(heights),
			handle_id(mesh),
			tile_text(tile_id),
			attribute_name,
			points(centers),
		)
		return fails(f, "apply_ground_heights")
	},
}

fake_create_mesh :: proc(
	self: ^mln_plugin.Resources,
	desc: ^mln_plugin.Mesh_Desc,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	bindings_text :: proc(f: ^Fake, kind: string, bindings: []mln_plugin.Vertex_Binding) {
		for b in bindings {
			buffer := handle_id(b.buffer)
			line(f, "%s binding %d %d %d", kind, buffer, b.stride, b.first_vertex)
			for a in b.attributes {
				line(f, "attribute %s %d %d", a.name, int(a.format), a.offset)
			}
		}
	}
	f := container_of(self, Fake, "resources")
	line(
		f,
		"create_mesh program %d variant %d defines [%s] paint %s color %d cull %d %d %d",
		program_id(desc.program),
		int(desc.projection_variant),
		strings.join(desc.extra_defines, " ", context.temp_allocator),
		fmt.tprint(handle_id(desc.paint_attributes)) if desc.paint_attributes != nil else "none",
		int(desc.color_mode),
		int(desc.cull_face_mode.enabled),
		int(desc.cull_face_mode.side),
		int(desc.cull_face_mode.winding),
	)
	bindings_text(f, "vertex", desc.vertex_bindings)
	bindings_text(f, "instance", desc.instance_bindings)
	for range in desc.ranges {
		line(f, "range %s", range_text(range))
	}
	for texture in desc.textures {
		line(f, "binds %d %d", u32(texture.slot), texture_number(texture.texture))
	}
	_, triangles := desc.draw_mode.(mln_plugin.Draw_Mode_Triangles)
	line(f, "triangles %d vertices %d indexes %d", int(triangles), desc.vertex_count, handle_id(desc.indexes))
	fails(f, "create_mesh") or_return
	handle, id := handle_create(f, &fake_mesh_vtable, mln_plugin.Mesh)
	line(f, "mesh %d", id)
	return handle, nil
}

tile_at :: proc(f: ^Fake, index: int) -> ^mln_plugin.Tile {
	line(f, "tile %d", index)
	tile, ok := &f.tiles[index].?
	if !ok {
		return nil
	}
	return &tile.tile_backend
}

@(rodata)
fake_update_vtable := mln_plugin.Update_Cx_Read_Backend_VTable {
	evaluated = proc(self: ^mln_plugin.Update_Cx_Read_Backend) -> ^mln_plugin.Evaluated_Layer {
		return &container_of(self, Fake, "update").evaluated
	},
	tile_count = proc(self: ^mln_plugin.Update_Cx_Read_Backend) -> int {
		f := container_of(self, Fake, "update")
		line(f, "tile_count %d", len(f.tiles))
		return len(f.tiles)
	},
	tile = proc(self: ^mln_plugin.Update_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
		return tile_at(container_of(self, Fake, "update"), index)
	},
}

@(rodata)
fake_bounds_vtable := mln_plugin.Update_Cx_Backend_VTable {
	set_elevation_bounds = proc(
		self: ^mln_plugin.Update_Cx_Backend,
		min_elevation, max_elevation: f32,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "bounds")
		line(f, "set_elevation_bounds %s %s", b32(min_elevation), b32(max_elevation))
		return fails(f, "set_elevation_bounds")
	},
}

@(rodata)
fake_read_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	tile_count = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend) -> int {
		f := container_of(self, Fake, "read")
		line(f, "tile_count %d", len(f.tiles))
		return len(f.tiles)
	},
	tile = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
		return tile_at(container_of(self, Fake, "read"), index)
	},
}

@(rodata)
fake_write_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	tile_resources_and_allocator = proc(
		self: ^mln_plugin.Prepare_Cx_Backend,
		tile_id: mln_plugin.Tile_Id,
	) -> (
		tile_resources: any,
		resources: ^mln_plugin.Resources,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "write")
		line(f, "tile_resources_and_allocator %s", tile_text(tile_id))
		fails(f, "tile_resources_and_allocator") or_return
		resources = &f.resources
		// Now and then another layer's.
		if absent(f, 4) {
			return any{&f.other, typeid_of(u32)}, resources, nil
		}
		for &kept in f.kept {
			if kept.id == tile_id {
				if value, ok := &kept.resources.?; ok {
					tile_resources = any{value, typeid_of(Gltf_Tile_Resources)}
				}
				break
			}
		}
		return tile_resources, resources, nil
	},
	take_tile_changes = proc(
		self: ^mln_plugin.Prepare_Cx_Backend,
		tile_id: mln_plugin.Tile_Id,
	) -> mln_plugin.Tile_Changes {
		f := container_of(self, Fake, "write")
		changes := u32(next(f) % 16)
		line(f, "take_tile_changes %s %d", tile_text(tile_id), changes)
		return transmute(mln_plugin.Tile_Changes)changes
	},
}

@(rodata)
fake_draws_vtable := mln_plugin.Draws_VTable {
	main = proc(self: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
		f := container_of(self, Fake, "draws")
		line(f, "main")
		return &f.group
	},
	shadow = proc(self: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
		f := container_of(self, Fake, "draws")
		line(f, "shadow")
		return &f.group
	},
}

@(rodata)
fake_group_vtable := mln_plugin.Draw_Group_VTable {
	push_at = proc(
		self: ^mln_plugin.Draw_Group,
		mesh: ^mln_plugin.Mesh,
		tile_id: mln_plugin.Tile_Id,
		projection: ^mln_plugin.Projection_Ubo,
		options: mln_plugin.Draw_Options,
		blocks: [][]u8,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "group")
		depth: string
		switch mode in options.depth {
		case mln_plugin.Depth_Mode_Layer:
			depth = "layer"
		case mln_plugin.Depth_Mode_Off:
			depth = "off"
		case mln_plugin.Depth_Mode_Volume:
			depth = "volume write" if mode.write else "volume"
		}
		line(
			f,
			"push_at %d %s %s %s order %d opaque %d depth %s clip %d",
			handle_id(mesh),
			tile_text(tile_id),
			floats(projection.matrix_[:]),
			b32(projection.projection_transition),
			options.order,
			int(options.opaque),
			depth,
			int(options.clip),
		)
		for block in blocks {
			line(f, "block %s", words(block))
		}
		return fails(f, "push_at")
	},
	set_block = proc(
		self: ^mln_plugin.Draw_Group,
		program: ^mln_plugin.Program,
		buffer_name: string,
		bytes_: []u8,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "group")
		line(f, "set_block %d %s %s", program_id(program), buffer_name, words(bytes_))
		return fails(f, "set_block")
	},
	set_composite = proc(self: ^mln_plugin.Draw_Group, composite: mln_plugin.Composite) -> mln_plugin.Error {
		f := container_of(self, Fake, "group")
		line(f, "set_composite %s %d %d", b32(composite.opacity), int(composite.blend), int(composite.frame_depth))
		return fails(f, "set_composite")
	},
}

@(rodata)
fake_decode_vtable := mln_plugin.Resource_Decode_Cx_VTable {
	bytes = proc(self: ^mln_plugin.Resource_Decode_Cx) -> []u8 {
		return container_of(self, Fake, "decode").file
	},
}

@(rodata)
fake_resource_builder_vtable := mln_plugin.Resource_Builder_VTable {
	add_buffer = proc(self: ^mln_plugin.Resource_Builder, bytes_: []u8) -> (index: int, err: mln_plugin.Error) {
		f := container_of(self, Fake, "resource_builder")
		line(f, "add_buffer %d %016x", len(bytes_), hash_words(bytes_))
		return 0, fails(f, "add_buffer")
	},
	add_encoded_image = proc(
		self: ^mln_plugin.Resource_Builder,
		bytes_: []u8,
		alpha: mln_plugin.Image_Alpha,
	) -> (
		index: int,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resource_builder")
		line(f, "add_encoded_image %d %d %016x", int(alpha), len(bytes_), fnv_hash(bytes_))
		return 0, fails(f, "add_encoded_image")
	},
}

@(rodata)
fake_build_vtable := mln_plugin.Tile_Build_Cx_VTable {
	mode = proc(self: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Map_Mode {
		f := container_of(self, Fake, "build")
		mode := mln_plugin.Map_Mode(next(f) % 3)
		line(f, "mode %d", int(mode))
		return mode
	},
	layer_count = proc(self: ^mln_plugin.Tile_Build_Cx) -> int {
		f := container_of(self, Fake, "build")
		count := int(next(f) % 4)
		line(f, "layer_count %d", count)
		return count
	},
	layer = proc(self: ^mln_plugin.Tile_Build_Cx, index: int) -> ^mln_plugin.Evaluated_Layer {
		f := container_of(self, Fake, "build")
		line(f, "layer %d", index)
		if absent(f, 15) {
			line(f, "none")
			return nil
		}
		return &f.evaluated
	},
	eval_draw_resource = proc(
		self: ^mln_plugin.Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: Maybe(u32),
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "build")
		line(f, "eval_draw_resource %d %d %d", layer_index, layout_slot, int(for_current_feature))
		fails(f, "eval_draw_resource") or_return
		if absent(f, 15) {
			line(f, "none")
			return nil, nil
		}
		index := u32(next(f) % 3)
		line(f, "= %d", index)
		return index, nil
	},
	feature_count = proc(self: ^mln_plugin.Tile_Build_Cx) -> int {
		f := container_of(self, Fake, "build")
		count := int(next(f) % 8)
		line(f, "feature_count %d", count)
		return count
	},
	load_feature = proc(
		self: ^mln_plugin.Tile_Build_Cx,
		selected_index: int,
		allocator: runtime.Allocator,
	) -> (
		info: mln_plugin.Loaded_Feature_Info,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "build")
		line(f, "load_feature %d", selected_index)
		fails(f, "load_feature") or_return
		feature_type := mln_plugin.Feature_Type.Point if chance(f, 85) else .Line_String
		ring_count := int(next(f) % 4)
		line(f, "type %d rings %d", int(feature_type), ring_count)
		return {
				feature_index = selected_index,
				feature_type = feature_type,
				ring_count = ring_count,
				id = mln_plugin.Feature_Id(strings.clone("a feature", allocator)),
			},
			nil
	},
	feature_ring = proc(self: ^mln_plugin.Tile_Build_Cx, ring_index: int) -> [][2]i16 {
		f := container_of(self, Fake, "build")
		line(f, "feature_ring %d", ring_index)
		if absent(f, 15) {
			return nil
		}
		ring := tile_ring(f, next(f) % 5)
		line(f, "=%s", points(ring))
		return ring
	},
	ground_frames = proc(
		self: ^mln_plugin.Tile_Build_Cx,
		at: [][2]i16,
		allocator: runtime.Allocator,
	) -> (
		frames: []Maybe(mln_plugin.Ground_Frame),
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "build")
		line(f, "ground_frames%s", points(at))
		fails(f, "ground_frames") or_return
		none := u64(100) if chance(f, 10) else 15
		frames = make([]Maybe(mln_plugin.Ground_Frame), len(at), allocator)
		for &found in frames {
			if absent(f, none) {
				line(f, "none")
				continue
			}
			frame := four(f)
			switch next(f) % 12 {
			case 0:
				frame = {}
			case 1:
				// Parallel, but for a small turn.
				k := float(f, -3.0, 3.0)
				turn := pick(f, []f32{0.0, 1e-7, 1e-5})
				frame[2] = frame[0] * k + turn
				frame[3] = frame[1] * k
			case 2:
				frame[1] = NAN
			}
			line(f, "= %s", floats(frame[:]))
			found = mln_plugin.Ground_Frame {
				east  = {frame[0], frame[1]},
				north = {frame[2], frame[3]},
			}
		}
		// Now and then fewer than the points.
		if absent(f, 5) {
			line(f, "one less")
			return frames[:len(frames) - 1], nil
		}
		return frames, nil
	},
	populate_binders = proc(self: ^mln_plugin.Tile_Build_Cx, vertex_count: int) -> mln_plugin.Error {
		f := container_of(self, Fake, "build")
		line(f, "populate_binders %d", vertex_count)
		return fails(f, "populate_binders")
	},
	index_current_feature = proc(self: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Error {
		f := container_of(self, Fake, "build")
		line(f, "index_current_feature")
		return fails(f, "index_current_feature")
	},
}

@(rodata)
fake_builder_vtable := mln_plugin.Tile_Geometry_Builder_VTable {
	add_vertices = proc(
		self: ^mln_plugin.Tile_Geometry_Builder,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		stream: mln_plugin.Vertex_Stream_Id,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "builder")
		line(f, "add_vertices %d %d %d %016x", vertex_count, stride, len(bytes_), fnv_hash(bytes_))
		return stream, fails(f, "add_vertices")
	},
	set_metadata = proc(self: ^mln_plugin.Tile_Geometry_Builder, bytes_: []u8) -> mln_plugin.Error {
		f := container_of(self, Fake, "builder")
		line(f, "set_metadata %d %016x", len(bytes_), fnv_hash(bytes_))
		return fails(f, "set_metadata")
	},
	set_max_elevation = proc(self: ^mln_plugin.Tile_Geometry_Builder, max_elevation: f32) -> mln_plugin.Error {
		f := container_of(self, Fake, "builder")
		line(f, "set_max_elevation %s", b32(max_elevation))
		return fails(f, "set_max_elevation")
	},
}

@(rodata)
fake_hit_vtable := mln_plugin.Hit_Cx_VTable {
	info = proc(self: ^mln_plugin.Hit_Cx) -> (info: mln_plugin.Hit_Info) {
		f := container_of(self, Fake, "hit")
		info.pixels_to_tile_units = 1.0
		info.feature_ring_count = int(next(f) % 4)
		info.has_ground = f.env.has_ground
		info.screen_geometry = f.screen
		line(f, "hit info %d %d", int(info.has_ground), info.feature_ring_count)
		return info
	},
	evaluated = proc(self: ^mln_plugin.Hit_Cx) -> ^mln_plugin.Evaluated_Layer {
		return &container_of(self, Fake, "hit").evaluated
	},
	view = proc(self: ^mln_plugin.Hit_Cx) -> ^mln_plugin.View {
		return &container_of(self, Fake, "hit").view
	},
	feature_ring = proc(self: ^mln_plugin.Hit_Cx, index: int) -> [][2]i16 {
		f := container_of(self, Fake, "hit")
		line(f, "feature_ring %d", index)
		if absent(f, 15) {
			return nil
		}
		ring := near_ring(f, next(f) % 4)
		line(f, "=%s", points(ring))
		return ring
	},
	eval_paint_f32 = proc(self: ^mln_plugin.Hit_Cx, slot: u32) -> (value: f32, err: mln_plugin.Error) {
		f := container_of(self, Fake, "hit")
		line(f, "eval_paint_f32 %d", slot)
		fails(f, "eval_paint_f32") or_return
		value = paint_number(f, slot)
		line(f, "= %s", b32(value))
		return value, nil
	},
	ground_height = proc(self: ^mln_plugin.Hit_Cx, point: [2]i16) -> f64 {
		f := container_of(self, Fake, "hit")
		height := double(f, -10.0, 100.0)
		line(f, "ground_height %d,%d = %s", point.x, point.y, b64(height))
		return height
	},
	viewport_point = proc(self: ^mln_plugin.Hit_Cx, x, y, elevation_m: f64) -> (point: [2]f32, ok: bool) {
		f := container_of(self, Fake, "hit")
		line(f, "viewport_point %s %s %s", b64(x), b64(y), b64(elevation_m))
		if absent(f, 10) {
			line(f, "none")
			return {}, false
		}
		point.x = float(f, -30.0, 90.0)
		point.y = float(f, -30.0, 90.0)
		line(f, "= %s", floats({point.x, point.y}))
		return point, true
	},
	shows = proc(self: ^mln_plugin.Hit_Cx, x, y, elevation_m: f64) -> bool {
		f := container_of(self, Fake, "hit")
		shows := chance(f, 40)
		line(f, "shows %s %s %s = %d", b64(x), b64(y), b64(elevation_m), int(shows))
		return shows
	},
}
