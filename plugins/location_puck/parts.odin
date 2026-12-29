package mln_plugins_location_puck

// The parts a layer shows, from the bottom up, and where each lies on the
// ground or in the viewport around an anchor of its position.

import "core:c/libc"
import "core:math"
import "core:math/linalg"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// A part's shape, as the program draws it in its unit square.
@(private)
Shape :: enum u8 {
	// A disc of radius 1 with a border inside its edge.
	Disc       = 0,
	// A sector of the unit disc about north, which fades outward.
	Sector     = 1,
	// A soft disc.
	Shadow     = 2,
	// An arrow pointing north.
	Arrow      = 3,
	// A premultiplied RGBA style image mapped onto `[-1, 1]²`.
	Image_Rgba = 4,
	// A single-channel SDF style image tinted by `fill`.
	Image_Sdf  = 5,
}

// Which mesh (and therefore sprite texture binding) draws a `Part`.
@(private)
Mesh_Slot :: enum u8 {
	Procedural    = 0,
	Bearing_Image = 1,
	Puck_Image    = 2,
}

// How `puck-image` aligns when the map is pitched.
@(private)
Pitch_Alignment :: enum u8 {
	// Stands upright facing the camera (billboarded).
	Viewport,
	// Lies flat on the ground, foreshortened with map pitch.
	Map,
}

@(private = "file", require_results)
pitch_alignment_from_enum :: proc(index: u32) -> Pitch_Alignment {
	return .Map if index == 1 else .Viewport
}

// How a part is oriented in the map or viewport.
@(private)
Orientation :: enum u8 {
	// Fixed to the map's east/north frame (accuracy circle).
	Fixed,
	// Lies on the ground and turns with `puck-bearing`.
	Bearing,
	// Lies on the ground, oriented upright relative to the viewport.
	Screen_Up,
	// Stands upright facing the camera in viewport space.
	Billboard,
}

@(private)
Place :: enum u8 {
	Ground,
	Lifted,
	Dropped,
}

// Half the size of a part along each axis in logical pixels, or its radius in
// meters.
@(private = "file")
Extent :: union #no_nil {
	[2]f32,
	f32,
}

@(private = "file", require_results)
extent_is_positive :: proc(self: Extent) -> bool {
	switch size in self {
	case [2]f32:
		return size[0] > 0.0 && size[1] > 0.0
	case f32:
		return size > 0.0
	}
	return false
}

@(private = "file")
Border :: union #no_nil {
	Border_Pixels,
	Border_Share,
}

@(private = "file")
Border_Pixels :: distinct f32

@(private = "file")
Border_Share :: distinct f32

@(private = "file", require_results)
border_is_positive :: proc(self: Border) -> bool {
	switch width in self {
	case Border_Pixels:
		return width > 0.0
	case Border_Share:
		return width > 0.0
	}
	return false
}

// Resolved style-image metadata for the puck and bearing slots; nil for an
// image that is not set or not there.
@(private)
Image_Inputs :: struct {
	puck:    Maybe(Image_Meta),
	bearing: Maybe(Image_Meta),
}

// One of the shapes a layer draws.
@(private)
Part :: struct {
	shape:        Shape,
	mesh:         Mesh_Slot,
	place:        Place,
	orientation:  Orientation,
	extent:       Extent,
	border_width: Border,
	half_width:   f32,
	fill:         mln_plugin.Color,
	border:       mln_plugin.Color,
	hit:          bool,
}

@(private = "file", require_results)
part_is_visible :: proc(self: ^Part) -> bool {
	if !extent_is_positive(self.extent) {
		return false
	}
	switch self.shape {
	case .Image_Rgba:
		return true
	case .Image_Sdf:
		return self.fill.a > 0.0
	case .Disc, .Sector, .Shadow, .Arrow:
		return self.fill.a > 0.0 || (self.border.a > 0.0 && border_is_positive(self.border_width))
	}
	return false
}

// Where a query hits the part, in its unit square: the arrow's triangle,
// the image's quad, or a polygon inside the disc. Returns memory from
// `allocator`; free it with `delete`.
@(private, require_results)
part_outline :: proc(self: ^Part, allocator := context.allocator) -> [][2]f64 {
	outline := make([dynamic][2]f64, allocator)
	switch self.shape {
	case .Arrow:
		append(&outline, [2]f64{0.0, -1.0}, [2]f64{0.39, -0.28}, [2]f64{-0.39, -0.28})
	case .Image_Rgba, .Image_Sdf:
		append(&outline, [2]f64{-1.0, -1.0}, [2]f64{1.0, -1.0}, [2]f64{1.0, 1.0}, [2]f64{-1.0, 1.0})
	case .Disc, .Sector, .Shadow:
		SIDES :: 24
		reserve(&outline, SIDES)
		for i in 0 ..< SIDES {
			sin, cos := support.sin_cos(f64(i) * f64(math.TAU) / f64(SIDES))
			append(&outline, [2]f64{cos, sin})
		}
	}
	return outline[:]
}

// Snapshot of evaluated paint inputs controlling which parts draw.
@(private)
Paint_Values :: struct {
	bearing_visible:         bool,
	bearing_radius:          f32,
	bearing_color:           mln_plugin.Color,
	bearing_image_set:       bool,
	bearing_image_size:      f32,
	bearing_accuracy:        f32,
	bearing_accuracy_radius: f32,
	bearing_accuracy_color:  mln_plugin.Color,
	accuracy_radius:         f32,
	accuracy_color:          mln_plugin.Color,
	accuracy_border_width:   f32,
	accuracy_border_color:   mln_plugin.Color,
	radius:                  f32,
	color:                   mln_plugin.Color,
	border_width:            f32,
	border_color:            mln_plugin.Color,
	image_set:               bool,
	image_size:              f32,
	image_pitch_alignment:   Pitch_Alignment,
	shadow_radius:           f32,
	shadow_color:            mln_plugin.Color,
}

@(private = "file", require_results)
paint_values_from_evaluated :: proc(evaluated: ^mln_plugin.Evaluated_Layer) -> Paint_Values {
	f :: proc(evaluated: ^mln_plugin.Evaluated_Layer, slot: u32) -> f32 {
		return mln_plugin.evaluated_layer_paint_f32(evaluated, slot) or_else 0.0
	}
	c :: proc(evaluated: ^mln_plugin.Evaluated_Layer, slot: u32) -> mln_plugin.Color {
		return mln_plugin.evaluated_layer_paint_color(evaluated, slot) or_else mln_plugin.COLOR_TRANSPARENT
	}
	non_empty :: proc(evaluated: ^mln_plugin.Evaluated_Layer, slot: u32) -> bool {
		s, err := mln_plugin.evaluated_layer_paint_str(evaluated, slot)
		return err == nil && s != ""
	}
	return {
		bearing_visible = mln_plugin.evaluated_layer_paint_bool(evaluated, SLOT_BEARING_VISIBLE) or_else false,
		bearing_radius = f(evaluated, SLOT_BEARING_RADIUS),
		bearing_color = c(evaluated, SLOT_BEARING_COLOR),
		bearing_image_set = non_empty(evaluated, SLOT_BEARING_IMAGE),
		bearing_image_size = f(evaluated, SLOT_BEARING_IMAGE_SIZE),
		bearing_accuracy = f(evaluated, SLOT_BEARING_ACCURACY),
		bearing_accuracy_radius = f(evaluated, SLOT_BEARING_ACCURACY_RADIUS),
		bearing_accuracy_color = c(evaluated, SLOT_BEARING_ACCURACY_COLOR),
		accuracy_radius = f(evaluated, SLOT_ACCURACY_RADIUS),
		accuracy_color = c(evaluated, SLOT_ACCURACY_COLOR),
		accuracy_border_width = f(evaluated, SLOT_ACCURACY_BORDER_WIDTH),
		accuracy_border_color = c(evaluated, SLOT_ACCURACY_BORDER_COLOR),
		radius = f(evaluated, SLOT_RADIUS),
		color = c(evaluated, SLOT_COLOR),
		border_width = f(evaluated, SLOT_BORDER_WIDTH),
		border_color = c(evaluated, SLOT_BORDER_COLOR),
		image_set = non_empty(evaluated, SLOT_IMAGE),
		image_size = f(evaluated, SLOT_IMAGE_SIZE),
		image_pitch_alignment = pitch_alignment_from_enum(
			mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_IMAGE_PITCH_ALIGNMENT) or_else 0,
		),
		shadow_radius = f(evaluated, SLOT_SHADOW_RADIUS),
		shadow_color = c(evaluated, SLOT_SHADOW_COLOR),
	}
}

// Whether `evaluated` may produce any visible part once images are resolved.
@(private, require_results)
has_visible_parts :: proc(evaluated: ^mln_plugin.Evaluated_Layer) -> bool {
	paint := paint_values_from_evaluated(evaluated)
	return(
		len(parts_from_values(&paint, {}, context.temp_allocator)) > 0 ||
		(paint.image_set && paint.image_size > 0.0) ||
		(paint.bearing_visible && paint.bearing_image_set && paint.bearing_image_size > 0.0) \
	)
}

// The parts that `evaluated` shows, from the bottom up. Returns memory from
// `allocator`; free it with `delete`.
@(private, require_results)
parts :: proc(evaluated: ^mln_plugin.Evaluated_Layer, images: Image_Inputs, allocator := context.allocator) -> []Part {
	paint := paint_values_from_evaluated(evaluated)
	return parts_from_values(&paint, images, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
parts_from_values :: proc(paint: ^Paint_Values, images: Image_Inputs, allocator := context.allocator) -> []Part {
	make_ :: proc(shape: Shape, place: Place, extent: Extent, fill: mln_plugin.Color) -> Part {
		return {
			shape = shape,
			mesh = .Procedural,
			place = place,
			orientation = .Bearing,
			extent = extent,
			border_width = Border_Pixels(0.0),
			fill = fill,
			border = mln_plugin.COLOR_TRANSPARENT,
		}
	}

	accuracy := make_(.Disc, .Ground, support.max_num(paint.accuracy_radius, 0.0), paint.accuracy_color)
	accuracy.orientation = .Fixed
	accuracy.border_width = Border_Pixels(support.max_num(paint.accuracy_border_width, 0.0))
	accuracy.border = paint.accuracy_border_color

	half_width := math.to_radians(support.clamp_nan(paint.bearing_accuracy, 0.0, 180.0))
	sector_r := support.max_num(paint.bearing_accuracy_radius, 0.0) if half_width > 0.0 else 0.0
	sector := make_(.Sector, .Ground, [2]f32{sector_r, sector_r}, paint.bearing_accuracy_color)
	sector.half_width = half_width

	shadow_r := support.max_num(paint.shadow_radius, 0.0)
	shadow := make_(.Shadow, .Dropped, [2]f32{shadow_r, shadow_r}, paint.shadow_color)

	bearing: Maybe(Part)
	if paint.bearing_visible && paint.bearing_image_set {
		if meta, ok := images.bearing.?; ok {
			part := make_(
				.Image_Sdf if meta.sdf else .Image_Rgba,
				.Lifted,
				image_meta_logical_half_size(meta, paint.bearing_image_size),
				paint.bearing_color,
			)
			part.mesh = .Bearing_Image
			part.hit = true
			bearing = part
		}
	} else if paint.bearing_visible {
		r := support.max_num(paint.bearing_radius, 0.0)
		part := make_(.Arrow, .Lifted, [2]f32{r, r}, paint.bearing_color)
		part.hit = true
		bearing = part
	}

	puck: Maybe(Part)
	if paint.image_set {
		if meta, ok := images.puck.?; ok {
			part := make_(
				.Image_Sdf if meta.sdf else .Image_Rgba,
				.Lifted,
				image_meta_logical_half_size(meta, paint.image_size),
				paint.color,
			)
			part.mesh = .Puck_Image
			part.orientation = .Screen_Up if paint.image_pitch_alignment == .Map else .Billboard
			part.hit = true
			puck = part
		}
	} else {
		radius, border := support.max_num(paint.radius, 0.0), support.max_num(paint.border_width, 0.0)
		outer := radius + border if radius > 0.0 else 0.0
		part := make_(.Disc, .Lifted, [2]f32{outer, outer}, paint.color)
		part.border_width = Border_Share(border / outer if outer > 0.0 else 0.0)
		part.border = paint.border_color
		part.hit = true
		puck = part
	}

	candidates := [?]Maybe(Part){accuracy, sector if paint.bearing_visible else nil, shadow, bearing, puck}
	result := make([dynamic]Part, 0, len(candidates), allocator)
	for &candidate in candidates {
		part := (&candidate.?) or_continue
		if part_is_visible(part) {
			append(&result, part^)
		}
	}
	return result[:]
}

// Mean Earth radius in meters, matching the globe projection's unit sphere.
@(private = "file")
GLOBE_RADIUS_M :: f64(6_371_008.8)

// The ground and viewport frame around an anchor of a layer's position, as a
// view sees it.
@(private)
Ground :: struct {
	is_globe:     bool,
	point:        [2]f64,
	height:       f64,
	pixel:        f64,
	globe_pixel:  f64,
	screen_scale: f64,
	east:         [2]f64,
	north:        [2]f64,
	lift:         [2]f64,
	// The sine, then the cosine, of the screen's up direction.
	up:           [2]f64,
	// The sine, then the cosine, of the bearing.
	heading:      [2]f64,
}

@(private, require_results)
ground_make :: proc(evaluated: ^mln_plugin.Evaluated_Layer, view: ^mln_plugin.View, anchor: ^Anchor) -> Ground {
	info := mln_plugin.view_info(view)
	farther := anchor.distance / info.camera_to_center_distance
	compensation := f64(
		support.clamp_nan(
			mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_PERSPECTIVE_COMPENSATION) or_else 0.85,
			0.0,
			1.0,
		),
	)
	scale := 1.0 - compensation + farther * compensation
	screen_scale := scale / farther if farther > 0.0 && farther < math.INF_F64 else 1.0
	pixel := scale * anchor.pixels_to_tile_units
	globe_pixel := scale * anchor.globe_extrude_scale

	up: [2]f64
	up[0], up[1] = support.sin_cos(-info.angle_rad)
	tilt_disp := f64(
		support.max_num(mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_TILT_DISPLACEMENT) or_else 0.0, 0.0),
	)
	lift := info.pitch_rad * tilt_disp * farther * pixel
	bearing_deg := f64(mln_plugin.evaluated_layer_paint_rotation_degrees(evaluated, SLOT_BEARING) or_else 0.0)
	heading: [2]f64
	heading[0], heading[1] = support.sin_cos(math.to_radians(bearing_deg))
	return {
		is_globe = info.is_globe,
		point = anchor.point,
		height = anchor.height,
		pixel = pixel,
		globe_pixel = globe_pixel,
		screen_scale = screen_scale,
		east = anchor.east,
		north = anchor.north,
		lift = {up[0] * lift, -up[1] * lift},
		up = up,
		heading = heading,
	}
}

@(private, require_results)
ground_center :: proc(self: ^Ground, place: Place) -> [2]f64 {
	switch place {
	case .Lifted:
		return self.point + self.lift
	case .Dropped:
		return self.point - self.lift
	case .Ground:
	}
	return self.point
}

// Logical-pixel half-extents of a billboarded part on screen, including
// perspective compensation.
@(private, require_results)
ground_billboard_half_px :: proc(self: ^Ground, part: ^Part) -> [2]f64 {
	extent, in_pixels := part.extent.([2]f32)
	return ([2]f64)(extent) * self.screen_scale if in_pixels else {}
}

// The part's center, then the axes of its unit square, in tile units.
@(private, require_results)
ground_square :: proc(self: ^Ground, part: ^Part) -> [3][2]f64 {
	center := ground_center(self, part.place)
	switch extent in part.extent {
	case f32:
		r := f64(extent)
		return {center, self.east * r, -self.north * r}
	case [2]f32:
		r := ([2]f64)(extent) * self.pixel
		if part.orientation == .Screen_Up {
			sin, cos := self.up[0], self.up[1]
			return {center, {cos * r.x, sin * r.x}, {-sin * r.y, cos * r.y}}
		}
		// Project the geographic heading through the ground frame so
		// pixel-sized arrows, images, and sectors point along the
		// projected direction without stretching their shape.
		sin, cos := f64(0.0), f64(1.0)
		if part.orientation == .Bearing {
			sin, cos = self.heading[0], self.heading[1]
		}
		fwd := sin * self.east + cos * self.north
		length := libc.hypot(fwd[0], fwd[1])
		fwd_dir := [2]f64{sin, -cos}
		if length > 0.0 && length < math.INF_F64 {
			fwd_dir = fwd / length
		}
		return {center, {-fwd_dir[1] * r.x, fwd_dir[0] * r.x}, -fwd_dir * r.y}
	}
	return {}
}

// Angular tangent axes `[east_x, south_x, east_y, south_y]` in radians on
// the unit globe for the part's unit square.
@(private = "file", require_results)
ground_globe_axes :: proc(self: ^Ground, part: ^Part) -> [4]f64 {
	rx, ry: f64
	sin, cos := f64(0.0), f64(1.0)
	switch extent in part.extent {
	case f32:
		rx = f64(extent) / GLOBE_RADIUS_M
		ry = rx
	case [2]f32:
		rx = f64(extent[0]) * self.globe_pixel
		ry = f64(extent[1]) * self.globe_pixel
		switch part.orientation {
		case .Screen_Up:
			sin, cos = self.up[0], self.up[1]
		case .Bearing:
			sin, cos = self.heading[0], self.heading[1]
		case .Fixed, .Billboard:
		}
	}
	return {cos * rx, sin * rx, -sin * ry, cos * ry}
}

// Maps a unit-square coordinate `uv` (`[u, v]`) of `part` into `tile`'s
// units, using the geodesic exponential map on the globe so hit queries match
// the vertex shaders.
@(private, require_results)
ground_part_point :: proc(self: ^Ground, part: ^Part, tile: mln_plugin.Tile_Id, uv: [2]f64) -> [2]f64 {
	u, v := uv[0], uv[1]
	if !self.is_globe {
		square := ground_square(self, part)
		center, x, y := square[0], square[1], square[2]
		return center + u * x + v * y
	}
	PI :: f64(math.PI)
	TAU :: f64(math.TAU)
	center := ground_center(self, part.place)
	tiles := f64(u32(1) << tile.canonical_z)
	mx := (f64(tile.canonical_x) + center[0] / EXTENT) / tiles
	my := (f64(tile.canonical_y) + center[1] / EXTENT) / tiles
	lng := mx * TAU - PI
	t := math.exp(PI - my * TAU)
	t2 := t * t
	sin_lat := (t2 - 1.0) / (t2 + 1.0)
	cos_lat := (2.0 * t) / (t2 + 1.0)
	sin_lng, cos_lng := support.sin_cos(lng)
	unit_center := [3]f64{sin_lng * cos_lat, sin_lat, cos_lng * cos_lat}

	raw_east := [3]f64{unit_center[2], 0.0, -unit_center[0]}
	east_len := libc.hypot(raw_east[0], raw_east[2])
	axis_east := [3]f64{1.0, 0.0, 0.0}
	if east_len > 1e-6 {
		axis_east = {raw_east[0] / east_len, 0.0, raw_east[2] / east_len}
	}
	axis_south := linalg.cross(axis_east, unit_center)

	axes := ground_globe_axes(self, part)
	ang_e := axes[0] * u + axes[2] * v
	ang_s := axes[1] * u + axes[3] * v
	theta := libc.hypot(ang_e, ang_s)
	sinc, cos_t := f64(1.0), f64(1.0)
	if theta > 1e-9 {
		sinc, cos_t = support.sin_cos(theta)
		sinc /= theta
	}
	point := unit_center * cos_t + (axis_east * ang_e + axis_south * ang_s) * sinc
	py := support.clamp_nan(point.y, f64(-1.0) + f64(1e-12), f64(1.0) - f64(1e-12))

	raw_mx := libc.atan2(point.x, point.z) / TAU + 0.5
	out_mx := mx + support.rem_euclid(raw_mx - mx + 0.5, 1.0) - 0.5
	out_my := 0.5 - libc.log((1.0 + py) / (1.0 - py)) / (2.0 * TAU)
	return {(out_mx * tiles - f64(tile.canonical_x)) * EXTENT, (out_my * tiles - f64(tile.canonical_y)) * EXTENT}
}

@(private, require_results)
ground_draw :: proc(self: ^Ground, part: ^Part, pixel_ratio: f32, pixels_to_gl_units: [2]f32) -> Part_Draw {
	center, axis_x, axis_y: [2]f32
	globe_axes: [4]f32
	billboard: f32
	if part.orientation == .Billboard {
		center = ([2]f32)(ground_center(self, part.place))
		half := ground_billboard_half_px(self, part)
		axis_x = {f32(half[0]) * pixels_to_gl_units[0], 0.0}
		axis_y = {0.0, f32(half[1]) * pixels_to_gl_units[1]}
		billboard = 1.0
	} else {
		square := ground_square(self, part)
		center = ([2]f32)(square[0])
		axis_x = ([2]f32)(square[1])
		axis_y = ([2]f32)(square[2])
		globe_axes = ([4]f32)(ground_globe_axes(self, part))
	}
	border_width, share: f32
	switch width in part.border_width {
	case Border_Pixels:
		border_width = f32(width) * pixel_ratio
	case Border_Share:
		border_width, share = f32(width), 1.0
	}
	return {
		style = {f32(u8(part.shape)), border_width, part.half_width, share},
		fill = mln_plugin.color_to_premultiplied(part.fill),
		border = mln_plugin.color_to_premultiplied(part.border),
		ground = {f32(self.point[0]), f32(self.point[1]), f32(self.height), billboard},
		globe_axes = globe_axes,
		center = center,
		axis_x = axis_x,
		axis_y = axis_y,
	}
}
