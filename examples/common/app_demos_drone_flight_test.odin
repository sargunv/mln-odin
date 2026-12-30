#+test
#+private file
package mln_examples_common

import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
app__demos__drone_flight__tests__changing_clearance_moves_the_flight_and_leaves_the_ground_track_in_place :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	expect_style_loads(t, map_, `{"version":8,"sources":{},"layers":[]}`)
	drop_requests(app_select_demo(app, "drone-flight", map_))
	drop_requests(app_on_style_loaded(app, map_))
	app_set_control(app, "clearance", 320.0, map_)
	app_set_control(app, "alignment", "map", map_)
	source := mln_engine.map_source(map_, FLIGHT)
	flight := mln_builtins.geojson_data(source) if source != nil else nil
	if flight == nil {
		testing.fail_now(t, "the flight has no data")
	}
	heights, _ := mln_builtins.geo_json_data_height_range(flight).?
	testing.expect_value(t, heights.max, 320.0)
	for layer in ([?]string{EDGE, FLIGHT}) {
		testing.expect_value(t, layer_property_text(t, map_, layer, ALIGNMENT), `"map"`)
	}
	testing.expect(t, mln_style.style_layer(&map_.style.style, TRACK) != nil)
	drop_requests(app_select_demo(app, nil, map_))
	testing.expect(t, mln_engine.map_source(map_, FLIGHT) == nil)
	testing.expect(t, mln_engine.map_source(map_, TRACK) == nil)
}
