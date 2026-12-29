#+test
#+private file
package mln_examples_common

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_projections "mln:plugins/projections"
import mln_style "mln:style"
import "mln:support/testkit"

// The terrain of `json_`, which must parse. Free the result with
// `terrain_destroy`.
parse_terrain :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> Terrain {
	terrain, err := terrain_parse(json_)
	if message, failed := err.?; failed {
		testing.fail_now(t, message, loc = loc)
	}
	return terrain
}

expect_rejected :: proc(t: ^testing.T, json_: string, loc := #caller_location) {
	terrain, err := terrain_parse(json_)
	defer terrain_destroy(&terrain)
	testing.expectf(t, err != nil, "%s parses", json_, loc = loc)
}

@(test)
style__tests__terrain_takes_an_optional_hillshade_and_sky :: proc(t: ^testing.T) {
	testkit.begin(t)
	SOURCE :: `"source":{"type":"raster-dem","url":"https://example.com/dem.json"}`
	bare := parse_terrain(t, "{" + SOURCE + `,"exaggeration":1.5}`)
	defer terrain_destroy(&bare)
	testing.expect_value(t, bare.exaggeration, 1.5)
	testing.expect(t, bare.hillshade == nil)
	testing.expect(t, bare.sky == nil)
	shaded := parse_terrain(
		t,
		"{" + SOURCE + `,"exaggeration":1,"hillshade":{"paint":{"hillshade-exaggeration":0.3},"before":"building"}}`,
	)
	defer terrain_destroy(&shaded)
	hillshade, has_hillshade := shaded.hillshade.?
	if !has_hillshade {
		testing.fail_now(t, "no hillshade")
	}
	testing.expect_value(t, hillshade.paint, `{"hillshade-exaggeration":0.3}`)
	testing.expect_value(t, hillshade.before, "building")
	empty := parse_terrain(t, "{" + SOURCE + `,"exaggeration":1,"hillshade":{}}`)
	defer terrain_destroy(&empty)
	empty_hillshade, has_empty_hillshade := empty.hillshade.?
	if !has_empty_hillshade {
		testing.fail_now(t, "no hillshade")
	}
	testing.expect_value(t, empty_hillshade.paint, "{}")
	foggy := parse_terrain(t, "{" + SOURCE + `,"exaggeration":1,"sky":{"fog-color":"#fff"}}`)
	defer terrain_destroy(&foggy)
	testing.expect_value(t, foggy.sky, `{"fog-color":"#fff"}`)
	// An entry without its source or exaggeration, or with a non-string `before`, is rejected.
	expect_rejected(t, `{"exaggeration":1}`)
	expect_rejected(t, "{" + SOURCE + "}")
	expect_rejected(t, "{" + SOURCE + `,"exaggeration":1,"hillshade":{"before":42}}`)
}

// Of two members with one name the first counts, where `serde_json.object_get`
// gives the last.
@(test)
port__style__terrain_reads_the_first_of_duplicate_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	terrain := parse_terrain(t, `{"source":{"type":"raster-dem"},"source":{},"exaggeration":1,"exaggeration":2}`)
	defer terrain_destroy(&terrain)
	testing.expect_value(t, terrain.source, `{"type":"raster-dem"}`)
	testing.expect_value(t, terrain.exaggeration, 1.0)
}

// The projection a style draws in after `set_projection(override)`,
// with whether its own projection is geographic. The name is in temp memory.
projection_after_override :: proc(
	t: ^testing.T,
	style_projection: Maybe(string),
	projection: string,
	loc := #caller_location,
) -> (
	name: string,
	geographic: bool,
) {
	pool := mln_engine.pool_make(1)
	defer mln_engine.pool_destroy(&pool)
	map_, err := mln_engine.map_make(mln_engine.MAP_OPTIONS_DEFAULT, registry(), &pool)
	defer mln_engine.map_destroy(&map_)
	if err != nil {
		testing.fail_now(t, err.message, loc = loc)
	}
	declared := ""
	if style_name, ok := style_projection.?; ok {
		declared = fmt.tprintf(`,"projection":{{"type":"%s"}}`, style_name)
	}
	load_err := mln_engine.map_set_style_json(
		&map_,
		fmt.tprintf(`{{"version":8,"sources":{{}},"layers":[]%s}}`, declared),
	)
	if load_err != nil {
		testing.fail_now(t, mln_style.style_load_error_message(load_err), loc = loc)
	}
	geographic = style_projection_is_geographic(&map_)
	if set_err := set_projection(&map_, projection); set_err != nil {
		testing.fail_now(t, set_err.message, loc = loc)
	}
	drawn, _ := mln_style.projection_plain_name(map_.style.style.projection)
	name = strings.clone(drawn, context.temp_allocator)
	return name, geographic
}

expect_projection :: proc(
	t: ^testing.T,
	style_projection: Maybe(string),
	projection: string,
	expected_name: string,
	expected_geographic: bool,
	loc := #caller_location,
) {
	name, geographic := projection_after_override(t, style_projection, projection, loc)
	testing.expect_value(t, name, expected_name, loc = loc)
	testing.expect_value(t, geographic, expected_geographic, loc = loc)
}

@(test)
style__tests__only_a_geographic_style_projection_gives_way_to_an_override :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_projection(t, nil, "globe", "globe", true)
	expect_projection(t, "EPSG:3413", "globe", "globe", true)
	expect_projection(t, "identity", "globe", "identity", false)
	expect_projection(t, mln_projections.PLANAR_NAME, "mercator", mln_projections.PLANAR_NAME, false)
}

expect_error :: proc(t: ^testing.T, json_, message: string, loc := #caller_location) {
	terrain, err := terrain_parse(json_)
	defer terrain_destroy(&terrain)
	testing.expect_value(t, err, message, loc = loc)
}

@(test)
port__style__a_bad_terrain_says_what_it_lacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error(t, "{", "terrain: EOF while parsing an object at line 1 column 1")
	expect_error(t, "[]", "terrain: no source")
	expect_error(t, `{"source":"dem","exaggeration":1}`, "terrain: no source")
	expect_error(t, `{"source":{},"exaggeration":"1"}`, "terrain: no exaggeration")
	expect_error(t, `{"source":{},"hillshade":{"paint":{},"before":42}}`, "terrain: hillshade.before must be a string")
	expect_error(t, `{"source":{},"hillshade":{"before":"a"},"sky":{}}`, "terrain: no exaggeration")
	// Null members and a sky that is no object are as good as absent.
	lenient := parse_terrain(t, `{"source":{},"exaggeration":0,"hillshade":{"paint":1,"before":null},"sky":"x"}`)
	defer terrain_destroy(&lenient)
	hillshade, has_hillshade := lenient.hillshade.?
	testing.expect(t, has_hillshade)
	testing.expect_value(t, hillshade.paint, "{}")
	testing.expect_value(t, hillshade.before, nil)
	testing.expect_value(t, lenient.sky, nil)
}

@(test)
port__style__a_terrains_clone_equals_until_a_part_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	ALL :: `{"source":{"a":1},"exaggeration":2,"hillshade":{"paint":{"b":1},"before":"c"},"sky":{"d":1}}`
	terrain := parse_terrain(t, ALL)
	defer terrain_destroy(&terrain)
	clone := terrain_clone(&terrain)
	defer terrain_destroy(&clone)
	testing.expect(t, terrain_equal(&clone, &terrain))
	testing.expect_value(t, clone.sky, `{"d":1}`)
	others := [?]string {
		`{"source":{"a":2},"exaggeration":2,"hillshade":{"paint":{"b":1},"before":"c"},"sky":{"d":1}}`,
		`{"source":{"a":1},"exaggeration":3,"hillshade":{"paint":{"b":1},"before":"c"},"sky":{"d":1}}`,
		`{"source":{"a":1},"exaggeration":2,"hillshade":{"paint":{"b":2},"before":"c"},"sky":{"d":1}}`,
		`{"source":{"a":1},"exaggeration":2,"hillshade":{"paint":{"b":1},"before":"e"},"sky":{"d":1}}`,
		`{"source":{"a":1},"exaggeration":2,"hillshade":{"paint":{"b":1}},"sky":{"d":1}}`,
		`{"source":{"a":1},"exaggeration":2,"sky":{"d":1}}`,
		`{"source":{"a":1},"exaggeration":2,"hillshade":{"paint":{"b":1},"before":"c"},"sky":{"d":2}}`,
		`{"source":{"a":1},"exaggeration":2,"hillshade":{"paint":{"b":1},"before":"c"}}`,
	}
	for json_ in others {
		other := parse_terrain(t, json_)
		defer terrain_destroy(&other)
		testing.expect(t, !terrain_equal(&other, &terrain), json_)
		testing.expect(t, !terrain_equal(&terrain, &other), json_)
	}
}

// A map of the built-ins and the planar projection, all that these tests need.
Fixture :: struct {
	pool: mln_engine.Pool,
	map_: mln_engine.Map,
}

fixture_init :: proc(t: ^testing.T, self: ^Fixture) {
	builder := mln_engine.registry_builder_make()
	testing.expect(t, mln_builtins.register_builtins(&builder) == nil)
	planar_err := mln_engine.registry_builder_add_projection_plugin(
		&builder,
		mln_projections.planar_plugin_make(PLANAR_WIDTH_METERS, PLANAR_HEIGHT_METERS),
		&mln_projections.planar_plugin_type,
	)
	testing.expect(t, planar_err == nil)
	self.pool = mln_engine.pool_make(1)
	err: mln_style.Error
	registry_ := mln_engine.registry_builder_build(builder)
	self.map_, err = mln_engine.map_make(mln_engine.MAP_OPTIONS_DEFAULT, registry_, &self.pool)
	if err != nil {
		testing.fail_now(t, err.message)
	}
}

fixture_destroy :: proc(self: ^Fixture) {
	mln_engine.map_destroy(&self.map_)
	mln_engine.pool_destroy(&self.pool)
}

load_style :: proc(t: ^testing.T, map_: ^mln_engine.Map, json_: string, loc := #caller_location) {
	if err := mln_engine.map_set_style_json(map_, json_); err != nil {
		testing.fail_now(t, mln_style.style_load_error_message(err), loc = loc)
	}
}

// A root property of the style of `map_`, as JSON in temp memory.
root_property :: proc(t: ^testing.T, map_: ^mln_engine.Map, name: string, loc := #caller_location) -> string {
	text, err := mln_engine.map_style_root_property(map_, name, context.temp_allocator)
	testing.expect(t, err == nil, loc = loc)
	return text.? or_else ""
}

// The IDs of the style's layers, from the bottom, in temp memory.
layer_ids :: proc(map_: ^mln_engine.Map) -> string {
	ids := make([dynamic]string, context.temp_allocator)
	layers := mln_style.style_layers(&map_.style.style)
	for layer in mln_style.style_layers_next(&layers) {
		append(&ids, mln_style.layer_id(layer))
	}
	return strings.join(ids[:], " ", context.temp_allocator)
}

@(test)
port__style__a_terrain_is_added_once_with_its_hillshade_and_sky :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: Fixture
	fixture_init(t, &fixture)
	defer fixture_destroy(&fixture)
	map_ := &fixture.map_
	terrain := parse_terrain(
		t,
		`{"source":{"type":"raster-dem","tiles":["https://example.com/{z}/{x}/{y}.png"]},"exaggeration":1.5,` +
		`"hillshade":{"paint":{"hillshade-exaggeration":0.25},"before":"top"},"sky":{"fog-ground-blend":0.25}}`,
	)
	defer terrain_destroy(&terrain)
	testing.expect(t, add_terrain(map_, &terrain) != nil, "no style is loaded")

	LAYERS :: `"layers":[{"id":"bottom","type":"background"},{"id":"top","type":"background"}]`
	load_style(t, map_, `{"version":8,"sources":{},` + LAYERS + "}")
	testing.expect(t, add_terrain(map_, &terrain) == nil)
	testing.expect(t, mln_engine.map_source(map_, TERRAIN_SOURCE) != nil)
	testing.expect_value(t, layer_ids(map_), "bottom terrain-hillshade top")
	style := &map_.style.style
	hillshade := mln_style.style_layer_json(style, "terrain-hillshade", context.temp_allocator) or_else ""
	testing.expect(t, strings.contains(hillshade, `"source":"terrain"`), hillshade)
	testing.expect(t, strings.contains(hillshade, `"hillshade-exaggeration":0.25`), hillshade)
	testing.expect_value(t, root_property(t, map_, "terrain"), `{"source":"terrain","exaggeration":1.5}`)
	sky := root_property(t, map_, "sky")
	testing.expect(t, strings.contains(sky, `"fog-ground-blend":0.25`), sky)

	// The style has the source now: another terrain changes nothing.
	terrain.exaggeration = 3
	testing.expect(t, add_terrain(map_, &terrain) == nil)
	testing.expect_value(t, root_property(t, map_, "terrain"), `{"source":"terrain","exaggeration":1.5}`)
	testing.expect_value(t, layer_ids(map_), "bottom terrain-hillshade top")

	// A style's own sky stays, and a hillshade whose `before` it lacks goes on top.
	load_style(
		t,
		map_,
		`{"version":8,"sources":{},"sky":{"fog-ground-blend":0.75},"layers":[{"id":"bottom","type":"background"}]}`,
	)
	testing.expect(t, add_terrain(map_, &terrain) == nil)
	testing.expect_value(t, layer_ids(map_), "bottom terrain-hillshade")
	testing.expect_value(t, root_property(t, map_, "terrain"), `{"source":"terrain","exaggeration":3.0}`)
	sky = root_property(t, map_, "sky")
	testing.expect(t, strings.contains(sky, `"fog-ground-blend":0.75`), sky)
}

// The name of the projection that the style sets, or "".
projection_name :: proc(map_: ^mln_engine.Map) -> string {
	projection := map_.style.style.projection
	return mln_style.projection_plain_name(projection) or_else ""
}

@(test)
port__style__a_projection_override_ends_at_the_documents_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: Fixture
	fixture_init(t, &fixture)
	defer fixture_destroy(&fixture)
	map_ := &fixture.map_
	testing.expect(t, set_projection(map_, "nonsense") == nil, "no style is loaded")

	load_style(t, map_, `{"version":8,"projection":{"type":"vertical-perspective"},"sources":{},"layers":[]}`)
	testing.expect(t, projection_override_apply(.Flat, map_) == nil)
	testing.expect_value(t, projection_name(map_), "mercator")
	testing.expect(t, projection_override_apply(.Globe, map_) == nil)
	testing.expect_value(t, projection_name(map_), "globe")
	err := set_projection(map_, "a\"b")
	if err == nil {
		testing.fail_now(t, "no error")
	}
	testing.expect_value(t, err.message, `no projection type "a\"b"`)
	testing.expect_value(t, projection_name(map_), "globe")
	testing.expect(t, projection_override_apply(.Style, map_) == nil)
	testing.expect_value(t, projection_name(map_), "vertical-perspective")
	testing.expect(t, set_projection(map_, "globe") == nil)
	testing.expect(t, set_projection(map_, "vertical-perspective") == nil)
	testing.expect_value(t, projection_name(map_), "vertical-perspective")

	// A document without one is back at none.
	load_style(t, map_, `{"version":8,"sources":{},"layers":[]}`)
	testing.expect(t, set_projection(map_, "globe") == nil)
	testing.expect(t, set_projection(map_, nil) == nil)
	testing.expect_value(t, projection_name(map_), "")

	// A plane keeps its projection, and takes no override's error for it.
	load_style(
		t,
		map_,
		`{"version":8,"projection":{"type":"` + mln_projections.PLANAR_NAME + `"},"sources":{},"layers":[]}`,
	)
	testing.expect(t, !style_projection_is_geographic(map_))
	testing.expect(t, set_projection(map_, "nonsense") == nil)
	testing.expect_value(t, projection_name(map_), mln_projections.PLANAR_NAME)
}
