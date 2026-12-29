#+test
#+private file
package mln_facade_tests_integration

// How a GeoJSON source's tiles follow the style that lays them out.

import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support/testkit"
import mln_wire "mln:wire"

URL :: "https://example.test/line.geojson"

LINE :: `{"type":"FeatureCollection","features":[{"type":"Feature","properties":{"kind":"route"},
    "geometry":{"type":"LineString","coordinates":[[-20,0],[20,0]]}}]}`

GREEN :: [4]u8{0, 255, 0, 255}
BLUE :: [4]u8{0, 0, 255, 255}

// A map at zoom 0 of a line across its center, of a GeoJSON source "line"
// whose data is at `URL`, colored `color` by its feature's "kind". In temp
// memory.
@(require_results)
style :: proc(color: string) -> string {
	return strings.concatenate(
		{
			`{"version":8,"transition":{"duration":0},"zoom":0,"center":[0,0],"sources":{"line":{"type":"geojson","data":"` +
			URL +
			`"}},
        "layers":[{"id":"background","type":"background","paint":{"background-color":"#ffffff"}},
        {"id":"line","type":"line","source":"line","paint":{"line-width":8,
        "line-color":["match",["get","kind"],"route","`,
			color,
			`","#000000"]}}]}`,
		},
		context.temp_allocator,
	)
}

@(require_results)
line :: proc() -> mln_engine.Response {
	text := LINE
	return mln_engine.response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)text)))
}

// A style that changes only a feature-dependent color lays the tiles there
// are out again, also when a frame renders before the source has the new
// style's data.
@(test)
source_tiles__geojson__a_new_style_lays_out_the_tiles_its_source_keeps :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	for frame_before_data in ([2]bool{false, true}) {
		host := host_make(.Continuous, style("#00ff00"))
		defer host_destroy(&host)
		host_answer_only(&host, URL, line())
		frame_result_destroy(still_map_settle_forced(&host))
		testing.expect_value(t, host_pixel(&host, 32, 32), GREEN)
		expect_ok(mln_engine.map_set_style_json(&host.map_, style("#0000ff")))
		if frame_before_data {
			frame_result_destroy(still_map_frame(&host))
		}
		host_answer_only(&host, URL, line())
		host_wait_for_data(&host, "line")
		expect_ok(mln_engine.map_request_repaint(&host.map_))
		frame_result_destroy(still_map_settle_forced(&host))
		drawn := host_pixel(&host, 32, 32)
		testing.expectf(t, drawn == BLUE, "frame before data: %v: %v", frame_before_data, drawn)
	}
}
