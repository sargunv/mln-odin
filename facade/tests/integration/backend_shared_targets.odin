#+test
#+private file
package mln_facade_tests_integration

// Shared targets declared by the style. A `test.copy` layer reads one and draws
// it onto the map, or into another target. Each test compares a style that
// draws through targets with one that draws the same layers on the map; over
// terrain, its `test.drape-probe` and `test.stand-probe` layers, which drape
// and stand on the ground, record what they read.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// A target's name.
Name :: distinct string // Owned.

// Frees the name, which is from `context.allocator`.
name_destroy :: proc(self: ^Name) {
	delete(string(self^))
	self^ = {}
}

// The text is memory from `context.allocator`; the error lives in temp memory.
name :: proc(value: ^mln_style.Convertible) -> (text: string, err: Maybe(mln_style.Convertible_Error)) {
	ok: bool
	text, ok = mln_style.convertible_to_string(value)
	if !ok {
		return "", mln_style.convertible_error_make("expected a target's name", context.temp_allocator)
	}
	return text, nil
}

source_member := mln_style.member_layer(
	Name,
	"test:source",
	proc(value: ^mln_style.Convertible, _: ^mln_style.Functions) -> (Name, Maybe(mln_style.Convertible_Error)) {
		text, err := name(value)
		return Name(text), err
	},
	name_destroy,
)

cull_both_member := mln_style.member_layer(
	bool,
	"test:cull-both",
	proc(value: ^mln_style.Convertible, _: ^mln_style.Functions) -> (bool, Maybe(mln_style.Convertible_Error)) {
		both, ok := mln_style.convertible_to_bool(value)
		if !ok {
			return false, mln_style.convertible_error_make("expected a boolean", context.temp_allocator)
		}
		return both, nil
	},
)

// The style half of `test.copy`, a layer without a source that draws its
// `test:source` target as it is: the marker of its `Style_Layer_Type_Type`.
Copy :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         struct{},
}

COPY_INFO :: mln_style.Layer_Type_Info {
	name      = "test.copy",
	source    = .None,
	from_json = true,
}

// Not written after start.
copy_style_layer_type := mln_style.Style_Layer_Type_Type(Copy) {
	INFO = COPY_INFO,
}

// The render half, which draws the target over the frame with the
// engine's layer composite program, texel for texel.
Copy_Layer :: struct {
	// The quad of the texture it last read.
	mesh: Maybe(Copy_Layer_Mesh), // Owned.
}

// The quad, and the texture that it draws.
Copy_Layer_Mesh :: struct {
	texture: mln_engine.Texture, // Owned.
	mesh:    mln_engine.Objects_Mesh, // Owned.
}

copy_layer_destroy :: proc(self: ^Copy_Layer) {
	if mesh, ok := &self.mesh.?; ok {
		mln_engine.store_shared_destroy(&mesh.texture)
		mln_engine.objects_mesh_destroy(&mesh.mesh)
	}
	self^ = {}
}

copy_layer_make :: proc(values: ^mln_engine.Layer_Values(Copy), allocator: runtime.Allocator) -> Copy_Layer {
	return {mesh = nil}
}

// The position of a corner of the quad.
@(rodata)
position_attributes := [1]mln_engine.Vertex_Attribute{{name = "pos", format = .Short2, offset = 0}}

copy_layer_prepare :: proc(
	self: ^Copy_Layer,
	cx: ^mln_engine.Render_Layer_Prepare_Cx(Copy, struct {}),
	tiles: []mln_engine.Frame_Tile(mln_engine.No_Tiles),
	out: ^mln_engine.Draws,
) {
	source := mln_style.members_get(&cx.values.style.members, &source_member)
	if source == nil do return
	texture, read := mln_engine.render_layer_prepare_cx_read_target(cx, string(source^))
	if !read do return
	defer mln_engine.store_shared_destroy(&texture)
	mesh, made := &self.mesh.?
	if !made || !mln_engine.store_shared_equal(&mesh.texture, &texture) {
		program := &mln_engine.programs_layer_composite
		res := &cx.res
		shader := mln_engine.resources_shader_key(res, program, {}, .Mercator)
		corners := [4][2]i16{{0, 0}, {1, 0}, {0, 1}, {1, 1}}
		vertices := mln_engine.resources_vertices(res, corners[:])
		defer mln_engine.vertex_buffer_destroy(&vertices)
		indexes := mln_engine.resources_indexes(res, {0, 1, 2, 1, 2, 3})
		textures: mln_engine.Textures
		image_slot, has_image := mln_gfx.program_texture_slot(program, "image")
		backdrop_slot, has_backdrop := mln_gfx.program_texture_slot(program, "backdrop")
		assert(has_image && has_backdrop)
		textures[image_slot] = mln_engine.store_shared_clone(&texture)
		textures[backdrop_slot] = mln_engine.store_shared_clone(&texture)
		cull_both := mln_style.members_get(&cx.values.style.members, &cull_both_member)
		cull_face_mode := mln_gfx.CULL_FACE_MODE_DISABLED
		cull_face_mode.enabled = cull_both^ if cull_both != nil else false
		cull_face_mode.side = .Front_And_Back
		bindings := make([dynamic]mln_engine.Vertex_Binding)
		append(&bindings, mln_engine.vertex_binding_make(&vertices, size_of([2]i16), position_attributes[:]))
		ranges := make([dynamic]mln_engine.Draw_Range)
		append(&ranges, mln_engine.draw_range_indexes(6))
		drawn := mln_engine.resources_mesh(
			res,
			mln_engine.Mesh_Desc {
				shader = shader,
				color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
				cull_face_mode = cull_face_mode,
				mode = mln_gfx.DRAW_MODE_TRIANGLES,
				vertices = bindings,
				vertex_count = len(corners),
				instances = nil,
				indexes = indexes,
				ranges = ranges,
				textures = textures,
			},
		)
		copy_layer_destroy(self)
		self.mesh = Copy_Layer_Mesh{mln_engine.store_shared_clone(&texture), drawn}
		mesh = &self.mesh.?
	}
	props := mln_engine.Layer_Composite_UBO {
		opacity = 1.0,
		blend   = i32(mln_engine.Layer_Composite_Blend_Mode.None),
		pad2    = 0.0,
		pad3    = 0.0,
	}
	group := &out.main
	mln_engine.group_push(group, &mesh.mesh, mln_engine.DRAW_DEFAULT)
	mln_engine.group_block(group, &mln_engine.layer_composite_ubo_block, &props)
}

copy_layer_type := mln_engine.Layer_Type(Copy_Layer, Copy, mln_engine.No_Tiles, struct {}) {
	style   = &copy_style_layer_type,
	new     = copy_layer_make,
	prepare = copy_layer_prepare,
	destroy = copy_layer_destroy,
}

// The style half of the probes, layers without a source that read their
// `test:source` target and draw nothing: `test.drape-probe`'s drape over
// terrain, and `test.stand-probe`'s stand on its ground and hide behind it.
Probe :: struct($DRAPES: bool) {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         struct{},
}

probe_info :: proc "contextless" ($DRAPES: bool) -> mln_style.Layer_Type_Info {
	return {name = "test.drape-probe" when DRAPES else "test.stand-probe", source = .None, from_json = true}
}

drape_probe_style_layer_type := mln_style.Style_Layer_Type_Type(Probe(true)) {
	INFO = probe_info(true),
}
stand_probe_style_layer_type := mln_style.Style_Layer_Type_Type(Probe(false)) {
	INFO = probe_info(false),
}

// What a probe saw as it made its draws.
Seen :: struct {
	// Whether it read its target.
	read:         bool,
	// Whether its draws stand on the ground.
	stands:       bool,
	// Whether the frame's ground has the depth that it hides behind.
	ground_depth: bool,
}

// The id of a probe, and what it saw.
Probe_Sight :: struct {
	id:   string, // Owned.
	seen: Seen,
}

// What the probes saw, by layer id, in the order they made their draws. Its
// memory is `support.process_allocator()`'s.
probes_seen: struct {
	mutex: sync.Mutex,
	seen:  [dynamic]Probe_Sight, // guarded by mutex. Owned.
}

// What the probe `id` saw, in the order it made its draws. In temp memory.
@(require_results)
seen :: proc(id: string) -> []Seen {
	of_id := make([dynamic]Seen, context.temp_allocator)
	all := &probes_seen
	sync.guard(&all.mutex)
	for entry in all.seen {
		if entry.id == id {
			append(&of_id, entry.seen)
		}
	}
	return of_id[:]
}

Probe_Layer :: struct($DRAPES: bool) {}

probe_layer_terrain :: proc "contextless" ($DRAPES: bool) -> mln_engine.On_Terrain {
	when DRAPES {
		return mln_engine.On_Terrain_Drapes{}
	} else {
		return mln_engine.Render_Layer_Ground_Depth.Occlusion
	}
}

probe_layer_make :: proc(
	values: ^mln_engine.Layer_Values(Probe($DRAPES)),
	allocator: runtime.Allocator,
) -> Probe_Layer(DRAPES) {
	return {}
}

probe_layer_prepare :: proc(
	self: ^Probe_Layer($DRAPES),
	cx: ^mln_engine.Render_Layer_Prepare_Cx(Probe(DRAPES), struct {}),
	tiles: []mln_engine.Frame_Tile(mln_engine.No_Tiles),
	out: ^mln_engine.Draws,
) {
	style := cx.values.style
	read := false
	if source := mln_style.members_get(&style.members, &source_member); source != nil {
		texture: mln_engine.Texture
		texture, read = mln_engine.render_layer_prepare_cx_read_target(cx, string(source^))
		mln_engine.store_shared_destroy(&texture)
	}
	stands := mln_gfx.projection_variant_stands(cx.base.projection_variant)
	ground := cx.frame.ground
	ground_depth := ground != nil && mln_engine.frame_ground_depth(ground) != nil
	all := &probes_seen
	sync.guard(&all.mutex)
	allocator := support.process_allocator()
	if all.seen.allocator.procedure == nil {
		all.seen = make([dynamic]Probe_Sight, allocator)
	}
	append(&all.seen, Probe_Sight{strings.clone(style.id, allocator), {read, stands, ground_depth}})
}

drape_probe_layer_type := mln_engine.Layer_Type(Probe_Layer(true), Probe(true), mln_engine.No_Tiles, struct {}) {
	style   = &drape_probe_style_layer_type,
	TERRAIN = probe_layer_terrain(true),
	new     = probe_layer_make,
	prepare = probe_layer_prepare,
}
stand_probe_layer_type := mln_engine.Layer_Type(Probe_Layer(false), Probe(false), mln_engine.No_Tiles, struct {}) {
	style   = &stand_probe_style_layer_type,
	TERRAIN = probe_layer_terrain(false),
	new     = probe_layer_make,
	prepare = probe_layer_prepare,
}

// Asserts that a warning names the layer `id` and says what it does,
// `does`.
assert_warned :: proc(t: ^testing.T, id: string, does: string, loc := #caller_location) {
	logged := warnings()
	named := strings.concatenate({"layer_id=", id}, context.temp_allocator)
	warned := false
	for warning in logged {
		if !strings.contains(warning, does) {
			continue
		}
		for field in strings.split(warning, " ", context.temp_allocator) {
			warned ||= field == named
		}
	}
	testing.expectf(t, warned, "no warning that \"%s\" %s in %v", id, does, logged, loc = loc)
}

SIZE :: mln_style.Size {
	width  = 96,
	height = 64,
}

// A still map of `style` at `pixel_ratio`, with the built-ins and the
// tests' extension, and an attached offscreen target. Free it with
// `fixture_destroy`.
Fixture :: struct {
	map_:     mln_rs.Map `debug:"map"`, // Owned.
	_context: mln_rs.Context, // Owned.
}

fixture_destroy :: proc(self: ^Fixture) {
	mln_engine.map_destroy(&self.map_)
	mln_engine.context_destroy(&self._context)
	self^ = {}
}

@(require_results)
fixture_make :: proc(style: string, pixel_ratio: f32) -> Fixture {
	return fixture_with_resources(style, pixel_ratio, nil)
}

// A map of `style` whose resources are DEM tiles of `height` metres
// everywhere, a multiple of 0.1 from −10000.
@(require_results)
fixture_over_dem :: proc(style: string, height: f64) -> Fixture {
	return fixture_with_resources(style, 1.0, dem(height))
}

// A map of `style` whose every resource is `resource`, if any (nil: None).
// Takes ownership of `resource`, a strong reference.
@(require_results)
fixture_with_resources :: proc(style: string, pixel_ratio: f32, resource: mln_engine.Data) -> Fixture {
	warnings()
	builder := mln_engine.registry_builder_make()
	expect_ok(mln_builtins.register_builtins(&builder))
	mln_engine.registry_builder_enable_experimental_style(&builder)
	expect_ok(mln_engine.registry_builder_add_member(&builder, &source_member))
	expect_ok(mln_engine.registry_builder_add_member(&builder, &cull_both_member))
	expect_ok(mln_engine.registry_builder_add_layer_type(&builder, &copy_layer_type))
	expect_ok(mln_engine.registry_builder_add_layer_type(&builder, &drape_probe_layer_type))
	expect_ok(mln_engine.registry_builder_add_layer_type(&builder, &stand_probe_layer_type))
	context_options: mln_rs.Context_Options
	context_, context_err := mln_engine.context_with_registry(
		&context_options,
		mln_engine.registry_builder_build(builder),
	)
	expect_ok(context_err)
	if resource != nil {
		provider := support.closure_create(resource, proc(env: rawptr, request: mln_rs.Resource_Request) {
			response := mln_engine.response_ok(support.arc_clone((^mln_engine.Data)(env)^))
			_ = mln_engine.resource_request_respond(request, response)
		}, proc(env: ^mln_engine.Data) {
			support.arc_release(env^)
		})
		mln_engine.context_set_resource_provider(&context_, mln_engine.resource_provider_from_closure(provider))
	}
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	options.size = SIZE
	options.scale_factor = f64(pixel_ratio)
	map_, map_err := mln_engine.context_create_map(&context_, options)
	expect_ok(map_err)
	settings := mln_engine.Camera_Settings_Options {
		max_pitch = mln_rs.Pitch_Limit(f64(60.0)),
		bearing   = mln_rs.Bearing_Limit(mln_engine.Bearing_Limit_Free{}),
	}
	expect_ok(mln_engine.map_set_camera_settings(&map_, &settings))
	expect_ok(mln_engine.map_set_style_json(&map_, style))
	target := mln_engine.Map_Target_Offscreen {
		size   = SIZE,
		device = test_device(),
	}
	expect_ok(mln_engine.map_set_target(&map_, target))
	return {map_ = map_, _context = context_}
}

// Free the image with `mln_style.bitmap_image_destroy`.
@(require_results)
fixture_render :: proc(self: ^Fixture) -> mln_style.Premultiplied_Image {
	image, err := mln_engine.map_render_still(&self.map_)
	expect_ok(err)
	return image
}

// Sets the property `name` of the layer `layer` to `json_`.
fixture_set :: proc(self: ^Fixture, layer: string, name: string, json_: string) {
	expect_ok(mln_engine.map_set_style_layer_property(&self.map_, layer, name, json_))
}

// A PNG DEM tile of `height` metres everywhere: a strong reference.
@(require_results)
dem :: proc(height: f64) -> mln_engine.Data {
	// In the Mapbox encoding, a height is (R · 65536 + G · 256 + B) · 0.1 −
	// 10000 metres.
	encoded := support.saturating_cast(u32, math.round((height + 10000.0) * 10.0))
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {8, 8})
	defer mln_style.bitmap_image_destroy(&image)
	for i := 0; i < len(image.data); i += 4 {
		copy(image.data[i:], []u8{u8(encoded >> 16 & 0xff), u8(encoded >> 8 & 0xff), u8(encoded & 0xff), 255})
	}
	return mln_wire.shared_bytes_create(mln_engine.encode_png(&image))
}

// The image of `style` once loaded. Free it with
// `mln_style.bitmap_image_destroy`.
@(require_results)
render :: proc(style: string) -> mln_style.Premultiplied_Image {
	fixture := fixture_make(style, 1.0)
	defer fixture_destroy(&fixture)
	return fixture_render(&fixture)
}

// What a new fixture of `style` over a DEM of `height` renders.
@(require_results)
render_over_dem :: proc(style: string, height: f64) -> mln_style.Premultiplied_Image {
	fixture := fixture_over_dem(style, height)
	defer fixture_destroy(&fixture)
	return fixture_render(&fixture)
}

// A square, a line across it and a point beside its center, which is the
// corner of four tiles at the styles' zoom: draws that clip to their tiles
// meet there.
SHAPES :: `"shapes":{"type":"geojson","data":{"type":"FeatureCollection","features":[
    {"type":"Feature","properties":{},"geometry":{"type":"Polygon","coordinates":[[[-30,-30],[30,-30],[30,30],[-30,30],[-30,-30]]]}},
    {"type":"Feature","properties":{},"geometry":{"type":"LineString","coordinates":[[-50,-40],[50,40]]}},
    {"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[15,-15]}}]}}`

BACKGROUND :: `{"id":"background","type":"background","paint":{"background-color":"#ffffff"}}`
FILL :: `{"id":"fill","type":"fill","source":"shapes","filter":["==",["geometry-type"],"Polygon"],
    "paint":{"fill-color":"#3080c0","fill-opacity":0.8}}`
LINE :: `{"id":"line","type":"line","source":"shapes","filter":["==",["geometry-type"],"LineString"],
    "paint":{"line-color":"#c03020","line-width":4}}`
CIRCLE :: `{"id":"circle","type":"circle","source":"shapes","filter":["==",["geometry-type"],"Point"],
    "paint":{"circle-color":"#20a040","circle-radius":6,"circle-stroke-width":1,"circle-stroke-color":"#000000"}}`
// A translucent fill that the tests draw on the map, above layers drawn
// into targets.
TOP :: `{"id":"top","type":"fill","source":"shapes","filter":["==",["geometry-type"],"Polygon"],
    "paint":{"fill-color":"#ffc000","fill-opacity":0.4,"fill-translate":[8,8]}}`

// The target `t` alone, a style's `org.maplibre.mlnrs:targets`.
T :: `[{"id":"t"}]`

// `text` with the first `from` as `to`. In temp memory.
@(require_results)
replace_first :: proc(text, from, to: string) -> string {
	replaced, _ := strings.replace(text, from, to, 1, context.temp_allocator)
	return replaced
}

// A style of `layers` over the shapes, which declares the targets
// `targets`, a JSON array, unless it is nil. In temp memory.
@(require_results)
style :: proc(targets: Maybe(string), layers: []string) -> string {
	declared := ""
	if list, ok := targets.?; ok {
		declared = strings.concatenate({`"org.maplibre.mlnrs:targets":`, list, ","}, context.temp_allocator)
	}
	return strings.concatenate(
		{
			`{"version":8,"zoom":0.5,`,
			declared,
			`"sources":{` + SHAPES + `},"layers":[`,
			strings.join(layers, ",", context.temp_allocator),
			"]}",
		},
		context.temp_allocator,
	)
}

// `layer`, a layer's JSON, drawn into the target `to`, with `paint` added
// to its paint values, a JSON object's members. In temp memory.
@(require_results)
layer :: proc(layer: string, to: Maybe(string), paint: string) -> string {
	layer := layer
	if paint != "" {
		layer = replace_first(
			layer,
			`"paint":{`,
			strings.concatenate({`"paint":{`, paint, ","}, context.temp_allocator),
		)
	}
	if target, ok := to.?; ok {
		return replace_first(
			layer,
			"{",
			strings.concatenate({`{"org.maplibre.mlnrs:destination-target":"`, target, `",`}, context.temp_allocator),
		)
	}
	return layer
}

// A `test.copy` layer `id`, which draws `source` into `to`. In temp memory.
@(require_results)
copy_ :: proc(id: string, source: string, to: Maybe(string)) -> string {
	return layer(fmt.tprintf(`{{"id":"%s","type":"test.copy","test:source":"%s"}}`, id, source), to, "")
}

// The background, and `layers` above it. In temp memory.
@(require_results)
on_map :: proc(layers: []string) -> []string {
	list := make([dynamic]string, context.temp_allocator)
	append(&list, BACKGROUND)
	append(&list, ..layers)
	return list[:]
}

// How far apart `a` and `b`'s channels are at most, in 255ths.
@(require_results)
distance :: proc(t: ^testing.T, a, b: ^mln_style.Premultiplied_Image, loc := #caller_location) -> u8 {
	if !testing.expect_value(t, a.size, b.size, loc) do return max(u8)
	apart: u8
	for i in 0 ..< min(len(a.data), len(b.data)) {
		x, y := a.data[i], b.data[i]
		apart = max(apart, max(x, y) - min(x, y))
	}
	return apart
}

// Asserts that `image` is `expected` to within 2/255 a channel, and that it
// shows more than the background: the draws through the targets happened. Takes
// ownership of `image`.
assert_draws_as :: proc(
	t: ^testing.T,
	image: mln_style.Premultiplied_Image,
	expected: ^mln_style.Premultiplied_Image,
	loc := #caller_location,
) {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	background_alone := true
	for channel in image.data {
		background_alone &&= channel == 255
	}
	testing.expect(t, !background_alone, "the image shows the background alone", loc = loc)
	apart := distance(t, &image, expected, loc)
	testing.expectf(t, apart <= 2, "the image differs from the expected one by %d/255", apart, loc = loc)
}

// Checks that `image` equals `expected`, pixel by pixel. Takes ownership of
// `image`.
assert_equals :: proc(
	t: ^testing.T,
	image: mln_style.Premultiplied_Image,
	expected: ^mln_style.Premultiplied_Image,
	loc := #caller_location,
) {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, distance(t, &image, expected, loc), 0, loc)
}

// The fill, line and circle drawn into the target `t`, a reader of `t` at
// `at` among them, 0 below them all, or none (nil), and the translucent fill on
// the map above them. In temp memory.
@(require_results)
shapes_through_t :: proc(at: Maybe(int)) -> string {
	layers := make([dynamic]string, context.temp_allocator)
	append(&layers, layer(FILL, "t", ""), layer(LINE, "t", ""), layer(CIRCLE, "t", ""))
	if index, ok := at.?; ok {
		inject_at(&layers, index, copy_("copy", "t", nil))
	}
	inject_at(&layers, 0, BACKGROUND)
	append(&layers, TOP)
	return style(T, layers[:])
}

@(test)
backend__shared_targets__layers_of_several_types_drawn_into_a_target_and_read_back_draw_as_on_the_map :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	expected := render(style(nil, on_map({FILL, LINE, CIRCLE, TOP})))
	defer mln_style.bitmap_image_destroy(&expected)
	assert_draws_as(t, render(shapes_through_t(3)), &expected)
	// Without a reader, what the layers draw shows nowhere.
	without_reader := render(style(nil, on_map({TOP})))
	defer mln_style.bitmap_image_destroy(&without_reader)
	assert_equals(t, render(shapes_through_t(nil)), &without_reader)

	// A layer drawn as a whole draws so in its target.
	paint := `"fill-layer-opacity":0.5`
	whole := render(style(nil, {BACKGROUND, layer(FILL, nil, paint)}))
	defer mln_style.bitmap_image_destroy(&whole)
	layers := []string{BACKGROUND, layer(FILL, "t", paint), copy_("copy", "t", nil)}
	assert_draws_as(t, render(style(T, layers)), &whole)
}

@(test)
backend__shared_targets__culling_both_faces_draws_neither_winding_of_a_quad :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	reader := `{"id":"copy","type":"test.copy","test:source":"t","test:cull-both":true}`
	image := render(style(T, {BACKGROUND, layer(FILL, "t", ""), reader}))
	background := render(style(nil, on_map({})))
	defer mln_style.bitmap_image_destroy(&background)
	assert_equals(t, image, &background)
}

@(test)
backend__shared_targets__a_reader_below_the_layers_that_draw_its_target_reads_what_they_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	above := render(shapes_through_t(3))
	below := render(shapes_through_t(0))
	defer mln_style.bitmap_image_destroy(&below)
	assert_equals(t, above, &below)
}

@(test)
backend__shared_targets__a_target_drawn_from_another_reads_what_their_layers_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	expected := render(style(nil, on_map({FILL, LINE})))
	defer mln_style.bitmap_image_destroy(&expected)
	// The reader of `b` at the bottom, `b`'s writer reading `a` in the
	// middle and `a`'s writers at the top.
	layers := []string {
		BACKGROUND,
		copy_("copy-b", "b", nil),
		copy_("copy-a", "a", "b"),
		layer(FILL, "a", ""),
		layer(LINE, "a", ""),
	}
	assert_draws_as(t, render(style(`[{"id":"a"},{"id":"b"}]`, layers)), &expected)
}

@(test)
backend__shared_targets__a_route_that_would_make_a_target_read_what_it_draws_draws_on_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	expected := render(style(nil, on_map({FILL})))
	defer mln_style.bitmap_image_destroy(&expected)
	targets := `[{"id":"a"},{"id":"b"}]`
	// `cycle-down` would draw `a` from `b`, which `cycle-up` draws from `a`.
	layers := []string{BACKGROUND, layer(FILL, "a", ""), copy_("cycle-up", "a", "b"), copy_("cycle-down", "b", "a")}
	assert_draws_as(t, render(style(targets, layers)), &expected)
	assert_warned(t, "cycle-down", "draws on the map")

	itself := []string{BACKGROUND, layer(FILL, "a", ""), copy_("cycle-self", "a", "a")}
	assert_draws_as(t, render(style(targets, itself)), &expected)
	assert_warned(t, "cycle-self", "draws on the map")
}

HEATMAP :: `{"id":"heatmap","type":"heatmap","source":"shapes","filter":["==",["geometry-type"],"Point"],
    "paint":{"heatmap-radius":20,"heatmap-opacity":0.7}}`

@(test)
backend__shared_targets__a_heatmap_drawn_into_a_target_and_read_back_draws_as_on_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	expected := render(style(nil, on_map({HEATMAP})))
	defer mln_style.bitmap_image_destroy(&expected)
	layers := []string{BACKGROUND, layer(HEATMAP, "t", ""), copy_("copy", "t", nil)}
	assert_draws_as(t, render(style(T, layers)), &expected)
}

@(test)
backend__shared_targets__layers_that_draw_on_the_map_alone_or_of_an_undeclared_target_draw_on_the_map :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	extrusion := `{"id":"extrusion","type":"fill-extrusion","source":"shapes",
        "filter":["==",["geometry-type"],"Polygon"],"paint":{"fill-extrusion-color":"#808080","fill-extrusion-height":100000}}`
	unknown := replace_first(LINE, `"id":"line"`, `"id":"misrouted"`)
	expected := render(style(nil, on_map({extrusion, unknown})))
	defer mln_style.bitmap_image_destroy(&expected)
	layers := []string{BACKGROUND, layer(extrusion, "t", ""), layer(unknown, "nowhere", ""), copy_("copy", "t", nil)}
	assert_equals(t, render(style(T, layers)), &expected)
	assert_warned(t, "extrusion", "draws on the map")
	assert_warned(t, "misrouted", "draws on the map")
}

@(test)
backend__shared_targets__a_layer_whose_blend_reads_its_backdrop_draws_on_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	paint := `"fill-layer-blend":"multiply"`
	fill := replace_first(FILL, `"id":"fill"`, `"id":"multiplied"`)
	expected := render(style(nil, {BACKGROUND, TOP, layer(fill, nil, paint)}))
	defer mln_style.bitmap_image_destroy(&expected)
	layers := []string{BACKGROUND, TOP, layer(fill, "t", paint), copy_("copy", "t", nil)}
	assert_equals(t, render(style(T, layers)), &expected)
	assert_warned(t, "multiplied", "draws on the map")
}

@(test)
backend__shared_targets__shared_targets_follow_the_frames_size_and_pixel_ratio :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	on_the_map := fixture_make(style(nil, on_map({FILL, LINE, CIRCLE, TOP})), 2.0)
	defer fixture_destroy(&on_the_map)
	expected := fixture_render(&on_the_map)
	defer mln_style.bitmap_image_destroy(&expected)
	testing.expect_value(t, expected.size, {SIZE.width * 2, SIZE.height * 2})
	through_t := fixture_make(shapes_through_t(3), 2.0)
	defer fixture_destroy(&through_t)
	assert_draws_as(t, fixture_render(&through_t), &expected)
}

// The premultiplied RGBA of the pixel at the center of `image`.
@(require_results)
center :: proc(image: ^mln_style.Premultiplied_Image) -> (rgba: [4]u8) {
	offset := int((image.size.height / 2 * image.size.width + image.size.width / 2) * 4)
	copy(rgba[:], image.data[offset:offset + 4])
	return rgba
}

WHITE :: [4]u8{255, 255, 255, 255}

@(test)
backend__shared_targets__an_edit_adds_and_removes_a_route :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	DESTINATION :: "org.maplibre.mlnrs:destination-target"
	layers := []string{BACKGROUND, replace_first(FILL, `"id":"fill"`, `"id":"edited"`), copy_("copy", "t", nil)}
	fixture := fixture_make(style(T, layers), 1.0)
	defer fixture_destroy(&fixture)
	on_the_map := fixture_render(&fixture)
	defer mln_style.bitmap_image_destroy(&on_the_map)
	testing.expect(t, center(&on_the_map) != WHITE)

	fixture_set(&fixture, "edited", DESTINATION, `"t"`)
	assert_draws_as(t, fixture_render(&fixture), &on_the_map)
	// The fill draws into the target alone: without its reader it shows
	// nowhere.
	fixture_set(&fixture, "copy", "visibility", `"none"`)
	nowhere := fixture_render(&fixture)
	defer mln_style.bitmap_image_destroy(&nowhere)
	testing.expect_value(t, center(&nowhere), WHITE)
	fixture_set(&fixture, "copy", "visibility", `"visible"`)

	fixture_set(&fixture, "edited", DESTINATION, "null")
	assert_equals(t, fixture_render(&fixture), &on_the_map)

	// A style that stops declaring the fill's target draws it on the map.
	fixture_set(&fixture, "edited", DESTINATION, `"t"`)
	expect_ok(mln_engine.map_set_style_root_property(&fixture.map_, "org.maplibre.mlnrs:targets", "[]"))
	assert_equals(t, fixture_render(&fixture), &on_the_map)
	assert_warned(t, "edited", "draws on the map")
}

@(test)
backend__shared_targets__a_solid_background_drawn_into_a_target_leaves_the_frame_uncleared :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	cleared := render(style(T, {}))
	defer mln_style.bitmap_image_destroy(&cleared)
	assert_equals(t, render(style(T, {layer(BACKGROUND, "t", "")})), &cleared)
	background := render(style(nil, on_map({})))
	defer mln_style.bitmap_image_destroy(&background)
	assert_equals(t, render(style(T, {layer(BACKGROUND, "t", ""), copy_("copy", "t", nil)})), &background)
}

@(test)
backend__shared_targets__a_reader_of_an_undeclared_target_draws_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	background := render(style(nil, on_map({})))
	defer mln_style.bitmap_image_destroy(&background)
	layers := []string{BACKGROUND, layer(FILL, "t", ""), copy_("lost", "elsewhere", nil)}
	assert_equals(t, render(style(T, layers)), &background)
	assert_warned(t, "lost", "reads nothing")
}

// A style of `layers` over the shapes and a terrain of the DEM tiles'
// source, which declares the target `t`. In temp memory.
@(require_results)
terrain_style :: proc(layers: []string) -> string {
	return terrain_style_at(`"zoom":0.5`, layers)
}

// `terrain_style` with the camera `camera`, the members of a style's
// camera.
@(require_results)
terrain_style_at :: proc(camera: string, layers: []string) -> string {
	DEM :: `"dem":{"type":"raster-dem","tiles":["dem/{z}/{x}/{y}.png"],"tileSize":256,"maxzoom":10}`
	return strings.concatenate(
		{
			`{"version":8,`,
			camera,
			`,"org.maplibre.mlnrs:targets":[{"id":"t"}],"terrain":{"source":"dem"},"sources":{` +
			SHAPES +
			"," +
			DEM +
			`},"layers":[`,
			strings.join(layers, ",", context.temp_allocator),
			"]}",
		},
		context.temp_allocator,
	)
}

@(test)
backend__shared_targets__a_layer_reads_no_target_in_a_drape :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	layers :: proc(id: string) -> [3]string {
		probe := fmt.tprintf(`{{"id":"%s","type":"test.drape-probe","test:source":"t"}}`, id)
		return {BACKGROUND, layer(FILL, "t", ""), probe}
	}
	over_terrain := layers("draped")
	image_destroy(render_over_dem(terrain_style(over_terrain[:]), 0.0))
	draped := seen("draped")
	testing.expect(t, len(draped) != 0, "the probe made no draws in a drape")
	for saw in draped {
		testing.expectf(t, !saw.read, "a drape read a target: %v", draped)
	}
	// Without terrain, the probe reads the target in the map's frame.
	on_flat_ground := layers("flat")
	image_destroy(render(style(T, on_flat_ground[:])))
	read := false
	for saw in seen("flat") {
		read ||= saw.read
	}
	testing.expect(t, read)
}

// Checks what the probe `id` saw at its last draws.
expect_last_seen :: proc(t: ^testing.T, id: string, expected: Seen, loc := #caller_location) {
	of_id := seen(id)
	if testing.expect(t, len(of_id) != 0, "the probe made its draws", loc = loc) {
		testing.expect_value(t, of_id[len(of_id) - 1], expected, loc)
	}
}

@(test)
backend__shared_targets__a_standing_layer_whose_route_is_refused_for_a_cycle_stands_on_the_ground :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	// The probe would draw `t` from `t`, and is the frame's only layer that
	// stands.
	probe := layer(`{"id":"standing","type":"test.stand-probe","test:source":"t"}`, "t", "")
	image_destroy(render_over_dem(terrain_style({BACKGROUND, probe}), 0.0))
	assert_warned(t, "standing", "draws on the map")
	expect_last_seen(t, "standing", {read = true, stands = true, ground_depth = true})
}

@(test)
backend__shared_targets__a_standing_layer_drawn_into_a_target_and_read_back_stands_on_the_ground_as_on_the_map :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	// Pitched over the point, 3 km up, where its height moves it by tens of
	// pixels.
	CAMERA :: `"center":[15,-15],"zoom":10,"pitch":60`
	over_dem :: proc(layers: []string) -> mln_style.Premultiplied_Image {
		return render_over_dem(terrain_style_at(CAMERA, layers), 3000.0)
	}
	expected := over_dem(on_map({CIRCLE}))
	defer mln_style.bitmap_image_destroy(&expected)
	flat := render(
		`{"version":8,` + CAMERA + `,"sources":{` + SHAPES + `},"layers":[` + BACKGROUND + "," + CIRCLE + "]}",
	)
	defer mln_style.bitmap_image_destroy(&flat)
	testing.expect(t, distance(t, &expected, &flat) > 2, "the ground's height doesn't move the circle")
	layers := []string{BACKGROUND, layer(CIRCLE, "t", ""), copy_("copy", "t", nil)}
	assert_draws_as(t, over_dem(layers), &expected)

	// A routed layer that hides behind the ground stands on it and reads its
	// depth in its target.
	probe := layer(`{"id":"routed","type":"test.stand-probe"}`, "t", "")
	image_destroy(over_dem({BACKGROUND, probe, copy_("copy", "t", nil)}))
	expect_last_seen(t, "routed", {read = false, stands = true, ground_depth = true})
}

// Tests of this file's checks: the tests above pass as well with a check that
// always holds.

@(test)
port__backend__shared_targets__images_draw_alike_within_two_255ths_and_not_blank :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := plain_image({2, 2}, {100, 100, 100, 255})
	defer mln_style.bitmap_image_destroy(&a)
	b := plain_image({2, 2}, {100, 102, 100, 255})
	defer mln_style.bitmap_image_destroy(&b)
	switch child_case() {
	case "blank":
		blank := plain_image({2, 2}, WHITE)
		defer mln_style.bitmap_image_destroy(&blank)
		assert_draws_as(t, plain_image({2, 2}, WHITE), &blank)
		return
	case "apart":
		b.data[13] = 97
	case "":
		expect_child_fails(t, #procedure, "blank", "the image shows the background alone")
		expect_child_fails(t, #procedure, "apart", "the image differs from the expected one by 3/255")
		testing.expect_value(t, distance(t, &a, &b), 2)
		testing.expect_value(t, distance(t, &b, &a), 2)
	}
	assert_draws_as(t, plain_image({2, 2}, {100, 100, 100, 255}), &b)
}

@(test)
port__backend__shared_targets__a_warning_names_its_layer_and_what_it_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	warnings()
	support.log_event(
		.Warn,
		LOG_TARGET_TEST,
		"a layer draws on the map",
		{"layer_id", support.Str("port-warned")},
		{"target", support.Str("t")},
	)
	switch child_case() {
	case "layer":
		assert_warned(t, "port", "draws on the map")
	case "does":
		assert_warned(t, "port-warned", "reads nothing")
	case "":
		expect_child_fails(t, #procedure, "layer", "no warning that")
		expect_child_fails(t, #procedure, "does", "no warning that")
	}
	assert_warned(t, "port-warned", "draws on the map")
}

@(test)
port__backend__shared_targets__a_probe_is_asked_for_what_it_saw_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		all := &probes_seen
		sync.guard(&all.mutex)
		allocator := support.process_allocator()
		if all.seen.allocator.procedure == nil {
			all.seen = make([dynamic]Probe_Sight, allocator)
		}
		append(&all.seen, Probe_Sight{strings.clone("port-a", allocator), {read = true}})
		append(&all.seen, Probe_Sight{strings.clone("port-b", allocator), {stands = true}})
		append(&all.seen, Probe_Sight{strings.clone("port-a", allocator), {ground_depth = true}})
	}
	of_a := seen("port-a")
	if testing.expect_value(t, len(of_a), 2) {
		testing.expect_value(t, of_a[0], Seen{read = true})
		testing.expect_value(t, of_a[1], Seen{ground_depth = true})
	}
	testing.expect_value(t, len(seen("port-c")), 0)
}

@(test)
port__backend__shared_targets__a_dem_tile_holds_its_height :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := dem(3000.0)
	defer support.arc_release(data)
	image, err := mln_engine.decode_image(data.bytes[:])
	expect_ok(err)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, image.size, {8, 8})
	// (3000 + 10000) · 10 = 0x01FBD0.
	testing.expect_value(t, pixel(&image, 0, 0), [4]u8{0x01, 0xfb, 0xd0, 255})
	testing.expect_value(t, pixel(&image, 7, 7), [4]u8{0x01, 0xfb, 0xd0, 255})
}
