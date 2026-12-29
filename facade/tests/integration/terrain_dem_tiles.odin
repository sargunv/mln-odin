#+test
#+private file
package mln_facade_tests_integration

// Maps over terrain whose DEM tiles are missing, or are let go of once they
// load, which end their still images and go idle all the same.

import "core:fmt"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// Seen from zoom 1, one terrain tile covers the world, and reads the one
// DEM tile, at zoom 0.
TERRAIN_STYLE :: `{
    "version": 8,
    "zoom": 1,
    "terrain": {"source": "dem"},
    "sources": {"dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "maxzoom": 0}},
    "layers": [{"id": "background", "type": "background", "paint": {"background-color": "red"}}]
}`

// A still image over a terrain whose source has no DEM tile ends, in one
// frame, with the camera on flat ground.
@(test)
terrain_dem_tiles__a_still_image_over_terrain_without_its_dem_tile_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	options := still_options_default()
	options.size = {64, 64}
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			return not_found()
		},
	})
	defer support.arc_release(requests)
	still_map_load_json(&map_, TERRAIN_STYLE)

	expect_ok(mln_engine.map_request_still_image(&map_.map_))
	last_frame: Maybe(mln_engine.Frame_Result)
	defer if frame, ok := &last_frame.?; ok {
		mln_engine.frame_result_destroy(frame)
	}
	for {
		still_map_pump(&map_)
		if err, ended := mln_engine.map_take_still_image(&map_.map_); ended {
			expect_ok(err)
			break
		}
		frame, frame_err := mln_engine.map_render(&map_.map_, .If_Changed)
		expect_ok(frame_err)
		if frame.disposition == .Rendered {
			if replaced, ok := &last_frame.?; ok {
				mln_engine.frame_result_destroy(replaced)
			}
			last_frame = frame
		} else {
			mln_engine.frame_result_destroy(&frame)
		}
		still_map_pump(&map_)
		if err, ended := mln_engine.map_take_still_image(&map_.map_); ended {
			expect_ok(err)
			break
		}
		still_map_wait_wake(&map_)
	}
	image := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&image)

	still, ok := last_frame.?
	if !testing.expect(t, ok, "the still's frame") do return
	testing.expect_value(t, still.disposition, mln_engine.Frame_Disposition.Rendered)
	testing.expectf(t, still.frame_generation == 1, "the still draws one frame: %d", still.frame_generation)
	snapshot := mln_engine.map_snapshot(&map_.map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	testing.expect_value(t, snapshot.view.camera.center_altitude, 0.0)
	testing.expect_value(t, pixel(&image, 32, 32), [4]u8{255, 0, 0, 255})
}

// Seen from zoom 10.5 at a pitch of 60°, ground that is flat but for the
// DEM tiles far from the camera, which stand high (`serve_far_dem`).
FAR_DEM_STYLE :: `{
    "version": 8,
    "center": [10, 45],
    "zoom": 10.5,
    "pitch": 60,
    "terrain": {"source": "dem", "exaggeration": 10},
    "sources": {"dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"], "encoding": "terrarium", "maxzoom": 14}},
    "layers": [{"id": "background", "type": "background", "paint": {"background-color": "red"}}]
}`

// A count of requests. Crosses threads.
Dem_Requests_Count :: struct {
	using arc: support.Arc,
	count:     int, // atomic
}

// The requests for tiles a provider answered: for all of them, and for the
// far ones of `serve_far_dem`. Clones share their counts.
Dem_Requests :: struct {
	all: ^Dem_Requests_Count, // Strong.
	far: ^Dem_Requests_Count, // Strong.
}

// Counts of no requests. Free them with `dem_requests_destroy`.
@(require_results)
dem_requests_default :: proc() -> Dem_Requests {
	return {support.arc_create(Dem_Requests_Count{}), support.arc_create(Dem_Requests_Count{})}
}

@(require_results)
dem_requests_clone :: proc(self: ^Dem_Requests) -> Dem_Requests {
	return {support.arc_clone(self.all), support.arc_clone(self.far)}
}

dem_requests_destroy :: proc(self: ^Dem_Requests) {
	support.arc_release(self.all)
	support.arc_release(self.far)
	self^ = {}
}

@(require_results)
dem_requests_all :: proc(self: ^Dem_Requests) -> int {
	return sync.atomic_load_explicit(&self.all.count, .Seq_Cst)
}

@(require_results)
dem_requests_far :: proc(self: ^Dem_Requests) -> int {
	return sync.atomic_load_explicit(&self.far.count, .Seq_Cst)
}

// Serves the DEM of `FAR_DEM_STYLE`, and counts the requests for its
// tiles. Its tiles of zoom 6 or more whose south edge lies north of the
// center's row of terrain tiles stand high; terrain tiles read only them
// there. Once one loads, its height range culls the terrain tiles that read
// it, so that the terrain no longer reads it. Free the counts with
// `dem_requests_destroy`.
@(require_results)
serve_far_dem :: proc(context_: ^mln_rs.Context) -> Dem_Requests {
	// DEM tiles of 16 pixels a side, each `height` m in Terrarium.
	terrarium :: proc(height: u16) -> mln_engine.Data {
		dem := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
		defer mln_style.bitmap_image_destroy(&dem)
		value := height + 32768
		for i := 0; i < len(dem.data); i += 4 {
			copy(dem.data[i:], []u8{u8(value >> 8), u8(value & 0xff), 0, 255})
		}
		return mln_wire.shared_bytes_create(mln_engine.encode_png(&dem))
	}
	// What the provider captures.
	Env :: struct {
		low, high: mln_engine.Data, // Strong.
		center_y:  f64,
		counts:    Dem_Requests, // Owned.
	}
	center := ll(45.0, 10.0)
	requests := dem_requests_default()
	env := Env {
		low      = terrarium(0),
		high     = terrarium(20_000),
		center_y = mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &center).y,
		counts   = dem_requests_clone(&requests),
	}
	answer := support.closure_create(env, proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
		env := (^Env)(env)
		tile, ok := resource.tile_data.?
		fmt.assertf(ok, "a tile")
		south := f64(tile.y + 1) / f64(u32(1) << tile.z)
		far := tile.z > 5 && south < env.center_y - 0.0003
		sync.atomic_add_explicit(&env.counts.all.count, 1, .Seq_Cst)
		if far {
			sync.atomic_add_explicit(&env.counts.far.count, 1, .Seq_Cst)
		}
		return mln_engine.response_ok(support.arc_clone(env.high if far else env.low))
	}, proc(env: ^Env) {
		support.arc_release(env.low)
		support.arc_release(env.high)
		dem_requests_destroy(&env.counts)
	})
	served := serve(context_, answer)
	support.arc_release(served)
	return requests
}

// A continuous map over far DEM tiles that the terrain lets go of once
// they load (`serve_far_dem`), without the tile cache to keep them, goes
// idle and stays so: the terrain remembers their height ranges, so the
// cover doesn't read them again, and a frame drawn after needs nothing
// that it doesn't have.
@(test)
terrain_dem_tiles__a_continuous_map_over_far_dem_tiles_that_flip_settles :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	options := still_options_default()
	options.size = {1024, 1024}
	options.map_.tile_cache_enabled = false
	map_ := display_make(options)
	defer display_destroy(&map_)
	requests := serve_far_dem(&map_.context_)
	defer dem_requests_destroy(&requests)
	still_map_load_json(&map_, FAR_DEM_STYLE)
	render_frame_statuses_destroy(display_settle(&map_))
	testing.expect(t, dem_requests_far(&requests) > 0, "the far DEM tiles load")

	all := dem_requests_all(&requests)
	redrawn, status := display_frame(&map_, .Force)
	defer display_frame_destroy(redrawn, status)
	testing.expect(t, redrawn.mode == .Full, "the idle map's cover reads DEM tiles it let go of")
	testing.expect(t, !redrawn.needs_repaint)
	after := dem_requests_all(&requests)
	testing.expectf(t, all == after, "DEM tiles load after the map went idle: %d, then %d", all, after)
}
