package mln_builtins

import "core:math"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The dash patterns of `line-dasharray`, as signed distance fields: the
// line layer's textures of its dash arrays, and the per-bucket atlas of
// dash arrays that differ by feature. Both find a pattern by the dash
// array's values themselves (their float bits) and its cap.

// Where a dash pattern is in a texture: its length, in dash array units or, of
// a solid one, in texels, then its height and its middle, as fractions of the
// texture's height.
@(private)
Line_Pattern_Pos :: struct {
	width:  f32,
	height: f32,
	y:      f32,
}

@(private)
Line_Pattern_Cap :: enum {
	Square = 0,
	Round  = 1,
}

// The kind of content in a dash range.
@(private)
Range_Content :: enum {
	Dash,
	Gap,
	Zero_Length_Dash,
	Zero_Length_Gap,
}

@(private = "file", require_results)
range_content_make :: proc(is_dash, is_zero_length: bool) -> Range_Content {
	if is_dash {
		return .Zero_Length_Dash if is_zero_length else .Dash
	}
	return .Zero_Length_Gap if is_zero_length else .Gap
}

// Whether this range represents a dash (as opposed to a gap).
@(private = "file", require_results)
range_content_is_dash :: proc(self: Range_Content) -> bool {
	return self == .Dash || self == .Zero_Length_Dash
}

@(private)
Dash_Range :: struct {
	left:    f32,
	right:   f32,
	content: Range_Content,
}

// `dasharray` has at least one part. Returns memory from `allocator`; free it
// with `delete`.
@(private = "file", require_results)
dash_ranges :: proc(dasharray: []f32, stretch: f32, allocator := context.allocator) -> [dynamic]Dash_Range {
	// If dasharray has an odd length, both the first and last parts are
	// dashes and should be joined seamlessly.
	odd_dash_array := len(dasharray) % 2 == 1

	left := -dasharray[len(dasharray) - 1] * stretch if odd_dash_array else 0.0
	right := dasharray[0] * stretch
	is_dash := true

	ranges := make([dynamic]Dash_Range, 0, len(dasharray), allocator)
	append(&ranges, Dash_Range{left, right, range_content_make(is_dash, dasharray[0] == 0.0)})

	current_dash_length := dasharray[0]
	for dash_length in dasharray[1:] {
		is_dash = !is_dash

		left = current_dash_length * stretch
		current_dash_length += dash_length
		right = current_dash_length * stretch

		append(&ranges, Dash_Range{left, right, range_content_make(is_dash, dash_length == 0.0)})
	}

	return ranges
}

@(private = "file", require_results)
to_alpha :: proc(v: f32) -> u8 {
	return support.saturating_cast(u8, mln_style.fmaxf(0.0, mln_style.fminf(255.0, v)))
}

@(private = "file")
add_round_dash :: proc(ranges: []Dash_Range, y_offset: u32, stretch: f32, n: i32, image: ^mln_style.Alpha_Image) {
	half_stretch := stretch * 0.5

	if len(ranges) == 0 {
		return
	}

	width := image.size.width
	for y in -n ..= n {
		row := i32(y_offset) + n + y
		index := width * u32(row)
		curr_index := 0
		range := ranges[curr_index]

		for x in 0 ..< width {
			if range.right == 0.0 {
				if x != 0 {
					curr_index += 1
					if curr_index < len(ranges) {
						range = ranges[curr_index]
					}
				}
			} else if f32(x) / range.right > 1.0 {
				curr_index += 1
				if curr_index < len(ranges) {
					range = ranges[curr_index]
				}
			}

			dist_left := abs(f32(x) - range.left)
			dist_right := abs(f32(x) - range.right)
			min_dist := mln_style.fminf(dist_left, dist_right)

			dist_middle := f32(y) / f32(n) * (half_stretch + 1.0)
			signed_distance: f32
			if range_content_is_dash(range.content) {
				dist_edge := half_stretch - abs(dist_middle)
				signed_distance = math.sqrt(min_dist * min_dist + dist_edge * dist_edge)
			} else {
				signed_distance = half_stretch - math.sqrt(min_dist * min_dist + dist_middle * dist_middle)
			}

			image.data[int(index + x)] = to_alpha(signed_distance + 128.0)
		}
	}
}

@(private = "file")
add_regular_dash :: proc(ranges: ^[dynamic]Dash_Range, y_offset: u32, image: ^mln_style.Alpha_Image) {
	// Collapse any zero-length range
	kept := 0
	for range in ranges {
		if range.content == .Dash || range.content == .Gap {
			ranges[kept] = range
			kept += 1
		}
	}
	resize(ranges, kept)

	if len(ranges) == 0 {
		return
	}

	if len(ranges) > 1 {
		// Collapse neighbouring same-type parts into a single part
		curr := 0
		next := 1
		for next != len(ranges) {
			if range_content_is_dash(ranges[next].content) == range_content_is_dash(ranges[curr].content) {
				ranges[next].left = ranges[curr].left
				ordered_remove(ranges, curr)
			} else {
				curr += 1
			}
			next = curr + 1
		}
	}

	width := image.size.width
	last_index := len(ranges) - 1
	if range_content_is_dash(ranges[0].content) == range_content_is_dash(ranges[last_index].content) {
		ranges[0].left = ranges[last_index].left - f32(width)
		ranges[last_index].right = ranges[0].right + f32(width)
	}

	index := width * y_offset
	curr_index := 0
	range := ranges[curr_index]

	for x in 0 ..< width {
		if f32(x) / range.right > 1.0 {
			curr_index += 1
			if curr_index < len(ranges) {
				range = ranges[curr_index]
			}
		}

		dist_left := abs(f32(x) - range.left)
		dist_right := abs(f32(x) - range.right)
		min_dist := mln_style.fminf(dist_left, dist_right)
		signed_distance := min_dist if range_content_is_dash(range.content) else -min_dist

		image.data[int(index + x)] = to_alpha(signed_distance + 128.0)
	}
}

@(private = "file")
add_dash_pattern :: proc(
	image: ^mln_style.Alpha_Image,
	y_offset: u32,
	dasharray: []f32,
	pattern_cap: Line_Pattern_Cap,
) -> Line_Pattern_Pos {
	n: u8 = 7 if pattern_cap == .Round else 0
	image_height := f32(image.size.height)
	pos := Line_Pattern_Pos {
		y      = (0.5 + f32(y_offset) + f32(n)) / image_height,
		height = (2.0 * f32(n) + 1.0) / image_height,
	}

	length := math.sum(dasharray)

	// As in a `Dash_Atlas`, a dash array with fewer than two parts or no
	// length is solid. The width is the image's, as the draw's uniforms
	// divide by it and take the smaller of a cross-fade's two.
	if len(dasharray) < 2 || math.is_nan(length) || length <= 0.0 {
		width := image.size.width
		start, end := int(y_offset * width), int((y_offset + 2 * u32(n) + 1) * width)
		slice.fill(image.data[start:end], 255)
		pos.width = f32(width)
		return pos
	}

	stretch := f32(image.size.width) / length
	ranges := dash_ranges(dasharray, stretch, context.temp_allocator)

	if pattern_cap == .Round {
		add_round_dash(ranges[:], y_offset, stretch, i32(n), image)
	} else {
		add_regular_dash(&ranges, y_offset, image)
	}
	pos.width = length
	return pos
}

// A texture of two dash patterns, a `line-dasharray`'s at the zooms a
// frame cross-fades between, and where each is in it. Free it with
// `dash_pattern_texture_destroy`.
@(private)
Dash_Pattern_Texture :: struct {
	from:    Line_Pattern_Pos,
	to:      Line_Pattern_Pos,
	size:    mln_style.Size,
	// The patterns, until the texture uploads them.
	image:   Maybe(mln_style.Alpha_Image), // Owned.
	texture: Maybe(mln_engine.Texture), // Owned.
}

// The texture of the dash patterns `from` and `to`, which it borrows, with
// `cap_` ends. Returns memory from `allocator`; free it with
// `dash_pattern_texture_destroy`.
@(private, require_results)
dash_pattern_texture_make :: proc(
	from, to: []f32,
	cap_: Line_Pattern_Cap,
	allocator := context.allocator,
) -> Dash_Pattern_Texture {
	patterns_identical := slice.equal(from, to)
	pattern_height: u32 = 15 if cap_ == .Round else 1
	height := (1 if patterns_identical else 2) * pattern_height

	// The patterns repeat horizontally, which a texture whose height
	// isn't a power of two can't on OpenGL ES 2 (15 -> 16, 30 -> 32).
	texture_height := u32(math.next_power_of_two(int(height)))
	image := mln_style.bitmap_image_make(mln_style.Exclusive, {256, texture_height}, allocator)

	from_pos := add_dash_pattern(&image, 0, from, cap_)
	to_pos := from_pos if patterns_identical else add_dash_pattern(&image, pattern_height, to, cap_)

	return {from = from_pos, to = to_pos, size = image.size, image = image}
}

@(private)
dash_pattern_texture_destroy :: proc(self: ^Dash_Pattern_Texture) {
	if image, ok := &self.image.?; ok {
		mln_style.bitmap_image_destroy(image)
	}
	if texture, ok := &self.texture.?; ok {
		mln_engine.store_shared_destroy(texture)
	}
	self^ = {}
}

// Makes the texture and uploads the patterns to it, unless it did.
@(private)
dash_pattern_texture_upload :: proc(self: ^Dash_Pattern_Texture, res: ^mln_engine.Resources) {
	image, ok := self.image.?
	if !ok {
		return
	}
	self.image = nil
	defer mln_style.bitmap_image_destroy(&image)
	sampler := mln_gfx.SAMPLER_STATE_DEFAULT
	sampler.filter = .Linear
	sampler.wrap_u = .Repeat
	sampler.wrap_v = .Clamp
	texture := mln_engine.resources_texture(res, .R8_Unorm, sampler)
	size := mln_gfx.Size{image.size.width, image.size.height}
	if err := mln_engine.resources_write_texture(res, &texture, image.data[:], size); err != nil {
		text := strings.builder_make(context.temp_allocator)
		strings.write_string(&text, "Uploading a dash pattern failed: ")
		mln_gfx.gpu_error_format(&text, err)
		mln_engine.resources_fail(res, strings.to_string(text))
	}
	self.texture = texture
}

// The texture, once `dash_pattern_texture_upload` made it, else nil. Borrowed:
// valid while `self` is.
@(private, require_results)
dash_pattern_texture_texture :: proc(self: ^Dash_Pattern_Texture) -> ^mln_engine.Texture {
	texture, _ := &self.texture.?
	return texture
}

// Where a dash pattern is in a `Dash_Atlas`, in texels: the row at its
// middle, the distance between its first and last rows, and its length in
// dash array units.
@(private)
Dash_Entry :: struct {
	y:      f32,
	height: f32,
	width:  f32,
}

// The dash patterns of one bucket's features, for a `line-dasharray` that
// differs by feature: a texture 256 texels wide with a pattern every row,
// or every 15 rows for round caps, and where each pattern is. The first row
// is solid. The texture's height is a power of two, as the patterns repeat
// horizontally.
//
// Free it with `dash_atlas_destroy`.
// derive(Wire)
@(private)
Dash_Atlas :: struct {
	image:    mln_style.Bitmap_Image(mln_style.Exclusive), // Owned.
	next_row: u32 `wire:"skip"`,
	// The patterns added so far, by dash array (as float bits) and cap. The
	// dash arrays come from the list's allocator.
	entries:  [dynamic]Dash_Atlas_Entry `wire:"skip"`, // Owned.
}

// A pattern of a `Dash_Atlas`: its dash array, as float bits, its cap, and
// where it is.
@(private)
Dash_Atlas_Entry :: struct {
	dash_bits: [dynamic]u32, // Owned.
	cap:       Line_Pattern_Cap,
	entry:     Dash_Entry,
}

// The tallest a `Dash_Atlas` grows; WebGPU guarantees 8192.
@(private)
MAX_DASH_ATLAS_HEIGHT :: u32(4096)
@(private = "file")
DASH_ATLAS_WIDTH :: u32(256)

// The solid pattern. Its width is large so that its edges stay sharp.
@(private)
SOLID_DASH :: Dash_Entry {
	y     = 0.0,
	width = f32(DASH_ATLAS_WIDTH),
}

// An empty atlas, which grows in memory from `allocator`. Free it with
// `dash_atlas_destroy`.
@(private, require_results)
dash_atlas_default :: proc(allocator := context.allocator) -> Dash_Atlas {
	return {
		image = mln_style.bitmap_image_default(mln_style.Exclusive, allocator),
		entries = make([dynamic]Dash_Atlas_Entry, allocator),
	}
}

// Returns memory from `allocator`; free it with `dash_atlas_destroy`.
@(private, require_results)
dash_atlas_clone :: proc(self: ^Dash_Atlas, allocator := context.allocator) -> Dash_Atlas {
	clone := Dash_Atlas {
		image    = mln_style.bitmap_image_clone(&self.image, allocator),
		next_row = self.next_row,
		entries  = make([dynamic]Dash_Atlas_Entry, 0, len(self.entries), allocator),
	}
	for entry in self.entries {
		append(
			&clone.entries,
			Dash_Atlas_Entry{slice.clone_to_dynamic(entry.dash_bits[:], allocator), entry.cap, entry.entry},
		)
	}
	return clone
}

@(private)
dash_atlas_destroy :: proc(self: ^Dash_Atlas) {
	mln_style.bitmap_image_destroy(&self.image)
	for entry in self.entries {
		delete(entry.dash_bits)
	}
	delete(self.entries)
	self^ = {}
}

// The pattern of `dasharray`, which it borrows, with `cap_` ends, added if it
// isn't yet. A dash array with fewer than two parts or no length is solid, as is
// every pattern once the atlas is full.
@(private)
dash_atlas_add :: proc(self: ^Dash_Atlas, dasharray: []f32, cap_: Line_Pattern_Cap) -> Dash_Entry {
	allocator := self.entries.allocator
	if self.next_row == 0 {
		solid := make([dynamic]u8, int(DASH_ATLAS_WIDTH), allocator)
		slice.fill(solid[:], 255)
		mln_style.bitmap_image_destroy(&self.image)
		self.image = {
			size = {DASH_ATLAS_WIDTH, 1},
			data = solid,
		}
		self.next_row = 1
	}
	length := math.sum(dasharray)
	if len(dasharray) < 2 || math.is_nan(length) || length <= 0.0 {
		return SOLID_DASH
	}
	for &entry in self.entries {
		if is_dash_bits(entry.dash_bits[:], dasharray) && entry.cap == cap_ {
			return entry.entry
		}
	}
	rows: u32 = 15 if cap_ == .Round else 1
	y_offset := self.next_row
	end := y_offset + rows
	if end > MAX_DASH_ATLAS_HEIGHT {
		support.log_event(.Warn, LOG_TARGET_RENDER, "line-dasharray: too many dash patterns in one tile")
		return SOLID_DASH
	}
	if end > self.image.size.height {
		height := u32(math.next_power_of_two(int(end)))
		mln_style.bitmap_image_resize(&self.image, {DASH_ATLAS_WIDTH, height})
	}
	pattern := mln_style.bitmap_image_make(mln_style.Exclusive, {DASH_ATLAS_WIDTH, rows}, context.temp_allocator)
	pos := add_dash_pattern(&pattern, 0, dasharray, cap_)
	start := int(y_offset * DASH_ATLAS_WIDTH)
	copy(self.image.data[start:start + len(pattern.data)], pattern.data[:])
	self.next_row = end

	// The height spans from the first row's middle to the last's, so
	// that sampling stays within the pattern's rows.
	entry := Dash_Entry {
		y      = f32(y_offset + rows / 2),
		height = f32(rows - 1),
		width  = pos.width,
	}
	append(&self.entries, Dash_Atlas_Entry{dash_bits(dasharray, allocator), cap_, entry})
	return entry
}

// The dash arrays of a texture, as the bits of their values, and its cap.
@(private = "file")
Dash_Key :: struct {
	from: [dynamic]u32, // Owned.
	to:   [dynamic]u32, // Owned.
	cap:  Line_Pattern_Cap,
}

// The bits of the values of `dasharray`. Returns memory from `allocator`; free it
// with `delete`.
@(private = "file", require_results)
dash_bits :: proc(dasharray: []f32, allocator := context.allocator) -> [dynamic]u32 {
	return slice.clone_to_dynamic(slice.reinterpret([]u32, dasharray), allocator)
}

// Whether `bits_` are those of the values of `dasharray`.
@(private = "file", require_results)
is_dash_bits :: proc(bits_: []u32, dasharray: []f32) -> bool {
	return slice.equal(bits_, slice.reinterpret([]u32, dasharray))
}

// Whether `key` is that of the dash arrays `from` and `to` with `cap_`.
@(private = "file", require_results)
is_dash_key :: proc(key: ^Dash_Key, from, to: []f32, cap_: Line_Pattern_Cap) -> bool {
	return key.cap == cap_ && is_dash_bits(key.from[:], from) && is_dash_bits(key.to[:], to)
}

// A line layer's textures of the dash patterns of its constant dash
// arrays, each of two patterns that a frame cross-fades between. It keeps
// those that an update of the layer asks for, so that a dash array that
// keeps changing doesn't keep the textures of its earlier values.
//
// Make it with `line_atlas_default`; free it with `line_atlas_destroy`.
@(private)
Line_Atlas :: struct {
	// The textures, in the order they were made. What they own comes from the
	// list's allocator.
	textures: [dynamic]Line_Atlas_Texture, // Owned.
}

@(private)
Line_Atlas_Texture :: struct {
	key:     Dash_Key, // Owned.
	texture: Dash_Pattern_Texture, // Owned.
	// Whether a `line_atlas_add` asked for the texture since the last
	// `line_atlas_drop_unused`.
	used:    bool,
}

@(private = "file")
line_atlas_texture_destroy :: proc(self: ^Line_Atlas_Texture) {
	delete(self.key.from)
	delete(self.key.to)
	dash_pattern_texture_destroy(&self.texture)
	self^ = {}
}

// An atlas without textures, which grows in memory from `allocator`. Free it
// with `line_atlas_destroy`.
@(private, require_results)
line_atlas_default :: proc(allocator := context.allocator) -> Line_Atlas {
	return {textures = make([dynamic]Line_Atlas_Texture, allocator)}
}

@(private)
line_atlas_destroy :: proc(self: ^Line_Atlas) {
	support.destroy_list(&self.textures, line_atlas_texture_destroy)
	self^ = {}
}

// The texture of the dash patterns `from` and `to`, which it borrows, with
// `cap_` ends, made if the atlas has none, which the next upload uploads. The
// next `line_atlas_drop_unused` keeps it. Borrowed: valid until the atlas
// changes.
@(private)
line_atlas_add :: proc(self: ^Line_Atlas, from, to: []f32, cap_: Line_Pattern_Cap) -> ^Dash_Pattern_Texture {
	for &entry in self.textures {
		if is_dash_key(&entry.key, from, to, cap_) {
			entry.used = true
			return &entry.texture
		}
	}
	allocator := self.textures.allocator
	append(
		&self.textures,
		Line_Atlas_Texture {
			key = {dash_bits(from, allocator), dash_bits(to, allocator), cap_},
			texture = dash_pattern_texture_make(from, to, cap_, allocator),
			used = true,
		},
	)
	return &self.textures[len(self.textures) - 1].texture
}

// The texture of the dash patterns `from` and `to` with `cap_` ends, or nil if
// the atlas doesn't have it. Borrowed: valid until the atlas changes.
@(private, require_results)
line_atlas_get :: proc(self: ^Line_Atlas, from, to: []f32, cap_: Line_Pattern_Cap) -> ^Dash_Pattern_Texture {
	for &entry in self.textures {
		if is_dash_key(&entry.key, from, to, cap_) {
			return &entry.texture
		}
	}
	return nil
}

// Drops the textures that no `line_atlas_add` asked for since the last call.
@(private)
line_atlas_drop_unused :: proc(self: ^Line_Atlas) {
	kept := 0
	for &entry in self.textures {
		if entry.used {
			entry.used = false
			self.textures[kept] = entry
			kept += 1
		} else {
			line_atlas_texture_destroy(&entry)
		}
	}
	resize(&self.textures, kept)
}

// Uploads the patterns of the textures that haven't uploaded theirs.
@(private)
line_atlas_upload :: proc(self: ^Line_Atlas, res: ^mln_engine.Resources) {
	for &entry in self.textures {
		dash_pattern_texture_upload(&entry.texture, res)
	}
}
