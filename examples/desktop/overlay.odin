package mln_examples_desktop

// The controls' paint, which the window's backend draws over the map
// before presenting each frame: each backend draws the same prepared meshes
// with its own pipeline (metal_overlay_darwin.odin, vulkan_overlay.odin,
// gl_overlay.odin, d3d12_overlay_windows.odin).

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:microui"

// The target of this file's events.
@(private = "file")
LOG_TARGET :: "mln_desktop::overlay"

// The render thread's paint state, which the UI loop and the overlay share: a
// strong reference. Share it with `support.arc_clone` and release it with
// `support.arc_release`.
@(private)
Shared_Paint :: ^Paint

// The controls' last frame, which the overlay paints over each frame of the
// map until the next. Only the render thread uses it.
@(private)
Paint :: struct {
	using arc:          support.Arc,
	primitives:         [dynamic]Clipped_Shape, // Owned, as each shape is.
	// The textures to update before painting, and to free after.
	textures:           Textures_Delta, // Owned.
	pixels_per_point:   f32,
	// The GPU that the overlay draws on, where only the overlay can name
	// it: OpenGL's renderer, which its context names.
	renderer:           Maybe(string), // Owned, from `contents_allocator`.
	contents_allocator: runtime.Allocator,
}

// A strong reference to a paint without shapes, whose memory comes from
// `allocator`; release it with `support.arc_release`. It has the controls'
// texture to send.
@(private, require_results)
paint_create :: proc(allocator := context.allocator) -> Shared_Paint {
	paint := support.arc_create(
		Paint {
			primitives = make([dynamic]Clipped_Shape, allocator),
			textures = textures_delta_default(allocator),
			contents_allocator = allocator,
		},
		paint_destroy,
		allocator,
	)
	paint_resend_textures(paint)
	return paint
}

// Has the next paint send every texture again, whole, for an overlay that has
// none (a texture is sent once): microui's atlas, the controls' only one.
@(private)
paint_resend_textures :: proc(self: ^Paint) {
	textures_delta_clear(&self.textures)
	// The atlas holds how much of the ink covers each texel: white, in
	// premultiplied colors, takes the color of what it paints.
	atlas := make([dynamic]Color32, 0, len(microui.default_atlas_alpha), self.contents_allocator)
	for alpha in microui.default_atlas_alpha {
		append(&atlas, Color32{alpha, alpha, alpha, alpha})
	}
	append(
		&self.textures.set,
		Textures_Delta_Set {
			Texture_Id(0),
			Image_Delta {
				size = {microui.DEFAULT_ATLAS_WIDTH, microui.DEFAULT_ATLAS_HEIGHT},
				pixels = atlas,
				options = {magnification = .Linear, minification = .Linear, wrap_mode = .Clamp_To_Edge},
			},
		},
	)
}

@(private = "file")
paint_destroy :: proc(self: ^Paint) {
	// The window closes with these unpainted, which is fine.
	textures_delta_clear(&self.textures)
	clipped_shapes_destroy(&self.primitives)
	textures_delta_destroy(&self.textures)
	if renderer, ok := self.renderer.?; ok {
		delete(renderer, self.contents_allocator)
	}
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Initializes an overlay's painter on the first frame, latching failure so a
// broken backend logs once and skips subsequent frames.
//
// `make_` gets `data`, and its error lives in temp memory. The result is nil once
// `make_` has failed, else the painter.
// Borrowed: valid until `painter` changes.
@(private, require_results)
init_painter :: proc(
	painter: ^Maybe($P),
	failed: ^bool,
	make_: proc(data: ^$D) -> (painter: P, err: Maybe(string)),
	data: ^D,
) -> ^P {
	if failed^ {
		return nil
	}
	if painter^ == nil {
		new_, err := make_(data)
		if error, bad := err.?; bad {
			support.log_event(.Error, LOG_TARGET, "The controls can't be drawn", {"error", error})
			failed^ = true
			return nil
		}
		painter^ = new_
	}
	return &painter.?
}

// The updates that an overlay applies to its textures. The controls have one
// texture, the atlas of microui's font and icons.

// A texture of the controls. The zero value is the atlas.
@(private)
Texture_Id :: distinct u64

// The textures to update before painting, and to free after. Make it with
// `textures_delta_default`.
@(private)
Textures_Delta :: struct {
	set:  [dynamic]Textures_Delta_Set, // Owned, as each update is.
	free: [dynamic]Texture_Id, // Owned.
}

// An update of `Textures_Delta`.
@(private)
Textures_Delta_Set :: struct {
	id:    Texture_Id,
	delta: Image_Delta, // Owned.
}

// Returns memory from `allocator`; free it with `textures_delta_destroy`.
@(private, require_results)
textures_delta_default :: proc(allocator := context.allocator) -> Textures_Delta {
	return {set = make([dynamic]Textures_Delta_Set, allocator), free = make([dynamic]Texture_Id, allocator)}
}

// Drops the updates and keeps the lists.
@(private)
textures_delta_clear :: proc(self: ^Textures_Delta) {
	for &entry in self.set {
		delete(entry.delta.pixels)
	}
	clear(&self.set)
	clear(&self.free)
}

@(private)
textures_delta_destroy :: proc(self: ^Textures_Delta) {
	textures_delta_clear(self)
	delete(self.set)
	delete(self.free)
	self^ = {}
}

// A new texture, or a region of an existing one.
@(private)
Image_Delta :: struct {
	// Its width and height.
	size:    [2]int,
	// Premultiplied, row by row.
	pixels:  [dynamic]Color32, // Owned.
	options: Texture_Options,
	// The region's corner; nil for a whole new texture.
	pos:     Maybe([2]int),
}

// How a texture is sampled.
@(private)
Texture_Options :: struct {
	magnification: Texture_Filter,
	minification:  Texture_Filter,
	wrap_mode:     Texture_Wrap_Mode,
}

// How a texture is sampled between its texels.
@(private)
Texture_Filter :: enum u8 {
	Nearest,
	Linear,
}

// How a texture is sampled past its edges.
@(private)
Texture_Wrap_Mode :: enum u8 {
	Clamp_To_Edge,
	Repeat,
	Mirrored_Repeat,
}

// The mesh and texture preparation that the overlays share.

// The size of a vertex: position and texture coordinates as f32 pairs, then
// the color as four bytes.
@(private)
MESH_VERTEX_STRIDE :: 20

// One indexed mesh draw inside a `Mesh_Prepared_Frame`. `clip` is
// `{x0, y0, x1, y1}` in physical pixels, clamped to the target.
@(private)
Mesh_Mesh_Draw :: struct {
	clip:         [4]u32,
	texture_id:   Texture_Id,
	first_vertex: u32,
	first_index:  u32,
	index_count:  u32,
}

// Free it with `mesh_prepared_frame_destroy`.
@(private)
Mesh_Prepared_Frame :: struct {
	vertices:    [dynamic]u8, // Owned.
	indices:     [dynamic]u8, // Owned.
	screen_size: [2]f32,
	draws:       [dynamic]Mesh_Mesh_Draw, // Owned.
}

@(private)
mesh_prepared_frame_destroy :: proc(self: ^Mesh_Prepared_Frame) {
	delete(self.vertices)
	delete(self.indices)
	delete(self.draws)
	self^ = {}
}

// The `{width, height}` and tightly packed RGBA8 bytes of a texture update; not
// ok for an empty one. Returns memory from `allocator`.
@(private, require_results)
mesh_texture_pixels :: proc(
	delta: ^Image_Delta,
	allocator := context.allocator,
) -> (
	size: [2]u32,
	pixels: []u8,
	ok: bool,
) {
	w, h := delta.size[0], delta.size[1]
	if w <= 0 || h <= 0 {
		return {}, nil, false
	}
	list := make([dynamic]u8, 0, len(delta.pixels) * size_of(Color32), allocator)
	append(&list, ..slice.to_bytes(delta.pixels[:]))
	return {u32(w), u32(h)}, list[:], true
}

// Buffers of `gpu` with the vertices and the indexes of `frame`, which is not
// empty; destroy them once the draws are recorded. The error lives in temp
// memory.
@(private, require_results)
mesh_create_buffers :: proc(
	gpu: ^mln_gfx.Gpu,
	frame: ^Mesh_Prepared_Frame,
) -> (
	vertex, index: mln_gfx.Buffer_Id,
	err: Maybe(string),
) {
	upload :: proc(
		gpu: ^mln_gfx.Gpu,
		usage: mln_gfx.Buffer_Usage,
		data: []u8,
	) -> (
		buffer: mln_gfx.Buffer_Id,
		err: Maybe(string),
	) {
		created: mln_gfx.Gpu_Error
		buffer, created = mln_gfx.gpu_create_buffer(gpu, &{label = "controls", usage = usage, size = u64(len(data))})
		gpu_error_text(created) or_return
		err = gpu_error_text(mln_gfx.gpu_write_buffer(gpu, buffer, 0, data))
		if err != nil {
			mln_gfx.destroy_unused(gpu, {buffer})
		}
		return
	}
	vertex = upload(gpu, .Vertex, frame.vertices[:]) or_return
	index, err = upload(gpu, .Index, frame.indices[:])
	if err != nil {
		mln_gfx.destroy_unused(gpu, {vertex})
	}
	return
}

// A texture of `gpu` for the controls, with `pixels` in it. The error lives in
// temp memory.
@(private, require_results)
mesh_create_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	size: mln_gfx.Size,
	pixels: []u8,
) -> (
	texture: mln_gfx.Texture_Id,
	err: Maybe(string),
) {
	created: mln_gfx.Gpu_Error
	texture, created = mln_gfx.gpu_create_texture(
		gpu,
		&{label = "controls", size = size, format = .Rgba8_Unorm, usage = {sampled = true}, sample_count = 1},
	)
	gpu_error_text(created) or_return
	err = gpu_error_text(mln_gfx.gpu_write_texture(gpu, texture, mln_gfx.texture_region_whole(size), pixels))
	if err != nil {
		mln_gfx.destroy_unused(gpu, {texture})
	}
	return
}

// The message of `error`, in temp memory; nil for none.
@(private, require_results)
gpu_error_text :: proc(error: mln_gfx.Gpu_Error) -> Maybe(string) {
	if error == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, error)
	return strings.to_string(b)
}

// Packs the visible shapes, tessellated, into contiguous vertex/index byte
// buffers and a draw list with pixel-clamped scissor rects; not ok when there is
// nothing to draw.
//
// `size` is the target's in physical pixels. `has_atlas` says whether the
// painter has the texture that every shape samples; without it, nothing is
// drawn. Returns memory from `allocator`; free it with
// `mesh_prepared_frame_destroy`.
@(private, require_results)
mesh_prepare_frame :: proc(
	primitives: []Clipped_Shape,
	size: [2]u32,
	pixels_per_point: f32,
	has_atlas: bool,
	allocator := context.allocator,
) -> (
	prepared: Mesh_Prepared_Frame,
	ok: bool,
) {
	if !has_atlas {
		return {}, false
	}
	width, height := f32(size[0]), f32(size[1])
	vertices := make([dynamic]u8, allocator)
	indices := make([dynamic]u8, allocator)
	draws := make([dynamic]Mesh_Mesh_Draw, allocator)
	pixels :: proc(points, pixels_per_point, limit: f32) -> u32 {
		return support.saturating_cast(u32, support.clamp_nan(math.round(points * pixels_per_point), 0.0, limit))
	}
	// Every shape samples the atlas, the only texture.
	texture_id := Texture_Id(0)
	// The clip rectangle of the last draw, in points.
	last_clip: microui.Rect
	for &primitive in primitives {
		clip := primitive.clip_rect
		x0 := pixels(f32(clip.x), pixels_per_point, width)
		y0 := pixels(f32(clip.y), pixels_per_point, height)
		x1 := pixels(f32(clip.x) + f32(clip.w), pixels_per_point, width)
		y1 := pixels(f32(clip.y) + f32(clip.h), pixels_per_point, height)
		if x1 <= x0 || y1 <= y0 {
			continue
		}
		first_vertex := len(vertices) / MESH_VERTEX_STRIDE
		first_index := len(indices) / size_of(u32)
		mesh_tessellate(&primitive.shape, pixels_per_point, &vertices, &indices)
		index_count := len(indices) / size_of(u32) - first_index
		if index_count == 0 {
			continue
		}
		// Shapes in a row that have one clip rectangle make one mesh.
		if len(draws) != 0 && last_clip == clip {
			draw := &draws[len(draws) - 1]
			base := u32(first_vertex) - draw.first_vertex
			for i := first_index * size_of(u32); i < len(indices); i += size_of(u32) {
				index := (^u32)(&indices[i])
				intrinsics.unaligned_store(index, intrinsics.unaligned_load(index) + base)
			}
			draw.index_count += u32(index_count)
			continue
		}
		append(
			&draws,
			Mesh_Mesh_Draw {
				clip = {x0, y0, x1, y1},
				texture_id = texture_id,
				first_vertex = u32(first_vertex),
				first_index = u32(first_index),
				index_count = u32(index_count),
			},
		)
		last_clip = clip
	}
	frame := Mesh_Prepared_Frame {
		vertices    = vertices,
		indices     = indices,
		screen_size = {width / pixels_per_point, height / pixels_per_point},
		draws       = draws,
	}
	if len(draws) == 0 {
		mesh_prepared_frame_destroy(&frame)
		return {}, false
	}
	return frame, true
}

// Appends the vertices of one shape (`MESH_VERTEX_STRIDE` bytes each, positions
// in points) and its indices, which count from the shape's first vertex, with
// curves and feathered edges as fine as `pixels_per_point` asks for.
@(private = "file")
mesh_tessellate :: proc(shape: ^Shape, pixels_per_point: f32, vertices, indices: ^[dynamic]u8) {
	out := Mesh_Out {
		vertices         = vertices,
		indices          = indices,
		first_vertex     = len(vertices) / MESH_VERTEX_STRIDE,
		pixels_per_point = pixels_per_point,
		feathering       = 1.0 / pixels_per_point,
	}
	switch &value in shape {
	case Shape_Noop:
	case Shape_Rect:
		mesh_tessellate_rect(&out, value)
	case Shape_Circle:
		mesh_tessellate_circle(&out, value)
	case Shape_Line_Segment:
		mesh_tessellate_line_segment(&out, value.points, value.stroke)
	case Shape_Path:
		if len(value.points) < 2 {
			return
		}
		if value.closed {
			path := mesh_path_line_loop(value.points[:])
			mesh_stroke_and_fill(&out, path, true, value.stroke, .Middle, value.fill)
		} else {
			path := mesh_path_open(value.points[:])
			mesh_stroke_and_fill(&out, path, false, value.stroke, .Middle, COLOR32_TRANSPARENT)
		}
	case Shape_Text:
		atlas := [2]f32{microui.DEFAULT_ATLAS_WIDTH, microui.DEFAULT_ATLAS_HEIGHT}
		for glyph in value.glyphs {
			uv := Rect {
				[2]f32{f32(glyph.src.x), f32(glyph.src.y)} / atlas,
				[2]f32{f32(glyph.src.x + glyph.src.w), f32(glyph.src.y + glyph.src.h)} / atlas,
			}
			rect := glyph.rect
			first := mesh_vertex_count(&out)
			mesh_add_vertex(&out, {rect.min, uv.min, value.color})
			mesh_add_vertex(&out, {{rect.max.x, rect.min.y}, {uv.max.x, uv.min.y}, value.color})
			mesh_add_vertex(&out, {{rect.min.x, rect.max.y}, {uv.min.x, uv.max.y}, value.color})
			mesh_add_vertex(&out, {rect.max, uv.max, value.color})
			mesh_add_triangle(&out, first + 0, first + 1, first + 2)
			mesh_add_triangle(&out, first + 2, first + 1, first + 3)
		}
	}
}

// One vertex of a mesh, as the overlays' pipelines read it.
@(private = "file")
Mesh_Vertex :: struct {
	pos:   [2]f32, // in points
	uv:    [2]f32,
	color: Color32,
}
#assert(size_of(Mesh_Vertex) == MESH_VERTEX_STRIDE)

// The tessellation of one shape: where it goes, and how fine it is.
@(private = "file")
Mesh_Out :: struct {
	vertices:         ^[dynamic]u8, // Borrowed.
	indices:          ^[dynamic]u8, // Borrowed.
	// The shape's first vertex, which its indices count from.
	first_vertex:     int,
	pixels_per_point: f32,
	// How wide an edge's fade into transparency is, in points: a pixel, or
	// more for a blurred rectangle.
	feathering:       f32,
}

// A corner of an outline: `normal` points out of it, and is as long as moves
// the outline's edges by one point.
@(private = "file")
Mesh_Path_Point :: struct {
	pos:    [2]f32,
	normal: [2]f32,
}

@(private = "file", require_results)
mesh_vertex_count :: proc(out: ^Mesh_Out) -> int {
	return len(out.vertices) / MESH_VERTEX_STRIDE - out.first_vertex
}

@(private = "file")
mesh_add_vertex :: proc(out: ^Mesh_Out, vertex: Mesh_Vertex) {
	bytes := transmute([MESH_VERTEX_STRIDE]u8)vertex
	append(out.vertices, ..bytes[:])
}

// Adds a vertex of `color` alone: it samples the middle of the atlas's white
// cell.
@(private = "file")
mesh_add_colored_vertex :: proc(out: ^Mesh_Out, pos: [2]f32, color: Color32) {
	white := microui.default_atlas[microui.DEFAULT_ATLAS_WHITE]
	uv := [2]f32 {
		(f32(white.x) + 0.5 * f32(white.w)) / microui.DEFAULT_ATLAS_WIDTH,
		(f32(white.y) + 0.5 * f32(white.h)) / microui.DEFAULT_ATLAS_HEIGHT,
	}
	mesh_add_vertex(out, {pos, uv, color})
}

@(private = "file")
mesh_add_triangle :: proc(out: ^Mesh_Out, a, b, c_: int) {
	bytes := transmute([3 * size_of(u32)]u8)[3]u32{u32(a), u32(b), u32(c_)}
	append(out.indices, ..bytes[:])
}

// The unit normal of the line from `a` to `b`; zero when they are one point.
@(private = "file", require_results)
mesh_normal :: proc(a, b: [2]f32) -> [2]f32 {
	return mesh_rot90(mesh_normalized(b - a))
}

@(private = "file", require_results)
mesh_normalized :: proc(v: [2]f32) -> [2]f32 {
	length := math.hypot(v.x, v.y)
	return v if length <= 0.0 else v / length
}

// `v` turned by a quarter, counterclockwise as the screen shows it.
@(private = "file", require_results)
mesh_rot90 :: proc(v: [2]f32) -> [2]f32 {
	return {v.y, -v.x}
}

// How many segments a circle of `radius` points has: a multiple of 4.
@(private = "file", require_results)
mesh_circle_segments :: proc(radius: f32) -> int {
	// These cutoffs are based on a high-dpi display.
	switch {
	case radius <= 2.0:
		return 8
	case radius <= 5.0:
		return 16
	case radius < 18.0:
		return 32
	case radius < 50.0:
		return 64
	}
	return 128
}

// The direction of the end of segment `i` of `segments`, clockwise from the
// right.
@(private = "file", require_results)
mesh_circle_point :: proc(i, segments: int) -> [2]f32 {
	angle := f32(i) * math.TAU / f32(segments)
	return {math.cos(angle), math.sin(angle)}
}

// The outline of a circle, in temp memory.
@(private = "file", require_results)
mesh_path_circle :: proc(center: [2]f32, radius: f32) -> []Mesh_Path_Point {
	segments := mesh_circle_segments(radius)
	path := make([]Mesh_Path_Point, segments + 1, context.temp_allocator)
	for &point, i in path {
		n := mesh_circle_point(i, segments)
		point = {center + radius * n, n}
	}
	return path
}

// An open line through `points`, which are at least 2, in temp memory.
@(private = "file", require_results)
mesh_path_open :: proc(points: [][2]f32) -> []Mesh_Path_Point {
	n := len(points)
	path := make([dynamic]Mesh_Path_Point, 0, n, context.temp_allocator)
	append(&path, Mesh_Path_Point{points[0], mesh_normal(points[0], points[1])})
	n0 := mesh_normal(points[0], points[1])
	for i in 1 ..< n - 1 {
		n1 := mesh_normal(points[i], points[i + 1])

		// Handle duplicated points (but not triplicated).
		if n0 == {} {
			n0 = n1
		} else if n1 == {} {
			n1 = n0
		}

		normal := (n0 + n1) * 0.5
		length_sq := linalg.length2(normal)
		if length_sq < 0.5 {
			// Sharper than a right angle: cut off the sharp corner.
			center_normal := mesh_normalized(normal)
			n0c := (n0 + center_normal) * 0.5
			n1c := (n1 + center_normal) * 0.5
			append(&path, Mesh_Path_Point{points[i], n0c / linalg.length2(n0c)})
			append(&path, Mesh_Path_Point{points[i], n1c / linalg.length2(n1c)})
		} else {
			// A miter join.
			append(&path, Mesh_Path_Point{points[i], normal / length_sq})
		}

		n0 = n1
	}
	append(&path, Mesh_Path_Point{points[n - 1], mesh_normal(points[n - 2], points[n - 1])})
	return path[:]
}

// The outline of the polygon of `points`, which are at least 2, in temp
// memory.
@(private = "file", require_results)
mesh_path_line_loop :: proc(points: [][2]f32) -> []Mesh_Path_Point {
	n := len(points)
	path := make([]Mesh_Path_Point, n, context.temp_allocator)
	n0 := mesh_normal(points[n - 1], points[0])
	for i in 0 ..< n {
		n1 := mesh_normal(points[i], points[(i + 1) % n])

		// Handle duplicated points (but not triplicated).
		if n0 == {} {
			n0 = n1
		} else if n1 == {} {
			n1 = n0
		}

		// A miter join: cutting off a filled shape's corner would make its
		// inner points cross each other.
		normal := (n0 + n1) * 0.5
		path[i] = {points[i], normal / linalg.length2(normal)}

		n0 = n1
	}
	return path
}

// The corners of a rectangle, rounded by `corner_radius`, clockwise, in temp
// memory.
@(private = "file", require_results)
mesh_rounded_rectangle :: proc(rect: Rect, corner_radius: f32) -> [][2]f32 {
	min_, max_ := rect.min, rect.max
	// The corners fit in the rectangle.
	cr := support.max_num(
		support.min_num(corner_radius, 0.5 * support.min_num(rect_width(rect), rect_height(rect))),
		0.0,
	)
	points := make([dynamic][2]f32, context.temp_allocator)
	if cr == 0.0 {
		append(&points, min_, [2]f32{max_.x, min_.y}, max_, [2]f32{min_.x, max_.y})
		return points[:]
	}
	quadrant :: proc(points: ^[dynamic][2]f32, center: [2]f32, radius: f32, index: int) {
		segments := mesh_circle_segments(radius)
		first := index * segments / 4
		for i in first ..= first + segments / 4 {
			append(points, center + radius * mesh_circle_point(i, segments))
		}
	}
	// A side that is all rounding has one vertex where its corners meet: two
	// would lead to visual artifacts.
	eps := math.F32_EPSILON * support.max_num(rect_width(rect), rect_height(rect))
	round_width := rect_width(rect) <= cr + cr + eps
	round_height := rect_height(rect) <= cr + cr + eps

	quadrant(&points, max_ - cr, cr, 0) // right bottom
	if round_width {
		pop(&points)
	}
	quadrant(&points, {min_.x + cr, max_.y - cr}, cr, 1) // left bottom
	if round_height {
		pop(&points)
	}
	quadrant(&points, min_ + cr, cr, 2) // left top
	if round_width {
		pop(&points)
	}
	quadrant(&points, {max_.x - cr, min_.y + cr}, cr, 3) // right top
	if round_height {
		pop(&points)
	}
	return points[:]
}

// Twice the area of an outline: positive when it goes clockwise.
@(private = "file", require_results)
mesh_cw_signed_area :: proc(path: []Mesh_Path_Point) -> f64 {
	if len(path) == 0 {
		return 0.0
	}
	previous := path[len(path) - 1].pos
	area: f64
	for p in path {
		area += f64(linalg.cross(previous, p.pos))
		previous = p.pos
	}
	return area
}

// Turns an outline that goes counterclockwise, whose normals point into it.
@(private = "file")
mesh_fix_winding :: proc(path: []Mesh_Path_Point) {
	if mesh_cw_signed_area(path) < 0.0 {
		slice.reverse(path)
		for &point in path {
			point.normal = -point.normal
		}
	}
}

// Fills a convex outline of `count` vertices, each `stride` after the one
// before.
@(private = "file")
mesh_triangulate :: proc(out: ^Mesh_Out, first, stride, count: int) {
	for i in 2 ..< count {
		mesh_add_triangle(out, first, first + stride * (i - 1), first + stride * i)
	}
}

// Fills a convex outline with an edge that fades out.
@(private = "file")
mesh_fill :: proc(out: ^Mesh_Out, path: []Mesh_Path_Point, fill: Color32) {
	n := len(path)
	if fill == COLOR32_TRANSPARENT || n < 3 {
		return
	}
	mesh_fix_winding(path)
	inner := mesh_vertex_count(out)
	outer := inner + 1
	i0 := n - 1
	for p1, i1 in path {
		dm := 0.5 * out.feathering * p1.normal
		mesh_add_colored_vertex(out, p1.pos - dm, fill)
		mesh_add_colored_vertex(out, p1.pos + dm, COLOR32_TRANSPARENT)
		mesh_add_triangle(out, inner + i1 * 2, inner + i0 * 2, outer + 2 * i0)
		mesh_add_triangle(out, outer + i0 * 2, outer + i1 * 2, inner + 2 * i1)
		i0 = i1
	}
	mesh_triangulate(out, inner, 2, n)
}

// Strokes `path`, and fills it with `fill` unless that is transparent. A
// closed path returns to its first point; an open one has no fill. Moves the
// points of `path`.
@(private = "file")
mesh_stroke_and_fill :: proc(
	out: ^Mesh_Out,
	path: []Mesh_Path_Point,
	closed: bool,
	stroke: Stroke,
	stroke_kind: Stroke_Kind,
	fill: Color32,
) {
	n := len(path)
	if n < 2 {
		return
	}
	if stroke_is_empty(stroke) {
		mesh_fill(out, path, fill)
		return
	}
	if fill != COLOR32_TRANSPARENT {
		mesh_fix_winding(path)
	}
	feathering := out.feathering
	idx := mesh_vertex_count(out)

	// Move the points so that the stroke is on the middle of the path.
	switch stroke_kind {
	case .Inside:
		for &point in path {
			point.pos -= 0.5 * stroke.width * point.normal
		}
	case .Middle:
	case .Outside:
		for &point in path {
			point.pos += 0.5 * stroke.width * point.normal
		}
	}

	// Joins the edges of two points in a row, `edges` vertices each.
	connect :: proc(out: ^Mesh_Out, idx, edges, i0, i1: int) {
		a, b := idx + edges * i0, idx + edges * i1
		for edge in 0 ..< edges - 1 {
			mesh_add_triangle(out, a + edge, a + edge + 1, b + edge)
			mesh_add_triangle(out, a + edge + 1, b + edge, b + edge + 1)
		}
	}

	// A bit less than a pixel, as rounding to pixels has rounding errors, and a
	// thin line has no caps.
	if stroke.width <= 0.9 * feathering {
		// A stroke thinner than a pixel would alias: paint a ridge two pixels
		// wide, and lessen its opacity instead of its width.
		if fill != COLOR32_TRANSPARENT {
			// Keep the filled area as it would be without the wider line.
			for &point in path {
				point.pos += 0.5 * (feathering - stroke.width) * point.normal
			}
		}
		middle := color32_gamma_multiply(stroke.color, stroke.width / feathering)
		i0 := n - 1
		for p1, i1 in path {
			mesh_add_colored_vertex(out, p1.pos + p1.normal * feathering, COLOR32_TRANSPARENT)
			mesh_add_colored_vertex(out, p1.pos, middle)
			mesh_add_colored_vertex(out, p1.pos - p1.normal * feathering, fill)
			if closed || i1 > 0 {
				connect(out, idx, 3, i0, i1)
			}
			i0 = i1
		}
		if fill != COLOR32_TRANSPARENT {
			mesh_triangulate(out, idx + 2, 3, n)
		}
		return
	}

	// A line of four edges: two of its color, and one outside of each that
	// fades out, or into the fill.
	inner_rad := 0.5 * (stroke.width - feathering)
	outer_rad := 0.5 * (stroke.width + feathering)
	i0 := n - 1
	for p1, i1 in path {
		// Fade the ends of an open line out by extruding their outer edges.
		extrude: [2]f32
		if !closed && i1 == 0 {
			extrude = mesh_rot90(p1.normal) * feathering
		} else if !closed && i1 == n - 1 {
			extrude = -mesh_rot90(p1.normal) * feathering
		}
		mesh_add_colored_vertex(out, p1.pos + p1.normal * outer_rad + extrude, COLOR32_TRANSPARENT)
		mesh_add_colored_vertex(out, p1.pos + p1.normal * inner_rad, stroke.color)
		mesh_add_colored_vertex(out, p1.pos - p1.normal * inner_rad, stroke.color)
		mesh_add_colored_vertex(out, p1.pos - p1.normal * outer_rad + extrude, fill if closed else COLOR32_TRANSPARENT)
		if closed || i1 > 0 {
			connect(out, idx, 4, i0, i1)
		}
		if !closed && (i1 == 0 || i1 == n - 1) {
			// The end's cap.
			mesh_add_triangle(out, idx + 4 * i1 + 0, idx + 4 * i1 + 1, idx + 4 * i1 + 2)
			mesh_add_triangle(out, idx + 4 * i1 + 0, idx + 4 * i1 + 2, idx + 4 * i1 + 3)
		}
		i0 = i1
	}
	if fill != COLOR32_TRANSPARENT {
		mesh_triangulate(out, idx + 3, 4, n)
	}
}

// Whether a stroke shows nothing.
@(private = "file", require_results)
stroke_is_empty :: proc(stroke: Stroke) -> bool {
	return stroke.width <= 0.0 || stroke.color == COLOR32_TRANSPARENT
}

@(private = "file", require_results)
round_to_pixels :: proc(points, pixels_per_point: f32) -> f32 {
	return math.round(points * pixels_per_point) / pixels_per_point
}

@(private = "file", require_results)
round_to_pixel_center :: proc(points, pixels_per_point: f32) -> f32 {
	return (math.round(points * pixels_per_point - 0.5) + 0.5) / pixels_per_point
}

@(private = "file", require_results)
rect_round_to_pixels :: proc(rect: Rect, pixels_per_point: f32) -> Rect {
	rounded := rect
	for i in 0 ..< 2 {
		rounded.min[i] = round_to_pixels(rect.min[i], pixels_per_point)
		rounded.max[i] = round_to_pixels(rect.max[i], pixels_per_point)
	}
	return rounded
}

// Whether a stroke `width` points wide is crisp around the center of a pixel:
// it is an odd number of pixels wide, or almost, or less than one.
@(private = "file", require_results)
stroke_centers_on_pixel :: proc(width, pixels_per_point: f32) -> bool {
	half := pixels_per_point * width * 0.5 + 0.25
	return width <= 1.0 / pixels_per_point || half - math.trunc(half) > 0.5
}

@(private = "file")
mesh_tessellate_circle :: proc(out: ^Mesh_Out, circle: Shape_Circle) {
	if circle.radius <= 0.0 {
		return
	}
	path := mesh_path_circle(circle.center, circle.radius)
	mesh_stroke_and_fill(out, path, true, circle.stroke, .Outside, circle.fill)
}

@(private = "file")
mesh_tessellate_line_segment :: proc(out: ^Mesh_Out, points: [2][2]f32, stroke: Stroke) {
	if stroke_is_empty(stroke) {
		return
	}
	a, b := points[0], points[1]
	ppp := out.pixels_per_point
	// A line along an axis is crisp when it is aligned to the pixels.
	for axis in 0 ..< 2 {
		along := 1 - axis
		if a[axis] != b[axis] {
			continue
		}
		across :=
			round_to_pixel_center(a[axis], ppp) if stroke_centers_on_pixel(stroke.width, ppp) else round_to_pixels(a[axis], ppp)
		a[axis], b[axis] = across, across
		// The ends' caps are a pixel wide: shrink the line by half a pixel in
		// total before rounding its ends to the centers of pixels.
		quarter_pixel := 0.25 * out.feathering
		if !(a[along] < b[along]) {
			quarter_pixel = -quarter_pixel
		}
		a[along] = round_to_pixel_center(a[along] + quarter_pixel, ppp)
		b[along] = round_to_pixel_center(b[along] - quarter_pixel, ppp)
	}
	line := [2][2]f32{a, b}
	mesh_stroke_and_fill(out, mesh_path_open(line[:]), false, stroke, .Middle, COLOR32_TRANSPARENT)
}

@(private = "file")
mesh_tessellate_rect :: proc(out: ^Mesh_Out, shape: Shape_Rect) {
	rect, corner_radius, fill, stroke := shape.rect, shape.corner_radius, shape.fill, shape.stroke
	ppp := out.pixels_per_point

	// An infinite rectangle is a common one.
	for i in 0 ..< 2 {
		rect.min[i] = support.max_num(rect.min[i], -1e7)
		rect.max[i] = support.min_num(rect.max[i], 1e7)
	}

	// How far the stroke goes out of the rectangle.
	outside: f32
	switch shape.stroke_kind {
	case .Inside:
	case .Middle:
		outside = stroke.width * 0.5
	case .Outside:
		outside = stroke.width
	}
	if !stroke_is_empty(stroke) {
		with_stroke := rect_expand(rect, outside)
		if support.min_num(rect_width(with_stroke), rect_height(with_stroke)) <=
		   2.0 * stroke.width + 0.5 * out.feathering {
			// The stroke covers the fill: fill with its color instead.
			rect = with_stroke
			fill = stroke.color
			stroke = {}
			outside = 0.0
		}
	}

	if stroke_is_empty(stroke) {
		// A thin rectangle looks good as a line.
		center := rect_center(rect)
		if width := rect_width(rect); width <= 2.0 * out.feathering {
			mesh_tessellate_line_segment(out, {{center.x, rect.min.y}, {center.x, rect.max.y}}, Stroke{width, fill})
			return
		}
		if height := rect_height(rect); height <= 2.0 * out.feathering {
			mesh_tessellate_line_segment(out, {{rect.min.x, center.y}, {rect.max.x, center.y}}, Stroke{height, fill})
			return
		}
	}

	// Round to pixels before applying the stroke's kind.
	if shape.stroke_kind == .Middle && stroke.width > 0.0 && stroke_centers_on_pixel(stroke.width, ppp) {
		for i in 0 ..< 2 {
			rect.min[i] = round_to_pixel_center(rect.min[i], ppp)
			rect.max[i] = round_to_pixel_center(rect.max[i], ppp)
		}
	} else {
		rect = rect_round_to_pixels(rect, ppp)
	}

	old_feathering := out.feathering
	defer out.feathering = old_feathering
	if out.feathering < shape.blur_width {
		// The blur is a wider feathering, which can't be larger than the
		// smallest side.
		side := support.min_num(rect_width(rect), rect_height(rect))
		blur_width := support.max_num(support.min_num(shape.blur_width, side - 0.1 - 2.0 * stroke.width), 0.0)
		corner_radius += 0.5 * blur_width
		out.feathering = support.max_num(out.feathering, blur_width)
	}

	// From here `rect` is the outer border, whose radius says how fine the
	// corners are.
	if corner_radius != 0.0 {
		// A small radius is incompatible with a wide stroke: the small bend
		// would be extruded inwards and cross itself.
		corner_radius = support.max_num(corner_radius + outside + 0.4, stroke.width + 0.1)
	}
	rect = rect_expand(rect, outside)

	path := mesh_path_line_loop(mesh_rounded_rectangle(rect, corner_radius))
	mesh_stroke_and_fill(out, path, true, stroke, .Inside, fill)
}
