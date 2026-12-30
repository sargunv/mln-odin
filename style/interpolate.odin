package mln_style

import "base:intrinsics"
import "core:math"
import "core:slice"
import "core:strings"
import "mln:support"

// How values blend toward another of their type: `t` is 0 at `self` and 1 at
// `to`. derive_gen writes the proc group `interpolate`, of the procs below that
// carry an `// impl(Interpolate)` marker, into `style_traits_generated.odin`.

// Whether a layer's paint rows can hold each feature's blend of two values of
// `T`, so that a transition to or from a data-driven value shows. A constant:
// it folds where it is called.
@(private)
@(require_results)
interpolates_per_feature :: proc($T: typeid) -> bool {
	return T == f32 || T == Color
}

// `a * (1.0 - t) + b * t`.
// impl(Interpolate)
@(require_results)
f64_interpolate :: proc(self, to: f64, t: f64) -> f64 {
	return self * (1.0 - t) + to * t
}

// The default of a number property that has no value until a style gives it
// one, where something else stands in for it, as its shape's pitch does for
// a roof's height: below every number a style gives. An expression that
// gives a feature no value gives it this.
NO_NUMBER :: min(f32)

// In `f64`, rounded to `f32` once. Nothing blends with `NO_NUMBER`: the
// result is `to`.
// impl(Interpolate)
@(require_results)
f32_interpolate :: proc(self, to: f32, t: f64) -> f32 {
	if self <= NO_NUMBER || to <= NO_NUMBER {
		return to
	}
	return f32(f64(self) * (1.0 - t) + f64(to) * t)
}

// Interpolates each element.
// impl(Interpolate)
@(require_results)
array_interpolate :: proc(self, to: [$N]$T, t: f64) -> [N]T {
	out: [N]T
	for i in 0 ..< N {
		out[i] = interpolate(self[i], to[i], t)
	}
	return out
}

// Interpolates in RGB: the straight channels blend. Nothing blends with
// `COLOR_NONE`: the result is `to`.
// impl(Interpolate)
@(require_results)
color_interpolate_interpolate :: proc(self, to: Color, t: f64) -> Color {
	if self == COLOR_NONE || to == COLOR_NONE {
		return to
	}
	return color_interpolate(self, to, t, .Rgb)
}

// impl(Interpolate)
@(require_results)
padding_interpolate :: proc(self, to: Padding, t: f64) -> Padding {
	return Padding {
		top = f32_interpolate(self.top, to.top, t),
		right = f32_interpolate(self.right, to.right, t),
		bottom = f32_interpolate(self.bottom, to.bottom, t),
		left = f32_interpolate(self.left, to.left, t),
	}
}

// Interpolates the latitude, and the longitude the shorter way around, which
// crosses the antimeridian when that's shorter. The result's longitude is
// wrapped into -180 to 180.
// impl(Interpolate)
@(require_results)
lat_lng_interpolate :: proc(self, to: Lat_Lng, t: f64) -> Lat_Lng {
	from := self.lon
	delta := support.rem_euclid(to.lon - from + LONGITUDE_MAX, DEGREES_MAX) - LONGITUDE_MAX
	latitude := f64_interpolate(self.lat, to.lat, t)
	return lat_lng_saturating(latitude, from + delta * t, .Wrapped)
}

// Types that don't interpolate: the result is `self`.

// impl(Interpolate)
@(require_results)
bool_interpolate :: proc(self, _to: bool, _t: f64) -> bool {
	return self
}

// Returns a copy of `self` from `allocator`.
// impl(Interpolate)
@(require_results)
string_interpolate :: proc(self, _to: string, _t: f64, allocator := context.allocator) -> string {
	return strings.clone(self, allocator)
}

// Lists don't interpolate: the result is `self`. (Arrays of numbers and colors
// do interpolate in expressions.) Returns a copy of `self` from `allocator`.
// impl(Interpolate)
@(require_results)
dynamic_interpolate :: proc(self, _to: [dynamic]$T, _t: f64, allocator := context.allocator) -> [dynamic]T {
	// A string is copied, and no other type that owns memory is an item of such
	// a list.
	#assert(T == string || T == bool || intrinsics.type_is_numeric(T))
	out := slice.clone_to_dynamic(self[:], allocator)
	when T == string {
		for &item in out {
			item = strings.clone(item, allocator)
		}
	}
	return out
}

// How far `z` is through `range`, 0 at its min and 1 at its max, on an
// exponential curve of `base` (linear for 1). A range of one value gives 0.
@(require_results)
interpolation_factor :: proc(base: f64, range: Range(f64), z: f64) -> f64 {
	zoom_diff := range.max - range.min
	zoom_progress := z - range.min
	if zoom_diff == 0.0 {
		return 0.0
	} else if base == 1.0 {
		return zoom_progress / zoom_diff
	}
	return (math.pow(base, zoom_progress) - 1.0) / (math.pow(base, zoom_diff) - 1.0)
}
