package mln_tools_bench_workload

// The camera paths of the Frame scenarios: a loaded map's camera as it pans,
// turns and tilts over tiles already there. `mln-bench` draws each path
// once, headless; the desktop example's benchmark mode draws it in a window,
// lap after lap.

import "core:c/libc"
import "core:math"
import "core:strings"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// The view the paths are drawn in: two 512-pixel tiles across, the widest
// view whose camera, centered in a tile set's area, sees only tiles of the
// set.
VIEW :: mln_style.Size {
	width  = 1024,
	height = 768,
}

// The frames of a path: two seconds at 60 Hz, which places symbols about
// seven times and fades them in and out between placements.
FRAMES :: 120

// A camera path, with the style it's drawn over.
Path :: enum {
	// Western San Francisco (the Sunset District) at zoom 13.5: the camera
	// turns a full circle, pans around a small circle and tilts to 10
	// degrees and back. It circles the corner where four tiles of zoom 13
	// meet, and its view stays inside them; at a steeper tilt it would see
	// more. It ends where it starts.
	Street,
	// Downtown San Francisco at zoom 22, eight zooms past its tiles' 14,
	// tilted to 60 degrees: the camera turns a full circle over the corner
	// where four tiles of zoom 14 meet, by Union Square.
	Overzoom,
	// The whole globe (zoom 1.5) turning 120 degrees of longitude under the
	// camera, which turns and tilts to 30 degrees and back.
	Globe,
	// The world's tiles in the identity projection, a registered one
	// (`snapshot_identity_style`), at zoom 2: the camera circles the
	// middle of the identity's tile 0/0/0, 30 degrees out, turning a full
	// circle and tilting to 30 degrees and back. Tilted, the view reaches
	// past the tile's edges, where the map draws no copies of the world. It
	// ends where it starts.
	Identity,
	// The whole world on a flat map at zoom 2, its center on 20 degrees
	// north swinging from 140 degrees east across the antimeridian to 140
	// degrees west and back: each lap crosses it twice, and each crossing
	// moves the tiles in view to other world copies. It ends where it
	// starts.
	Antimeridian,
	// The earthquakes of a month over the world's tiles, around Japan: the
	// camera circles central Japan as it zooms from 5 to 8 and back out, so
	// the heatmap fades into a circle for each earthquake and back. It ends
	// where it starts.
	Earthquakes,
	// San Francisco's hills, tinted by elevation and hillshaded, at zoom 13:
	// the camera circles Twin Peaks, turning a quarter turn and back, tilted
	// between 30 and 45 degrees. It ends where it starts.
	Terrain,
	// The path of `Terrain` over `snapshot_terrain_3d_style`, whose ground
	// the terrain tiles raise.
	Terrain3d,
	// Downtown San Francisco at zoom 16, tilted to 60 degrees, where the
	// labels are dense: the camera turns a full circle in place over
	// `snapshot_labels_style`, whose POI labels choose among anchors. It
	// ends where it starts.
	Labels,
	// Downtown San Francisco's buildings at zoom 16, extruded: the camera
	// turns a full circle in place over Union Square, tilting from 60
	// degrees, the map's default limit, to 77 and back, where the view
	// reaches across the city to the horizon. It ends where it starts.
	Buildings,
	// The path of `Buildings` with the style on the globe
	// (`snapshot_street_style_in`), which at this zoom draws the map flat.
	Buildings_Globe,
	// The path of `Buildings` with the style in the vertical perspective
	// projection (`snapshot_street_style_in`), which draws the map on the
	// sphere at every zoom.
	Buildings_Vertical_Perspective,
}

// The path named `name`, such as `street`. The error text lives in temp
// memory.
@(require_results)
path_parse :: proc(name: string) -> (path: Path, err: Maybe(string)) {
	for candidate in Path {
		if path_name(candidate) == name {
			return candidate, nil
		}
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "no camera path ")
	support.write_rust_debug_str(&b, name)
	strings.write_string(&b, ": ")
	for candidate in Path {
		if candidate != min(Path) {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, path_name(candidate))
	}
	return {}, strings.to_string(b)
}

@(require_results)
path_name :: proc(self: Path) -> string {
	@(static, rodata)
	names := [Path]string {
		.Street                         = "street",
		.Overzoom                       = "overzoom",
		.Globe                          = "globe",
		.Identity                       = "identity",
		.Antimeridian                   = "antimeridian",
		.Earthquakes                    = "earthquakes",
		.Terrain                        = "terrain",
		.Terrain3d                      = "terrain-3d",
		.Labels                         = "labels",
		.Buildings                      = "buildings",
		.Buildings_Globe                = "buildings-globe",
		.Buildings_Vertical_Perspective = "buildings-vertical-perspective",
	}
	return names[self]
}

// The style the path is drawn over, as JSON.
//
// Fails as `snapshot_style` does. Returns memory from `allocator`; the error
// text lives in temp memory.
@(require_results)
path_style :: proc(
	self: Path,
	snapshot: ^Snapshot,
	allocator := context.allocator,
) -> (
	style: string,
	err: Maybe(string),
) {
	switch self {
	case .Street, .Overzoom, .Buildings:
		return snapshot_style(snapshot, .Street, allocator)
	case .Buildings_Globe:
		return snapshot_street_style_in(snapshot, "globe", allocator)
	case .Buildings_Vertical_Perspective:
		return snapshot_street_style_in(snapshot, "vertical-perspective", allocator)
	case .Globe:
		return snapshot_globe_style(snapshot, allocator)
	case .Identity:
		return snapshot_identity_style(snapshot, allocator)
	case .Antimeridian:
		return snapshot_style(snapshot, .World, allocator)
	case .Earthquakes:
		return snapshot_earthquakes_style(snapshot, allocator)
	case .Terrain:
		return snapshot_terrain_style(snapshot, allocator)
	case .Terrain3d:
		return snapshot_terrain_3d_style(snapshot, allocator)
	case .Labels:
		return snapshot_labels_style(snapshot, allocator)
	}
	return "", nil
}

// A path, and what its cameras need of the snapshot. It owns and borrows
// nothing.
Path_Camera :: struct {
	path:   Path,
	// The point that `Street`, `Overzoom` and the three `Buildings` paths turn
	// about; (0, 0) for the others.
	corner: mln_style.Lat_Lng,
}

// What `path_camera_call` gives the camera of each of the path's `FRAMES`
// frames from.
@(require_results)
path_camera :: proc(self: Path, snapshot: ^Snapshot) -> Path_Camera {
	switch self {
	case .Overzoom:
		x, y := tile_at(13, lat_lng(37.785, -122.4075))
		return {self, tile_center(13, x, y)}
	case .Street:
		x, y := tile_at(12, snapshot_area_center(snapshot, .Street))
		return {self, tile_center(12, x, y)}
	case .Buildings, .Buildings_Globe, .Buildings_Vertical_Perspective:
		return {self, union_square()}
	case .Globe, .Identity, .Antimeridian, .Earthquakes, .Terrain, .Terrain3d, .Labels:
	}
	return {path = self}
}

// The camera of the frame with index `frame`.
@(require_results)
path_camera_call :: proc(self: Path_Camera, frame: int) -> mln_engine.Camera_Options {
	t := f64(frame) / f64(FRAMES)
	switch self.path {
	case .Street:
		turn_sin, turn_cos := support.sin_cos(math.TAU * t)
		return {
			center = lat_lng(self.corner.lat + 0.002 * turn_sin, self.corner.lon + 0.003 * turn_cos),
			zoom = 13.5,
			bearing = 360.0 * t,
			pitch = 10.0 * math.sin(math.PI * t),
		}
	case .Overzoom:
		return {center = self.corner, zoom = 22.0, bearing = 360.0 * t, pitch = 60.0}
	case .Globe:
		wave := math.sin(math.PI * t)
		return {
			center = lat_lng(20.0 + 15.0 * wave, -60.0 + 120.0 * t),
			zoom = 1.5,
			bearing = 30.0 * t,
			pitch = 30.0 * wave,
		}
	case .Identity:
		turn_sin, turn_cos := support.sin_cos(math.TAU * t)
		return {
			center = lat_lng(30.0 * turn_sin, 30.0 * turn_cos),
			zoom = 2.0,
			bearing = 360.0 * t,
			pitch = 30.0 * math.sin(math.PI * t),
		}
	case .Earthquakes:
		turn_sin, turn_cos := support.sin_cos(math.TAU * t)
		return {
			center = lat_lng(36.5 + 2.0 * turn_sin, 138.0 + 3.0 * turn_cos),
			zoom = 5.0 + 3.0 * math.sin(math.PI * t),
		}
	case .Terrain, .Terrain3d:
		turn_sin, turn_cos := support.sin_cos(math.TAU * t)
		wave := math.sin(math.PI * t)
		return {
			center = lat_lng(37.752 + 0.006 * turn_sin, -122.447 + 0.008 * turn_cos),
			zoom = 13.0,
			bearing = 90.0 * wave,
			pitch = 30.0 + 15.0 * wave,
		}
	case .Labels:
		return {center = union_square(), zoom = 16.0, bearing = 360.0 * t, pitch = 60.0}
	case .Buildings, .Buildings_Globe, .Buildings_Vertical_Perspective:
		return {center = self.corner, zoom = 16.0, bearing = 360.0 * t, pitch = 60.0 + 17.0 * math.sin(math.PI * t)}
	case .Antimeridian:
		longitude := 180.0 + 40.0 * math.sin(math.TAU * t)
		if longitude >= 180.0 {
			longitude -= 360.0
		}
		return {center = lat_lng(20.0, longitude), zoom = 2.0}
	}
	return {}
}

// The most a path tilts the camera, in degrees, past the map's default
// limit of 60.
MAX_PITCH :: f64(77.0)

// The coordinate, which must be a valid one.
@(private, require_results)
lat_lng :: proc(latitude, longitude: f64) -> mln_style.Lat_Lng {
	point, err := mln_style.lat_lng_make(latitude, longitude)
	ensure(err == nil, "a coordinate") // lint: panic (only a caller's own numbers make none)
	return point
}

// Union Square, in downtown San Francisco.
@(private = "file", require_results)
union_square :: proc() -> mln_style.Lat_Lng {
	return lat_lng(37.7880, -122.4075)
}

// The center of the 512-pixel tile `z`/`x`/`y` of Web Mercator.
@(require_results)
tile_center :: proc(z: u8, x, y: u32) -> mln_style.Lat_Lng {
	tiles := f64(u32(1) << z)
	longitude := (f64(x) + 0.5) / tiles * 360.0 - 180.0
	latitude := math.to_degrees(libc.atan(libc.sinh(math.PI * (1.0 - 2.0 * (f64(y) + 0.5) / tiles))))
	return lat_lng(latitude, longitude)
}

// The tile of zoom `z` that holds `point`.
@(require_results)
tile_at :: proc(z: u8, point: mln_style.Lat_Lng) -> (x, y: u32) {
	tiles := f64(u32(1) << z)
	column := (point.lon + 180.0) / 360.0 * tiles
	latitude := math.to_radians(point.lat)
	row := (1.0 - libc.asinh(libc.tan(latitude)) / math.PI) / 2.0 * tiles
	return support.saturating_cast(u32, support.floor(column)), support.saturating_cast(u32, support.floor(row))
}
