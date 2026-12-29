#+test
#+private file
package mln_ffi_runtime_tests_integration

// A frame whose symbols wait for a placement that isn't due yet asks for no
// update, and the runtime repaints the map once the placement is due.

import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// An icon at the center, which shows at once: the style's transitions take
// no time, so a placement starts no fade, though placements still wait out
// the default period between them.
STYLE :: `{"version":8,"transition":{"duration":0},"sources":{"points":{"type":"geojson","data":{"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[0,0]}}}},"layers":[{"id":"points","type":"symbol","source":"points","layout":{"icon-image":"marker"}}]}`

@(test)
placement__the_runtime_repaints_a_map_whose_symbols_wait_for_a_placement :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	display := display_make({64, 64})
	defer display_destroy(&display)
	display_load_json(&display, STYLE)
	pixels := make([dynamic]u8, 16 * 16 * 4)
	for &channel in pixels {
		channel = 255
	}
	marker, marker_err := mln_style.style_image_make(
		strings.clone("marker"),
		mln_style.Bitmap_Image(mln_style.Premultiplied){size = {16, 16}, data = pixels},
		1.0,
		false,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	expect_ok(marker_err)
	wait(command(&display.map_, mln_runtime.map_set_style_image, marker))
	render_frame_statuses_destroy(display_settle(&display))
	move_to :: proc(display: ^Display, longitude: f64) {
		center, err := mln_style.lat_lng_make(0.0, longitude)
		expect_ok(err)
		update := mln_engine.Camera_Update {
			camera = {center = center},
		}
		wait(command(&display.map_, mln_runtime.map_update_camera, update))
	}

	// The first move's frame places the symbols at the held time, or waits
	// for a placement already, so the second move, at the same time, waits.
	move_to(&display, 0.001)
	display_frame_discard(display_frame(&display, .Wait_For_Update))
	move_to(&display, 0.002)
	moved, moved_status := display_frame(&display, .Wait_For_Update)
	defer display_frame_discard(moved, moved_status)
	testing.expectf(t, moved.needs_repaint, "a camera move whose symbols wait for a placement: %v", moved)

	// Nothing else changes the map: once the clock runs, the runtime's
	// repaint draws the placement.
	display_release_clock(&display)
	placed, placed_status := display_frame(&display, .Wait_For_Update)
	defer display_frame_discard(placed, placed_status)
	testing.expect_value(t, placed.disposition, mln_engine.Frame_Disposition.Rendered)
	testing.expect(t, placed.map_update_generation > moved.map_update_generation)
	testing.expect(t, !placed.needs_repaint)
}
