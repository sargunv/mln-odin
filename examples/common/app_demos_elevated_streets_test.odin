#+test
#+private file
package mln_examples_common

import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A style with the layers of Liberty that the decks take their paint from and
// go before. In temp memory.
liberty :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(
		&b,
		`{"version":8,"sources":{"map":{"type":"vector","tiles":["https://example.org/{z}/{x}/{y}.pbf"]}},"layers":[`,
	)
	strings.write_string(&b, `{"id":"building-3d","type":"fill-extrusion","source":"map","paint":{}}`)
	for kind in ([?]string{"motorway", "motorway_link", "secondary_tertiary"}) {
		for suffix in ([?]string{"_casing", ""}) {
			strings.write_string(&b, `,{"id":"bridge_`)
			strings.write_string(&b, kind)
			strings.write_string(&b, suffix)
			strings.write_string(
				&b,
				`","type":"line","source":"map","source-layer":"transportation","filter":["has","class"],"paint":{"line-width":3}}`,
			)
		}
	}
	strings.write_string(&b, "]}")
	return strings.to_string(b)
}

has_terrain :: proc(t: ^testing.T, map_: ^mln_engine.Map) -> bool {
	terrain, err := mln_engine.map_style_root_property(map_, "terrain", context.temp_allocator)
	testing.expect(t, err == nil)
	return terrain != nil
}

expect_state :: proc(t: ^testing.T, map_: ^mln_engine.Map, loc := #caller_location) {
	got := parse_json(t, mln_style.style_global_state_json(&map_.style.style, context.temp_allocator))
	want := parse_json(t, `{"raised":false,"piers":false}`)
	testing.expect(t, serde_json.value_equal(got, want), loc = loc)
}

@(test)
app__demos__elevated_streets__tests__changing_cities_keeps_the_road_controls_and_only_seattle_has_terrain :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	opened := app_select_demo(app, "elevated-streets", map_)
	defer host_requests_destroy(&opened)
	dallas := app_on_fetch_result(app, find_fetch(t, opened[:]), liberty(), nil, map_)
	defer host_requests_destroy(&dallas)
	expect_style_loads(t, map_, find_demo_style(t, dallas[:]))
	testing.expect(t, !has_terrain(t, map_))
	for key in ([?]string{"raised", "piers", "shadows"}) {
		app_set_control(app, key, false, map_)
	}
	expect_state(t, map_)
	seattle := app_edit(app, {panel = Panel_Demo(app.visit), id = "city", value = "seattle"}, map_)
	defer host_requests_destroy(&seattle)
	json_ := find_demo_style(t, seattle[:])
	expect_style_loads(t, map_, json_)
	testing.expect(t, has_terrain(t, map_))
	expect_state(t, map_)
	light := serde_json.value_index(parse_json(t, json_), "light")
	expect_json(t, serde_json.value_index(light, "shadow-intensity"), "0.0")
}

@(test)
app__demos__elevated_streets__tests__an_invalid_liberty_response_does_not_replace_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	opened := app_select_demo(app, "elevated-streets", map_)
	defer host_requests_destroy(&opened)
	requests := app_on_fetch_result(app, find_fetch(t, opened[:]), "[]", nil, map_)
	defer host_requests_destroy(&requests)
	testing.expect_value(t, len(requests), 0)
	testing.expect(t, !app_needs_tick(app))
	status, is_stat := app_controls(t, app)[0].kind.(Control_Kind_Stat)
	testing.expect(t, is_stat && strings.contains(status.text, "Could not load Liberty"))
}
