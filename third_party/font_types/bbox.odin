package mln_third_party_font_types

// Minimum and maximum extents of a rectangular region.
Bounding_Box :: struct($T: typeid) {
	// Minimum extent in the x direction-- the left side of a region.
	x_min: T,
	// Minimum extent in the y direction. In a Y-up coordinate system,
	// which is used by fonts, this represents the bottom of a region.
	y_min: T,
	// Maximum extent in the x direction-- the right side of a region.
	x_max: T,
	// Maximum extend in the y direction. In a Y-up coordinate system,
	// which is used by fonts, this represents the top of the
	// region.
	y_max: T,
}

// Return a `Bounding_Box` scaled by a scale factor of the same type
// as the stored bounds.
//
// Note: a negative scale factor will flip the bounding box, so you may
// want to call `bounding_box_normalize` after scaling.
bounding_box_scale :: proc(self: Bounding_Box($T), factor: T) -> Bounding_Box(T) {
	return {
		x_min = element_mul(self.x_min, factor),
		y_min = element_mul(self.y_min, factor),
		x_max = element_mul(self.x_max, factor),
		y_max = element_mul(self.y_max, factor),
	}
}

// Return `true` if the bounding box is normalized, i.e. `x_min <= x_max`
// and `y_min <= y_max`.
bounding_box_is_normalized :: proc(self: Bounding_Box($T)) -> bool {
	return self.x_min <= self.x_max && self.y_min <= self.y_max
}

// Return a `Bounding_Box` with the min and max values normalized so that
// `x_min <= x_max` and `y_min <= y_max`.
bounding_box_normalize :: proc(self: Bounding_Box($T)) -> Bounding_Box(T) {
	bounds := self
	if !(bounds.x_min <= bounds.x_max) {
		bounds.x_min, bounds.x_max = bounds.x_max, bounds.x_min
	}
	if !(bounds.y_min <= bounds.y_max) {
		bounds.y_min, bounds.y_max = bounds.y_max, bounds.y_min
	}
	return bounds
}
