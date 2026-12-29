#+test
#+private file
package mln_examples_desktop

import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import "vendor:microui"

EPAINT_MESHES :: #load("testdata/epaint_meshes/epaint_meshes.txt", string)

FILL :: Color32{40, 50, 60, 200}

// `Mesh_Prepared_Frame`'s vertex.
Vertex :: struct {
	pos:   [2]f32,
	uv:    [2]f32,
	color: Color32,
}
#assert(size_of(Vertex) == MESH_VERTEX_STRIDE)

// In temp memory.
prepare :: proc(
	shapes: []Clipped_Shape,
	size: [2]u32,
	pixels_per_point: f32,
	has_texture := true,
) -> (
	frame: Mesh_Prepared_Frame,
	ok: bool,
) {
	return mesh_prepare_frame(shapes, size, pixels_per_point, has_texture, context.temp_allocator)
}

vertices_of :: proc(frame: ^Mesh_Prepared_Frame) -> []Vertex {
	vertices := make([]Vertex, len(frame.vertices) / size_of(Vertex), context.temp_allocator)
	runtime.mem_copy_non_overlapping(raw_data(vertices), raw_data(frame.vertices), len(frame.vertices))
	return vertices
}

indices_of :: proc(frame: ^Mesh_Prepared_Frame) -> []u32 {
	indices := make([]u32, len(frame.indices) / size_of(u32), context.temp_allocator)
	runtime.mem_copy_non_overlapping(raw_data(indices), raw_data(frame.indices), len(frame.indices))
	return indices
}

rect_shape :: proc(min_, max_: [2]f32) -> Shape {
	return Shape_Rect{rect = {min_, max_}, fill = FILL}
}

next_f32 :: proc(fields: ^string) -> f32 {
	field, _ := strings.split_iterator(fields, " ")
	value, ok := support.parse_f32(field)
	assert(ok, field)
	return value
}

next_color :: proc(fields: ^string) -> Color32 {
	field, _ := strings.split_iterator(fields, " ")
	value, ok := strconv.parse_u64_of_base(field, 16)
	assert(ok && len(field) == 8, field)
	return {u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)}
}

// The shape of a golden's first line, with its points in temp memory.
golden_shape :: proc(line: string) -> (pixels_per_point: f32, shape: Shape) {
	fields := line
	pixels_per_point = next_f32(&fields)
	kind, _ := strings.split_iterator(&fields, " ")
	switch kind {
	case "rect":
		value: Shape_Rect
		value.rect.min = {next_f32(&fields), next_f32(&fields)}
		value.rect.max = {next_f32(&fields), next_f32(&fields)}
		value.corner_radius = next_f32(&fields)
		value.fill = next_color(&fields)
		value.stroke = {next_f32(&fields), next_color(&fields)}
		value.stroke_kind = Stroke_Kind(support.saturating_cast(int, next_f32(&fields)))
		value.blur_width = next_f32(&fields)
		shape = value
	case "circle":
		value: Shape_Circle
		value.center = {next_f32(&fields), next_f32(&fields)}
		value.radius = next_f32(&fields)
		value.fill = next_color(&fields)
		value.stroke = {next_f32(&fields), next_color(&fields)}
		shape = value
	case "line":
		value: Shape_Line_Segment
		value.points[0] = {next_f32(&fields), next_f32(&fields)}
		value.points[1] = {next_f32(&fields), next_f32(&fields)}
		value.stroke = {next_f32(&fields), next_color(&fields)}
		shape = value
	case "path":
		value: Shape_Path
		value.closed = next_f32(&fields) != 0.0
		value.fill = next_color(&fields)
		value.stroke = {next_f32(&fields), next_color(&fields)}
		value.points = make([dynamic][2]f32, context.temp_allocator)
		for fields != "" {
			append(&value.points, [2]f32{next_f32(&fields), next_f32(&fields)})
		}
		shape = value
	case:
		assert(false, line)
	}
	return pixels_per_point, shape
}

@(test)
port__overlay__meshes_are_epaints :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden := EPAINT_MESHES
	cases := 0
	for line in strings.split_lines_iterator(&golden) {
		defer cases += 1
		vertices_line, _ := strings.split_lines_iterator(&golden)
		indices_line, _ := strings.split_lines_iterator(&golden)
		pixels_per_point, shape := golden_shape(line)
		clip := microui.Rect{-1000, -1000, 10000, 10000}
		frame, ok := prepare({{clip_rect = clip, shape = shape}}, {8192, 8192}, pixels_per_point)
		if !ok {
			testing.expect(t, vertices_line == "" && indices_line == "", line)
			continue
		}
		indices := indices_of(&frame)
		count := 0
		for field in strings.split_iterator(&indices_line, " ") {
			index, _ := strconv.parse_int(field, 10)
			if count < len(indices) && int(indices[count]) != index {
				testing.expectf(t, false, "%s: index %d is %d, not %d", line, count, indices[count], index)
				break
			}
			count += 1
		}
		testing.expectf(t, count == len(indices), "%s: %d indices, not %d", line, len(indices), count)
		vertices := vertices_of(&frame)
		count = 0
		for vertices_line != "" {
			pos := [2]f32{next_f32(&vertices_line), next_f32(&vertices_line)}
			color := next_color(&vertices_line)
			if count < len(vertices) {
				vertex := vertices[count]
				if !testkit.abs_diff_eq(vertex.pos, pos, epsilon = 2e-5 * max(1.0, abs(pos.x), abs(pos.y))) ||
				   vertex.color != color {
					testing.expectf(t, false, "%s: vertex %d is %v, not at %v in %v", line, count, vertex, pos, color)
					break
				}
			}
			count += 1
		}
		testing.expectf(t, count == len(vertices), "%s: %d vertices, not %d", line, len(vertices), count)
	}
	testing.expect_value(t, cases, 82)
}

// Whether `uv` is in the middle of a texel that is all ink, with the ones
// around it.
samples_white :: proc(uv: [2]f32) -> bool {
	at := uv * {microui.DEFAULT_ATLAS_WIDTH, microui.DEFAULT_ATLAS_HEIGHT}
	for corner in ([][2]f32{{-0.5, -0.5}, {0.49, -0.5}, {-0.5, 0.49}, {0.49, 0.49}}) {
		texel := [2]int{support.saturating_cast(int, at.x + corner.x), support.saturating_cast(int, at.y + corner.y)}
		if microui.default_atlas_alpha[texel.y * microui.DEFAULT_ATLAS_WIDTH + texel.x] != 255 {
			return false
		}
	}
	return true
}

@(test)
port__overlay__shapes_sample_the_atlas_where_it_is_all_ink :: proc(t: ^testing.T) {
	testkit.begin(t)
	shapes := []Clipped_Shape{{clip_rect = {0, 0, 100, 100}, shape = rect_shape({10.0, 10.0}, {20.0, 20.0})}}
	frame, drawn := prepare(shapes, {200, 200}, 2.0)
	testing.expect(t, drawn)
	for vertex in vertices_of(&frame) {
		testing.expect(t, samples_white(vertex.uv))
	}
}

@(test)
port__overlay__a_glyph_is_a_quad_of_its_cell :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyphs := make([dynamic]Glyph, context.temp_allocator)
	append(&glyphs, Glyph{rect = {{1.0, 2.0}, {5.0, 9.0}}, src = {16, 32, 8, 16}})
	shapes := []Clipped_Shape{{clip_rect = {0, 0, 100, 100}, shape = Shape_Text{glyphs = glyphs, color = FILL}}}
	frame, drawn := prepare(shapes, {200, 200}, 2.0)
	testing.expect(t, drawn)
	W :: f32(microui.DEFAULT_ATLAS_WIDTH)
	H :: f32(microui.DEFAULT_ATLAS_HEIGHT)
	expected := [4]Vertex {
		{{1.0, 2.0}, {16.0 / W, 32.0 / H}, FILL},
		{{5.0, 2.0}, {24.0 / W, 32.0 / H}, FILL},
		{{1.0, 9.0}, {16.0 / W, 48.0 / H}, FILL},
		{{5.0, 9.0}, {24.0 / W, 48.0 / H}, FILL},
	}
	vertices := vertices_of(&frame)
	if testing.expect_value(t, len(vertices), 4) {
		for vertex, i in vertices {
			testing.expect_value(t, vertex, expected[i])
		}
	}
	indices := indices_of(&frame)
	if testing.expect_value(t, len(indices), 6) {
		testing.expect_value(t, ([^][6]u32)(raw_data(indices))[0], [6]u32{0, 1, 2, 2, 1, 3})
	}
}

@(test)
port__overlay__shapes_with_one_clip_are_one_draw_in_pixels_of_the_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	shape := rect_shape({10.0, 10.0}, {20.0, 20.0})
	shapes := []Clipped_Shape {
		{clip_rect = {5, 6, 20, 21}, shape = shape},
		{clip_rect = {5, 6, 20, 21}, shape = Shape_Noop{}},
		// Outside of the target, and empty.
		{clip_rect = {200, 0, 20, 20}, shape = shape},
		{clip_rect = {5, 5, 0, 20}, shape = shape},
		{clip_rect = {5, 6, 20, 21}, shape = shape},
		// Partly outside.
		{clip_rect = {-5, -5, 1000, 1000}, shape = shape},
		{clip_rect = {5, 6, 20, 21}, shape = shape},
	}
	frame, ok := prepare(shapes, {150, 120}, 1.5)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, frame.screen_size, [2]f32{100.0, 80.0})
	if !testing.expect_value(t, len(frame.draws), 3) {
		return
	}
	// The mesh of `shape`: 4 corners inside and 4 outside of its edge, with 2
	// triangles a side and 2 of the fill.
	expected := [3]Mesh_Mesh_Draw {
		{clip = {8, 9, 38, 41}, first_vertex = 0, first_index = 0, index_count = 60},
		{clip = {0, 0, 150, 120}, first_vertex = 16, first_index = 60, index_count = 30},
		{clip = {8, 9, 38, 41}, first_vertex = 24, first_index = 90, index_count = 30},
	}
	for draw, i in frame.draws {
		testing.expect_value(t, draw, expected[i])
	}
	// The indices of the second shape of a draw go on from the first's.
	indices := indices_of(&frame)
	testing.expect_value(t, len(frame.vertices), 32 * MESH_VERTEX_STRIDE)
	if testing.expect_value(t, len(indices), 120) {
		for i in 0 ..< 30 {
			testing.expect_value(t, indices[30 + i], indices[i] + 8)
			testing.expect_value(t, indices[60 + i], indices[i])
			testing.expect_value(t, indices[90 + i], indices[i])
		}
	}
	testing.expect(t, testkit.maybe(prepare(shapes[1:4], {150, 120}, 1.5)) == nil)
	testing.expect(t, testkit.maybe(prepare(shapes, {150, 120}, 1.5, false)) == nil)
}

@(test)
port__overlay__the_paint_sends_the_atlas_whole_until_it_is_taken :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint := paint_create()
	defer support.arc_release(paint)
	append(&paint.textures.free, Texture_Id(3))
	paint_resend_textures(paint)
	testing.expect_value(t, len(paint.textures.free), 0)
	if !testing.expect_value(t, len(paint.textures.set), 1) {
		return
	}
	entry := &paint.textures.set[0]
	testing.expect_value(t, entry.id, 0)
	testing.expect_value(t, entry.delta.pos, nil)
	size, pixels, ok := mesh_texture_pixels(&entry.delta, context.temp_allocator)
	testing.expect(t, ok)
	testing.expect_value(t, size, [2]u32{microui.DEFAULT_ATLAS_WIDTH, microui.DEFAULT_ATLAS_HEIGHT})
	if testing.expect_value(t, len(pixels), 4 * len(microui.default_atlas_alpha)) {
		for alpha, i in microui.default_atlas_alpha {
			for channel in 0 ..< 4 {
				if pixels[4 * i + channel] != alpha {
					testing.expectf(t, false, "texel %d differs", i)
					return
				}
			}
		}
	}
	empty := Image_Delta {
		size = {0, 4},
	}
	_, _, ok = mesh_texture_pixels(&empty, context.temp_allocator)
	testing.expect(t, !ok)
}

@(test)
port__overlay__a_painter_that_fails_is_not_made_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	Make :: struct {
		calls: int,
		err:   Maybe(string),
	}
	make_painter :: proc(make_: ^Make) -> (painter: int, err: Maybe(string)) {
		make_.calls += 1
		return 7, make_.err
	}
	make_: Make
	painter: Maybe(int)
	failed: bool
	for _ in 0 ..< 2 {
		made := init_painter(&painter, &failed, make_painter, &make_)
		if testing.expect(t, made != nil) {
			testing.expect_value(t, made^, 7)
		}
	}
	testing.expect_value(t, make_.calls, 1)

	make_ = {
		err = "no device",
	}
	painter = nil
	for _ in 0 ..< 2 {
		testing.expect(t, init_painter(&painter, &failed, make_painter, &make_) == nil)
	}
	testing.expect(t, failed)
	testing.expect_value(t, painter, nil)
	testing.expect_value(t, make_.calls, 1)
}
