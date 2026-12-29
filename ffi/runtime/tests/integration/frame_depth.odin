#+test
package mln_ffi_runtime_tests_integration

// The depth that frames hand the host, and the projection that they report: a fill
// extrusion's roof has the depth that the frame's projection gives its points, on every
// backend, and the ground in front of it a 2D layer's, between the projection's far depth
// and 1. Over terrain, the extrusion stands on the ground, and the ground has the depth
// that the projection gives it too. A backend that this build or machine lacks skips its
// cases.
//
// What frame_depth_vulkan.odin uses of this file is private to the package, the rest to
// the file.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

@(private)
DEPTH_SIZE :: mln_style.Size{64, 48}
// The longitude of the extrusion's east wall: it covers the map west of it.
@(private = "file")
WALL :: -74.0
// The extrusion's height, in meters.
@(private = "file")
HEIGHT :: 4.0

@(private = "file")
TERRAIN :: `"terrain":{"source":"dem"},`
@(private = "file")
DEM :: `"dem":{"type":"raster-dem","tiles":["custom://dem/{z}/{x}/{y}.png"],"maxzoom":0},`

// A number as JSON. In temp memory.
@(private = "file")
float_text :: proc(value: f64) -> string {
	text := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&text, value)
	return strings.to_string(text)
}

// An opaque fill, the ground, under a fill extrusion that covers the map west of `WALL`,
// over `serve_level_dem`'s terrain if `terrain`. In temp memory.
@(private = "file")
style :: proc(terrain: bool) -> string {
	wall, height := float_text(WALL), float_text(HEIGHT)
	return fmt.tprint(
		`{"version":8,"transition":{"duration":0,"delay":0},`,
		TERRAIN if terrain else "",
		`"sources":{`,
		DEM if terrain else "",
		`"block":{"type":"geojson","data":{"type":"Feature","properties":{},
			"geometry":{"type":"Polygon","coordinates":[[[-74.1,40.6],[`,
		wall,
		`,40.6],[`,
		wall,
		`,40.8],[-74.1,40.8],[-74.1,40.6]]]}}},
		  "ground":{"type":"geojson","data":{"type":"Feature","properties":{},
			"geometry":{"type":"Polygon","coordinates":[[[-75,40],[-73,40],[-73,41],[-75,41],[-75,40]]]}}}},
		"layers":[
			{"id":"background","type":"background","paint":{"background-color":"#0000ff"}},
			{"id":"ground","type":"fill","source":"ground","paint":{"fill-color":"#00ff00"}},
			{"id":"block","type":"fill-extrusion","source":"block",
			  "paint":{"fill-extrusion-color":"#ff0000","fill-extrusion-height":`,
		height,
		`,"fill-extrusion-base":0}}]}`,
		sep = "",
	)
}

// A map that looks at the wall from its east, with an off-center focus, roll, pitch and
// bearing, over `serve_level_dem`'s terrain if `terrain`. Free it with
// `mln_runtime.map_destroy`.
@(private)
depth_map :: proc(runtime_: ^mln_runtime.Runtime, terrain: bool, loc := #caller_location) -> mln_runtime.Map {
	if terrain {
		serve_level_dem(runtime_, loc)
	}
	options := map_options()
	options.map_.size = DEPTH_SIZE
	options.map_.map_mode = .Continuous
	map_ := map_with(runtime_, options, loc)
	wait(command(&map_, mln_runtime.map_set_style_json, style(terrain)), loc)
	center, center_err := mln_style.lat_lng_make(40.7, WALL + 0.0001)
	expect_ok(center_err, loc)
	update := mln_engine.Camera_Update {
		camera = {
			center = center,
			zoom = 17.0,
			bearing = -70.0,
			pitch = 50.0,
			roll = 6.0,
			focus = mln_engine.Focus{0.578125, 0.5625},
		},
	}
	wait(command(&map_, mln_runtime.map_update_camera, update), loc)
	return map_
}

// Renders frames until one shows everything loaded, and acquires it. The frames before it
// go back to the session. Free it with `mln_runtime.acquired_frame_destroy`.
@(private)
loaded_frame :: proc(session: ^Session, loc := #caller_location) -> mln_runtime.Acquired_Frame {
	mode := mln_engine.Demand_Mode.Force
	for {
		frame_result_discard(session_next_frame(session, mode, loc))
		mode = .Wait_For_Update
		frame, ok, err := mln_runtime.map_acquire_frame(session)
		expect_ok(err, loc)
		if !ok {
			continue
		}
		result := &frame.frame.result
		if result.disposition == .Rendered && result.mode == .Full {
			return frame
		}
		mln_runtime.acquired_frame_destroy(&frame)
	}
}

// A point of the world, x and y in Web Mercator's 0 to 1, z in meters.
@(private = "file")
Point :: [3]f64

// The depth that `projection` gives `point`, under the default depth range.
@(private = "file")
depth_of :: proc(projection: ^mln_engine.Frame_Transform, point: Point) -> f64 {
	clip := projection.matrix_ * [4]f64{point.x, point.y, point.z, 1}
	z := clip.z / clip.w
	return z if projection.clip_depth_range == .Zero_To_One else (z + 1) / 2
}

// Where the view ray through the center of pixel `x`, `y`, from the top left, meets the
// plane of altitude `z`.
@(private = "file")
ray_at :: proc(projection: ^mln_engine.Frame_Transform, x, y: u32, z: f64) -> Point {
	inverse := linalg.inverse(projection.matrix_)
	unproject :: proc(
		inverse: ^matrix[4, 4]f64,
		projection: ^mln_engine.Frame_Transform,
		x, y: u32,
		depth: f64,
	) -> Point {
		ndc := [4]f64 {
			(f64(x) + 0.5) / f64(DEPTH_SIZE.width) * 2 - 1,
			1 - (f64(y) + 0.5) / f64(DEPTH_SIZE.height) * 2,
			depth if projection.clip_depth_range == .Zero_To_One else 2 * depth - 1,
			1,
		}
		world := inverse^ * ndc
		return world.xyz / world.w
	}
	near, far := unproject(&inverse, projection, x, y, 0.2), unproject(&inverse, projection, x, y, 0.8)
	t := (z - near.z) / (far.z - near.z)
	return {near.x + t * (far.x - near.x), near.y + t * (far.y - near.y), z}
}

// Checks `depth`, of each pixel row by row from the top, against `projection`: the roof's
// where the ray meets it west of the wall, and a 2D layer's where it meets the ground east
// of the wall. Over terrain level at `terrain` meters, the extrusion stands on it, and the
// ground east of the wall has the depth that `projection` gives it.
@(private = "file")
check_depth :: proc(
	t: ^testing.T,
	backend: string,
	projection: ^mln_engine.Frame_Transform,
	terrain: Maybe(f64),
	depths: []f64,
	loc := #caller_location,
) {
	testing.expect(t, !projection.globe, loc = loc)
	testing.expectf(
		t,
		projection.far_depth > 0.99 && projection.far_depth < 1,
		"%s: %v",
		backend,
		projection^,
		loc = loc,
	)
	wall := (WALL + 180.0) / 360.0
	// Two pixels at zoom 17, from the wall.
	margin := 2.0 / (512.0 * math.pow(f64(2), 17))
	roof, ground := 0, 0
	floor, over_terrain := terrain.?
	for y := u32(1); y < DEPTH_SIZE.height; y += 3 {
		for x := u32(1); x < DEPTH_SIZE.width; x += 3 {
			depth := depths[y * DEPTH_SIZE.width + x]
			on_roof := ray_at(projection, x, y, floor + HEIGHT)
			on_ground := ray_at(projection, x, y, floor)
			if on_roof.x < wall - margin {
				expected := depth_of(projection, on_roof)
				testing.expectf(
					t,
					abs(depth - expected) <= 2e-4,
					"%s: the roof at %d, %d has depth %v, not %v",
					backend,
					x,
					y,
					depth,
					expected,
					loc = loc,
				)
				roof += 1
			} else if on_roof.x > wall + margin && on_ground.x > wall + margin {
				if over_terrain {
					expected := depth_of(projection, on_ground)
					testing.expectf(
						t,
						abs(depth - expected) <= 2e-4,
						"%s: the ground at %d, %d has depth %v, not %v",
						backend,
						x,
						y,
						depth,
						expected,
						loc = loc,
					)
				} else {
					testing.expectf(
						t,
						depth > projection.far_depth && depth < 1,
						"%s: the ground at %d, %d has depth %v, outside its layer's",
						backend,
						x,
						y,
						depth,
						loc = loc,
					)
				}
				ground += 1
			}
		}
	}
	testing.expectf(t, roof > 10 && ground > 10, "%s: %d roof and %d ground pixels", backend, roof, ground, loc = loc)
}

// Renders the map, over `serve_level_dem`'s terrain level at `terrain` meters if any, into
// `target` until a frame shows it loaded, and checks the depth that `read` reads of the
// frame with `data`, row by row from the top and in temp memory, against the frame's
// projection, which has the depth range `clip`. Takes ownership of `target`.
@(private)
check_frame_depth :: proc(
	t: ^testing.T,
	runtime_: ^mln_runtime.Runtime,
	target_name: string,
	target: mln_engine.Map_Target,
	clip: mln_gfx.Clip_Depth_Range,
	terrain: Maybe(f64),
	data: ^$T,
	read: proc(data: ^T, frame: ^mln_runtime.Acquired_Frame) -> []f64,
	loc := #caller_location,
) {
	map_ := depth_map(runtime_, terrain != nil, loc)
	defer mln_runtime.map_destroy(&map_)
	session := attach_target(&map_, target, loc)
	defer session_destroy(&session)
	frame := loaded_frame(&session, loc)
	projection, ok := frame.frame.result.transform.?
	fmt.assertf(ok, "a rendered frame has its transform", loc = loc)
	testing.expect_value(t, projection.clip_depth_range, clip, loc = loc)
	check_depth(t, target_name, &projection, terrain, read(data, &frame), loc)
	mln_runtime.acquired_frame_destroy(&frame)
	wait(command(&session.map_, mln_runtime.map_detach_target), loc)
}
