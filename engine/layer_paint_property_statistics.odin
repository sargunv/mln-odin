package mln_engine

import "core:math"
import mln_style "mln:style"

// The value types a binder keeps statistics for: `statistic_value_statistic`
// gives the value of an `f32`, and is not ok for the other types, which track
// no minimum and maximum.

// impl(StatisticValue)
f32_statistic :: proc(self: f32) -> (value: f32, ok: bool) {
	return self, true
}

// impl(StatisticValue)
color_statistic :: proc(self: mln_style.Color) -> (value: f32, ok: bool) {
	return {}, false
}

// impl(StatisticValue, statistic)
array2_f32_statistic :: proc(self: [2]f32) -> (value: f32, ok: bool) {
	return {}, false
}

// impl(StatisticValue)
rotation_statistic :: proc(self: mln_style.Rotation) -> (value: f32, ok: bool) {
	return {}, false
}

// impl(StatisticValue)
bool_statistic :: proc(self: bool) -> (value: f32, ok: bool) {
	return {}, false
}

// The smallest and the largest of the values of type `T` that a binder
// evaluated, none for the zero value. `T` picks what
// `paint_property_statistics_add` takes.
// derive(Wire)
Paint_Property_Statistics :: struct($T: typeid) {
	min: Maybe(f32) `debug:"min"`,
	max: Maybe(f32) `debug:"max"`,
}

// Extends the range to include `value`.
@(private)
paint_property_statistics_add :: proc(self: ^Paint_Property_Statistics($T), value: T) {
	statistic, tracked := statistic_value_statistic(value)
	if !tracked || math.is_nan(statistic) {
		return
	}
	if min_, ok := self.min.?; !ok || !(min_ <= statistic) {
		self.min = statistic
	}
	if max_, ok := self.max.?; !ok || !(max_ >= statistic) {
		self.max = statistic
	}
}
