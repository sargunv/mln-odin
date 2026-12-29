#+test
#+private file
// Package mln_examples_desktop_tests_liberty_style_test loads OpenFreeMap
// Liberty (the app's default style) over HTTPS through the path mln-desktop
// uses: a `mln_engine.Map` on a `Context`, whose resource loader goes through
// the online file source to the platform's HTTP transport, and the style's
// parser. Then the projections the controls offer, and the picker's Satellite
// 3D and Liberty 3D, which add Mapterhorn's terrain to VersaTiles' Satellite
// and to Liberty. Needs network access.
package mln_examples_desktop_tests_liberty_style_test

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"

import mln_engine "mln:engine"
import mln_example_common "mln:examples/common"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

LIBERTY :: "https://tiles.openfreemap.org/styles/liberty"

// An error ends the test with its text.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// The JSON value of a text that parses. Free the value with
// `serde_json.value_destroy`.
parse_json :: proc(t: ^testing.T, text: string, loc := #caller_location) -> serde_json.Value {
	value, err := serde_json.from_str(text)
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, err)
		testing.fail_now(t, strings.to_string(b), loc)
	}
	return value
}

// Whether `value` is the string `text`.
is_string :: proc(value: serde_json.Value, text: string) -> bool {
	return text == (serde_json.value_as_str(value) or_return)
}

// A root property that the style has. The caller owns the JSON.
root_property :: proc(t: ^testing.T, map_: ^mln_engine.Map, name: string, loc := #caller_location) -> Maybe(string) {
	json_, err := mln_engine.map_style_root_property(map_, name)
	expect_ok(t, err, loc)
	return json_
}

delete_property :: proc(json_: Maybe(string)) {
	if text, ok := json_.?; ok {
		delete(text)
	}
}

// The IDs of the style's layers, bottom first. Free them with
// `delete_strings`.
layer_ids :: proc(map_: ^mln_engine.Map) -> []string {
	ids := make([dynamic]string)
	layers := mln_style.style_layers(&map_.style.style)
	for layer in mln_style.style_layers_next(&layers) {
		append(&ids, strings.clone(mln_style.layer_id(layer)))
	}
	return ids[:]
}

delete_strings :: proc(list: []string) {
	for s in list {
		delete(s)
	}
	delete(list, context.allocator)
}

// Free the map with `mln_engine.map_destroy`, then the context with
// `mln_engine.context_destroy`.
map_ :: proc(t: ^testing.T) -> (context_: mln_engine.Context, made: mln_engine.Map) {
	context_options: mln_engine.Context_Options
	err: mln_style.Error
	context_, err = mln_engine.context_with_registry(&context_options, mln_example_common.registry())
	expect_ok(t, err)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {256, 256}
	options.scale_factor = 1.0
	made, err = mln_engine.context_create_map(&context_, options)
	expect_ok(t, err)
	return context_, made
}

// Whether the map's waker ran since `wait_until` last looked. Crosses threads.
Signal :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	cond:      sync.Cond,
	woken:     bool, // guarded by mutex
}

// Handles the map's events until `check` gives a value, and returns it: the
// caller's, as is what `check` allocates. `check` borrows `events`, and gets
// `data`.
wait_until :: proc(
	map_: ^mln_engine.Map,
	check: proc(map_: ^mln_engine.Map, events: []mln_engine.Map_Event, data: ^$D) -> Maybe($T),
	data: ^D,
) -> T {
	signal := support.arc_create(Signal{})
	defer support.arc_release(signal)
	waker := support.arc_closure_create(support.arc_clone(signal), proc(env: rawptr) {
		wake := (^^Signal)(env)^
		{
			sync.guard(&wake.mutex)
			wake.woken = true
		}
		sync.cond_signal(&wake.cond)
	}, proc(env: ^^Signal) {support.arc_release(env^)})
	mln_engine.map_set_waker(map_, waker)
	for {
		if sync.guard(&signal.mutex) {
			signal.woken = false
		}
		events := mln_engine.map_drain_events(map_)
		defer {
			support.destroy_all(events[:], mln_engine.map_event_destroy)
			delete(events, context.allocator)
		}
		if value, ok := check(map_, events, data).?; ok {
			mln_engine.map_set_waker(map_, nil)
			return value
		}
		sync.guard(&signal.mutex)
		for !signal.woken {
			sync.cond_wait(&signal.cond, &signal.mutex)
		}
	}
}

load_style_url :: proc(t: ^testing.T, map_: ^mln_engine.Map, url: string) {
	Load :: struct {
		t:   ^testing.T,
		url: string,
	}
	load := Load{t, url}
	mln_engine.map_set_style_url(map_, url)
	check :: proc(_: ^mln_engine.Map, events: []mln_engine.Map_Event, load: ^Load) -> Maybe(struct {}) {
		for &event in events {
			#partial switch &e in event {
			case mln_engine.Map_Event_Style_Loaded:
				loaded: struct{}
				return loaded
			case mln_engine.Map_Event_Loading_Failed:
				message := mln_style.style_load_error_message(e.error)
				testing.fail_now(load.t, fmt.tprintf("failed to load style %s: %s", load.url, message))
			case:
			}
		}
		return nil
	}
	wait_until(map_, check, &load)
}

// Each test's memory comes from the process's heap, as the platform's HTTP
// transport and the context's threads can free theirs after the test has its
// result.

@(test)
loads_liberty_over_https :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs network access") do return
	context.allocator = support.process_allocator()
	context_, map_ := map_(t)
	defer mln_engine.context_destroy(&context_)
	defer mln_engine.map_destroy(&map_)

	load_style_url(t, &map_, LIBERTY)

	testing.expect_value(t, map_.loader.url, LIBERTY)
	style := &map_.style.style
	json_ := parse_json(t, mln_style.style_json(style))
	defer serde_json.value_destroy(&json_)
	openmaptiles := serde_json.value_index(serde_json.value_index(json_, "sources"), "openmaptiles")
	testing.expect(t, is_string(serde_json.value_index(openmaptiles, "type"), "vector"))
	layers := layer_ids(&map_)
	defer delete_strings(layers)
	if !testing.expectf(t, len(layers) > 100, "%d layers", len(layers)) do return
	testing.expect_value(t, layers[0], "background")
	has_source := false
	sources := mln_style.source_list_iter(style.sources)
	for source in mln_style.source_list_iter_next(&sources) {
		if mln_style.source_id(source) == "openmaptiles" {
			has_source = true
			break
		}
	}
	testing.expect(t, has_source)
	snapshot := mln_engine.map_snapshot(&map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	testing.expect(t, snapshot.update_generation > 0)
}

// Each projection of the controls sets the style's, and `.Style` puts back
// the style's own: none, in Liberty.
@(test)
projections_override_the_style_and_style_restores_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs network access") do return
	context.allocator = support.process_allocator()
	context_, map_ := map_(t)
	defer mln_engine.context_destroy(&context_)
	defer mln_engine.map_destroy(&map_)
	load_style_url(t, &map_, LIBERTY)
	own := root_property(t, &map_, "projection")
	defer delete_property(own)
	for picked in mln_example_common.PROJECTION_OVERRIDE_ALL {
		kind := mln_example_common.projection_override_spec_type(picked).? or_continue
		expect_ok(t, mln_example_common.projection_override_apply(picked, &map_))
		prop := root_property(t, &map_, "projection")
		defer delete_property(prop)
		text, ok := prop.?
		if !ok {
			testing.fail_now(t, "the style has no projection")
		}
		set := parse_json(t, text)
		defer serde_json.value_destroy(&set)
		testing.expectf(
			t,
			is_string(serde_json.value_index(set, "type"), kind),
			"%s: %s, not %s",
			mln_example_common.projection_override_key(picked),
			text,
			kind,
		)
	}
	expect_ok(t, mln_example_common.projection_override_apply(.Style, &map_))
	restored := root_property(t, &map_, "projection")
	defer delete_property(restored)
	testing.expect_value(t, restored, own)
}

// Satellite 3D: Satellite, then a Mapterhorn DEM and the style's terrain on
// it, without a hillshade, and Mapterhorn's credit once its TileJSON loads.
@(test)
satellite_3d_adds_mapterhorn_terrain_to_satellite :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs network access") do return
	context.allocator = support.process_allocator()
	satellite_3d := mln_example_common.style_for("satellite-3d")
	defer mln_example_common.style_entry_destroy(&satellite_3d)
	style_json, is_json := satellite_3d.source.(mln_example_common.Style_Source_Json)
	if !is_json {
		testing.fail_now(t, "Satellite 3D isn't inline")
	}
	terrain, has_terrain := &satellite_3d.terrain.?
	if !has_terrain {
		testing.fail_now(t, "Satellite 3D has no terrain")
	}
	testing.expect(t, terrain.hillshade == nil)

	context_, map_ := map_(t)
	defer mln_engine.context_destroy(&context_)
	defer mln_engine.map_destroy(&map_)
	if err := mln_engine.map_set_style_json(&map_, string(style_json)); err != nil {
		testing.fail_now(t, mln_style.style_load_error_message(err))
	}
	before := layer_ids(&map_)
	defer delete_strings(before)
	for _ in 0 ..< 2 {
		// The second time changes nothing.
		expect_ok(t, mln_example_common.add_terrain(&map_, terrain))
	}

	prop := root_property(t, &map_, "terrain")
	defer delete_property(prop)
	text, is_set := prop.?
	if !is_set {
		testing.fail_now(t, "the style has no terrain")
	}
	set := parse_json(t, text)
	defer serde_json.value_destroy(&set)
	testing.expect(t, is_string(serde_json.value_index(set, "source"), mln_example_common.TERRAIN_SOURCE))
	exaggeration, is_number := serde_json.value_as_f64(serde_json.value_index(set, "exaggeration"))
	testing.expect(
		t,
		is_number && 1.0 <= exaggeration && exaggeration <= 2.0,
		serde_json.to_string(set, context.temp_allocator),
	)
	after := layer_ids(&map_)
	defer delete_strings(after)
	testing.expectf(t, slice.equal(before, after), "%v, not %v", after, before)

	// The credit comes with the TileJSON, which changes the source.
	source_id := mln_example_common.TERRAIN_SOURCE
	credit :: proc(map_: ^mln_engine.Map, _: []mln_engine.Map_Event, source_id: ^string) -> Maybe(string) {
		source := mln_engine.map_source(map_, source_id^)
		if source == nil {
			return nil
		}
		text, ok := mln_engine.registry_source_attribution(map_.registry, source)
		return text if ok else nil
	}
	attribution := wait_until(&map_, credit, &source_id)
	defer delete(attribution)
	testing.expect(t, strings.contains(attribution, "Mapterhorn"), attribution)
}

// Liberty 3D: Liberty, then a Mapterhorn DEM, the style's terrain on it, a
// hillshade of it right under Liberty's buildings, and a sky, which Liberty
// lacks.
@(test)
liberty_3d_shades_the_ground_under_libertys_buildings :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs network access") do return
	context.allocator = support.process_allocator()
	liberty_3d := mln_example_common.style_for("liberty-3d")
	defer mln_example_common.style_entry_destroy(&liberty_3d)
	terrain, has_terrain := &liberty_3d.terrain.?
	if !has_terrain {
		testing.fail_now(t, "Liberty 3D has no terrain")
	}
	context_, map_ := map_(t)
	defer mln_engine.context_destroy(&context_)
	defer mln_engine.map_destroy(&map_)
	load_style_url(t, &map_, LIBERTY)
	expect_ok(t, mln_example_common.add_terrain(&map_, terrain))

	layers := layer_ids(&map_)
	defer delete_strings(layers)
	building, has_building := slice.linear_search(layers, "building")
	if !has_building {
		testing.fail_now(t, "Liberty's buildings")
	}
	testing.expectf(t, building > 0 && layers[building - 1] == "terrain-hillshade", "%v", layers)
	terrain_prop := root_property(t, &map_, "terrain")
	defer delete_property(terrain_prop)
	terrain_text, has_terrain_prop := terrain_prop.?
	if !has_terrain_prop {
		testing.fail_now(t, "the style has no terrain")
	}
	set := parse_json(t, terrain_text)
	defer serde_json.value_destroy(&set)
	testing.expect(t, is_string(serde_json.value_index(set, "source"), mln_example_common.TERRAIN_SOURCE))
	// The catalog's sky: the properties it sets, whose colors the style
	// writes back as `rgba` expressions.
	sky_prop := root_property(t, &map_, "sky")
	defer delete_property(sky_prop)
	sky_text, has_sky := sky_prop.?
	if !has_sky {
		testing.fail_now(t, "Liberty 3D's sky")
	}
	// The object's keys, sorted. Free them with `delete_strings`.
	keys :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> []string {
		value := parse_json(t, json_, loc)
		defer serde_json.value_destroy(&value)
		sky, ok := value.(serde_json.Object)
		if !ok {
			testing.fail_now(t, "the sky isn't an object", loc)
		}
		names := make([dynamic]string)
		for member in sky {
			append(&names, strings.clone(member.key))
		}
		slice.sort(names[:])
		return names[:]
	}
	catalog_sky, catalog_has_sky := terrain.sky.?
	if !catalog_has_sky {
		testing.fail_now(t, "the catalog's Liberty 3D has no sky")
	}
	set_keys := keys(t, sky_text)
	defer delete_strings(set_keys)
	catalog_keys := keys(t, catalog_sky)
	defer delete_strings(catalog_keys)
	testing.expect(t, slice.equal(set_keys, catalog_keys), sky_text)
}
