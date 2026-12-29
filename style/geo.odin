package mln_style

import "core:c/libc"
import "core:math"
import "mln:support"

// Geographic coordinates: `Lat_Lng` and `Lat_Lng_Bounds`.

// The constructors from a tile take the tile ID's fields
// (`lat_lng_from_unwrapped_tile(z, x, y, wrap)` etc.), since the unwrapped
// tile ID is mln_engine's, which depends on this package.

Wrap_Mode :: enum u8 {
	Unwrapped,
	Wrapped,
}

// A location.
// derive(Wire)
Lat_Lng :: struct {
	lat: f64,
	lon: f64,
}

@(private = "file")
PI :: f64(math.PI)

@(private = "file")
lat_ :: proc(z: u8, y: i64) -> f64 {
	n := PI - f64(2.0) * PI * f64(y) / math.pow(f64(2.0), f64(z))
	return rad2deg(libc.atan(f64(0.5) * (math.exp(n) - math.exp(-n))))
}

@(private = "file")
lon_ :: proc(z: u8, x: i64) -> f64 {
	return f64(x) / math.pow(f64(2.0), f64(z)) * DEGREES_MAX - LONGITUDE_MAX
}

// Fails with `.Invalid_Argument` for a NaN coordinate, a latitude outside
// -90 to 90, or an infinite longitude.
lat_lng_make :: proc(lat, lon: f64) -> (lat_lng: Lat_Lng, err: Error) {
	return lat_lng_with_mode(lat, lon, .Unwrapped)
}

lat_lng_with_mode :: proc(lat, lon: f64, mode: Wrap_Mode) -> (lat_lng: Lat_Lng, err: Error) {
	if math.is_nan(lat) {
		return {}, error_invalid_argument("latitude must not be NaN")
	}
	if math.is_nan(lon) {
		return {}, error_invalid_argument("longitude must not be NaN")
	}
	if abs(lat) > 90.0 {
		return {}, error_invalid_argument("latitude must be between -90 and 90")
	}
	if math.is_inf(lon) {
		return {}, error_invalid_argument("longitude must not be infinite")
	}
	result := Lat_Lng {
		lat = lat,
		lon = lon,
	}
	if mode == .Wrapped {
		lat_lng_wrap(&result)
	}
	return result, nil
}

// The nearest valid location: a NaN coordinate becomes 0, a latitude past ±90
// becomes ±90, and an infinite longitude becomes the largest finite one.
@(require_results)
lat_lng_saturating :: proc(lat, lon: f64, mode: Wrap_Mode) -> Lat_Lng {
	result := Lat_Lng {
		lat = 0.0 if math.is_nan(lat) else support.clamp_nan(lat, -90.0, 90.0),
		lon = 0.0 if math.is_nan(lon) else support.clamp_nan(lon, min(f64), max(f64)),
	}
	if mode == .Wrapped {
		lat_lng_wrap(&result)
	}
	return result
}

@(require_results)
lat_lng_from_unwrapped_tile :: proc(z: u8, x: u32, y: u32, wrap: i16) -> Lat_Lng {
	return Lat_Lng{lat = lat_(z, i64(y)), lon = lon_(z, i64(x)) + f64(wrap) * DEGREES_MAX}
}

@(require_results)
lat_lng_wrapped :: proc(self: Lat_Lng) -> Lat_Lng {
	r := self
	lat_lng_wrap(&r)
	return r
}

lat_lng_wrap :: proc(self: ^Lat_Lng) {
	self.lon = wrap(self.lon, -LONGITUDE_MAX, LONGITUDE_MAX)
}

// Moves the longitude by whole turns to within half a turn of `end`'s,
// so that the path from it to `end` is the shortest.
lat_lng_unwrap_for_shortest_path :: proc(self: ^Lat_Lng, end: Lat_Lng) {
	delta := self.lon - end.lon
	if abs(delta) > LONGITUDE_MAX {
		self.lon = end.lon + wrap(delta, -LONGITUDE_MAX, LONGITUDE_MAX)
	}
}

// A location whose longitude also names a world copy: 200° is 160° W, one copy
// east of the one from -180° to 180°.
Unwrapped_Lat_Lng :: distinct Lat_Lng

// Fails as `lat_lng_make` does.
unwrapped_lat_lng_make :: proc(lat, lon: f64) -> (lat_lng: Unwrapped_Lat_Lng, err: Error) {
	given := lat_lng_make(lat, lon) or_return
	return Unwrapped_Lat_Lng(given), nil
}

// The nearest valid location, as `lat_lng_saturating` gives it.
@(require_results)
unwrapped_lat_lng_saturating :: proc(lat, lon: f64) -> Unwrapped_Lat_Lng {
	return Unwrapped_Lat_Lng(lat_lng_saturating(lat, lon, .Unwrapped))
}

// The location in the world copy from -180° to 180°.
@(require_results)
unwrapped_lat_lng_wrapped :: proc(self: Unwrapped_Lat_Lng) -> Lat_Lng {
	return lat_lng_wrapped(Lat_Lng(self))
}

// Moves to the world copy within half a turn of `end`.
unwrapped_lat_lng_unwrap_for_shortest_path :: proc(self: ^Unwrapped_Lat_Lng, end: Unwrapped_Lat_Lng) {
	lat_lng_unwrap_for_shortest_path((^Lat_Lng)(self), Lat_Lng(end))
}

// Bounds between a south-west and a north-east corner, or infinite bounds
// (`bounded` false). Compare two with `lat_lng_bounds_equal`, not `==`.
Lat_Lng_Bounds :: struct {
	sw:      Lat_Lng,
	ne:      Lat_Lng,
	bounded: bool,
}

// The whole world, unwrapped.
LAT_LNG_BOUNDS_WORLD :: Lat_Lng_Bounds {
	sw = Lat_Lng{lat = -90.0, lon = -180.0},
	ne = Lat_Lng{lat = 90.0, lon = 180.0},
	bounded = true,
}

// The bounds of the single point `a`.
@(require_results)
lat_lng_bounds_singleton :: proc(a: Lat_Lng) -> Lat_Lng_Bounds {
	return Lat_Lng_Bounds{sw = a, ne = a, bounded = true}
}

// The smallest bounds that contain both points.
@(require_results)
lat_lng_bounds_hull :: proc(a, b: Lat_Lng) -> Lat_Lng_Bounds {
	bounds := Lat_Lng_Bounds {
		sw      = a,
		ne      = a,
		bounded = true,
	}
	lat_lng_bounds_extend(&bounds, b)
	return bounds
}

// Bounds that hold nothing: extended with a point, they are that point's.
@(require_results)
lat_lng_bounds_empty :: proc() -> Lat_Lng_Bounds {
	bounds := LAT_LNG_BOUNDS_WORLD
	bounds.sw, bounds.ne = bounds.ne, bounds.sw
	return bounds
}

// Bounds without an edge: `lat_lng_bounds_constrain` returns its point as it
// is.
//
// Unlike `LAT_LNG_BOUNDS_WORLD`, they also hold every unwrapped longitude.
LAT_LNG_BOUNDS_INFINITE :: Lat_Lng_Bounds {
	sw = Lat_Lng{lat = -90.0, lon = -180.0},
	ne = Lat_Lng{lat = 90.0, lon = 180.0},
}

// The exact boundaries of the tile `z/x/y`.
@(require_results)
lat_lng_bounds_from_canonical_tile :: proc(z: u8, x: u32, y: u32) -> Lat_Lng_Bounds {
	return Lat_Lng_Bounds {
		sw = Lat_Lng{lat = lat_(z, i64(y) + 1), lon = lon_(z, i64(x))},
		ne = Lat_Lng{lat = lat_(z, i64(y)), lon = lon_(z, i64(x) + 1)},
		bounded = true,
	}
}

@(require_results)
lat_lng_bounds_valid :: proc(self: ^Lat_Lng_Bounds) -> bool {
	return (self.sw.lat <= self.ne.lat) && (self.sw.lon <= self.ne.lon)
}

@(require_results)
lat_lng_bounds_southeast :: proc(self: ^Lat_Lng_Bounds) -> Lat_Lng {
	return Lat_Lng{lat = self.sw.lat, lon = self.ne.lon}
}

@(require_results)
lat_lng_bounds_northwest :: proc(self: ^Lat_Lng_Bounds) -> Lat_Lng {
	return Lat_Lng{lat = self.ne.lat, lon = self.sw.lon}
}

@(require_results)
lat_lng_bounds_center :: proc(self: ^Lat_Lng_Bounds) -> Lat_Lng {
	// The midpoint of two valid coordinates is valid: `midpoint` can't
	// overflow.
	return Lat_Lng{lat = support.midpoint(self.sw.lat, self.ne.lat), lon = support.midpoint(self.sw.lon, self.ne.lon)}
}

// The copy of `point`, whole turns east or west of it, nearest the
// bounds' center: the copy inside the bounds when one is. A point half
// a turn from the center takes the copy east of it, so the copy of a
// copy is the same. Bounds a full turn wide or wider hold every
// meridian, so they limit which world copy a point is in, and they
// return `point`, as infinite bounds do.
@(require_results)
lat_lng_bounds_nearest_copy :: proc(self: ^Lat_Lng_Bounds, point: Lat_Lng) -> Unwrapped_Lat_Lng {
	if !self.bounded || self.ne.lon - self.sw.lon >= DEGREES_MAX {
		return Unwrapped_Lat_Lng(point)
	}
	center := lat_lng_bounds_center(self).lon
	turns := support.floor((center - point.lon) / DEGREES_MAX + 0.5)
	return unwrapped_lat_lng_saturating(point.lat, point.lon + turns * DEGREES_MAX)
}

// The location inside the bounds nearest `p`, east or west: its
// nearest copy (`lat_lng_bounds_nearest_copy`), clamped to the bounds.
// Infinite bounds return `p`.
@(require_results)
lat_lng_bounds_constrain :: proc(self: ^Lat_Lng_Bounds, p: Lat_Lng) -> Lat_Lng {
	if !self.bounded {
		return p
	}

	nearest := Lat_Lng(lat_lng_bounds_nearest_copy(self, p))
	lat := nearest.lat
	lng := nearest.lon

	if !lat_lng_bounds_contains_latitude(self, lat) {
		lat = clamp_f64(lat, self.sw.lat, self.ne.lat)
	}

	if !lat_lng_bounds_contains_longitude(self, lng, .Unwrapped) {
		lng = clamp_f64(lng, self.sw.lon, self.ne.lon)
	}

	return Lat_Lng{lat = lat, lon = lng}
}

lat_lng_bounds_extend :: proc(self: ^Lat_Lng_Bounds, point: Lat_Lng) {
	self.sw = Lat_Lng {
		lat = support.min_num(point.lat, self.sw.lat),
		lon = support.min_num(point.lon, self.sw.lon),
	}
	self.ne = Lat_Lng {
		lat = support.max_num(point.lat, self.ne.lat),
		lon = support.max_num(point.lon, self.ne.lon),
	}
}

@(require_results)
lat_lng_bounds_is_empty :: proc(self: ^Lat_Lng_Bounds) -> bool {
	return self.sw.lat > self.ne.lat || self.sw.lon > self.ne.lon
}

@(require_results)
lat_lng_bounds_crosses_antimeridian :: proc(self: ^Lat_Lng_Bounds) -> bool {
	return lat_lng_wrapped(self.sw).lon > lat_lng_wrapped(self.ne).lon
}

// Whether `point` lies between the bounds' edges, taking its longitude
// as given rather than as any of its copies whole turns east or west.
@(require_results)
lat_lng_bounds_contains :: proc(self: ^Lat_Lng_Bounds, point: Lat_Lng) -> bool {
	return lat_lng_bounds_contains_with_mode(self, point, .Unwrapped)
}

// Whether `point` lies between the bounds' edges. With `.Wrapped`, a point
// is inside when any of its copies whole turns east or west is, so bounds a
// full turn wide or wider hold every longitude.
@(require_results)
lat_lng_bounds_contains_with_mode :: proc(self: ^Lat_Lng_Bounds, point: Lat_Lng, wrap: Wrap_Mode) -> bool {
	return(
		lat_lng_bounds_contains_latitude(self, point.lat) &&
		lat_lng_bounds_contains_longitude(self, point.lon, wrap) \
	)
}

@(private = "file")
lat_lng_bounds_contains_latitude :: proc(self: ^Lat_Lng_Bounds, latitude: f64) -> bool {
	return latitude >= self.sw.lat && latitude <= self.ne.lat
}

@(private = "file")
lat_lng_bounds_contains_longitude :: proc(self: ^Lat_Lng_Bounds, longitude: f64, wrap: Wrap_Mode) -> bool {
	west, east := self.sw.lon, self.ne.lon
	if longitude >= west && longitude <= east {
		return true
	}

	// Measure eastward from the west edge, keeping the bounds' full span.
	return wrap == .Wrapped && support.rem_euclid(longitude - west, DEGREES_MAX) <= east - west
}

// Two infinite bounds are equal, whatever their corners, and so are two bounded
// ones with the same corners.
@(require_results)
lat_lng_bounds_equal :: proc(self, b: ^Lat_Lng_Bounds) -> bool {
	return (!self.bounded && !b.bounded) || (self.bounded && b.bounded && self.sw == b.sw && self.ne == b.ne)
}
