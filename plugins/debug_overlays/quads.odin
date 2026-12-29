package mln_plugins_debug_overlays

// What an overlay draws: quads in logical pixels from the view's top-left
// corner, each of one color, and the meshes that draw them.

import "base:intrinsics"
import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:slice"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The most quads one mesh draws: as many as the engine's shared quad
// indexes reach.
@(private = "file")
QUADS_PER_MESH :: int(max(u16)) / 4

@(private = "file")
Vertex :: struct {
	pos:   [2]f32,
	// Premultiplied.
	color: [4]f32,
}
#assert(size_of(Vertex) == 24)
#assert(!intrinsics.type_struct_has_implicit_padding(Vertex))

// Quads to draw over the view, each as four corners: the first two at one
// end, the last two at the other.
@(private)
Quads :: struct {
	vertices: [dynamic]Vertex, // Owned.
}

// No quads, whose list grows in `allocator`. Free with `quads_destroy`.
@(private)
quads_default :: proc(allocator := context.allocator) -> Quads {
	return {vertices = make([dynamic]Vertex, allocator)}
}

@(private)
quads_destroy :: proc(quads: ^Quads) {
	delete(quads.vertices)
	quads^ = {}
}

@(private = "file")
quads_quad :: proc(quads: ^Quads, corners: [4][2]f32, color: mln_plugin.Color) {
	premultiplied := mln_plugin.color_to_premultiplied(color)
	for corner in corners {
		append(&quads.vertices, Vertex{pos = corner, color = premultiplied})
	}
}

// The box from `min` to `max`, filled.
@(private)
quads_rect :: proc(quads: ^Quads, min_, max_: [2]f32, color: mln_plugin.Color) {
	corners := [4][2]f32{min_, {max_.x, min_.y}, {min_.x, max_.y}, max_}
	quads_quad(quads, corners, color)
}

// A line `width` wide from `a` to `b`, which ends at them.
@(private)
quads_line :: proc(quads: ^Quads, a, b: [2]f32, width: f32, color: mln_plugin.Color) {
	d := b - a
	length := libc.hypotf(d.x, d.y)
	if length <= 0.0 || !support.is_finite(length) {
		return
	}
	n := [2]f32{-d.y, d.x} / length * width / 2.0
	corners := [4][2]f32{a + n, a - n, b + n, b - n}
	quads_quad(quads, corners, color)
}

// The edges of the box from `min` to `max`, a line `width` wide
// centered on each.
@(private)
quads_outline :: proc(quads: ^Quads, min_, max_: [2]f32, width: f32, color: mln_plugin.Color) {
	half := width / 2.0
	// The top and bottom lines cover the corners, which the sides meet.
	quads_rect(quads, min_ - half, {max_.x + half, min_.y + half}, color)
	quads_rect(quads, {min_.x - half, max_.y - half}, max_ + half, color)
	if max_.y - min_.y > width {
		quads_rect(quads, {min_.x - half, min_.y + half}, {min_.x + half, max_.y - half}, color)
		quads_rect(quads, {max_.x - half, min_.y + half}, {max_.x + half, max_.y - half}, color)
	}
}

// The circle about `center` of `radius`, a line `width` wide.
@(private)
quads_ring :: proc(quads: ^Quads, center: [2]f32, radius: f32, width: f32, color: mln_plugin.Color) {
	// Enough segments that none strays more than a tenth of a pixel from
	// the circle.
	half_angle := libc.acosf(support.clamp_nan(1.0 - 0.1 / support.max_num(radius, 0.1), -1.0, 1.0))
	segments := support.saturating_cast(u32, support.clamp_nan(support.ceil(f32(math.PI) / half_angle), 8.0, 256.0))
	inner, outer := support.max_num(radius - width / 2.0, 0.0), radius + width / 2.0
	at :: proc(center: [2]f32, segments, i: u32, r: f32) -> [2]f32 {
		sin, cos := support.sin_cos(f32(i) * f32(math.TAU) / f32(segments))
		return {center.x + cos * r, center.y + sin * r}
	}
	for i in 0 ..< segments {
		corners := [4][2]f32 {
			at(center, segments, i, outer),
			at(center, segments, i, inner),
			at(center, segments, i + 1, outer),
			at(center, segments, i + 1, inner),
		}
		quads_quad(quads, corners, color)
	}
}

// The projection variant and the quads an overlay drew last.
@(private = "file")
Quad_Meshes_Drawn :: struct {
	variant: mln_plugin.Projection_Variant,
	quads:   Quads, // Owned.
}

// The meshes of the quads an overlay drew last, which it draws again while
// its quads and the layer's projection variant stay the same.
@(private)
Quad_Meshes :: struct {
	program:   ^mln_plugin.Program, // Strong.
	drawn:     Maybe(Quad_Meshes_Drawn), // Owned.
	meshes:    [dynamic]^mln_plugin.Mesh, // Owned.
	// The allocator of `drawn`'s copy of the quads and of `meshes`.
	allocator: runtime.Allocator,
}

@(private)
quad_meshes_destroy :: proc(meshes: ^Quad_Meshes) {
	mln_plugin.program_destroy(meshes.program)
	if drawn, ok := &meshes.drawn.?; ok {
		quads_destroy(&drawn.quads)
	}
	mesh_list_destroy(&meshes.meshes)
	meshes^ = {}
}

// Destroys the meshes and frees the list, which is empty afterward.
@(private = "file")
mesh_list_destroy :: proc(meshes: ^[dynamic]^mln_plugin.Mesh) {
	for mesh in meshes {
		mln_plugin.mesh_destroy(mesh)
	}
	delete(meshes^)
	meshes^ = {}
}

// Draws `quads` over the frame, with meshes of `variant`.
@(private)
quad_meshes_draw :: proc(
	meshes: ^Quad_Meshes,
	res: ^mln_plugin.Resources,
	draws: ^mln_plugin.Draws,
	variant: mln_plugin.Projection_Variant,
	quads: ^Quads,
) -> (
	err: mln_plugin.Error,
) {
	drawn, has_drawn := &meshes.drawn.?
	if !has_drawn || drawn.variant != variant || !slice.equal(drawn.quads.vertices[:], quads.vertices[:]) {
		if has_drawn {
			quads_destroy(&drawn.quads)
		}
		meshes.drawn = nil
		built := make([dynamic]^mln_plugin.Mesh, meshes.allocator)
		defer if err != nil {
			mesh_list_destroy(&built)
		}
		rest := quads.vertices[:]
		for len(rest) > 0 {
			count := min(len(rest), QUADS_PER_MESH * 4)
			append(&built, quad_meshes_mesh(meshes, res, variant, rest[:count]) or_return)
			rest = rest[count:]
		}
		mesh_list_destroy(&meshes.meshes)
		meshes.meshes = built
		meshes.drawn = Quad_Meshes_Drawn {
			variant = variant,
			quads = {vertices = slice.clone_to_dynamic(quads.vertices[:], meshes.allocator)},
		}
	}
	main := mln_plugin.draws_main(draws)
	draw := mln_plugin.Draw_Options {
		depth = mln_plugin.Depth_Mode_Layer{sub_layer = .L0},
	}
	for mesh in meshes.meshes {
		mln_plugin.draw_group_push(main, mesh, draw, nil) or_return
	}
	return nil
}

// Free the result with `mln_plugin.mesh_destroy`.
@(private = "file")
quad_meshes_mesh :: proc(
	meshes: ^Quad_Meshes,
	res: ^mln_plugin.Resources,
	variant: mln_plugin.Projection_Variant,
	vertices: []Vertex,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	stride := u32(size_of(Vertex))
	buffer := mln_plugin.resources_create_vertices(res, slice.to_bytes(vertices), len(vertices), stride) or_return
	defer mln_plugin.vertex_buffer_destroy(buffer)
	indexes := mln_plugin.resources_quad_indexes(res) or_return
	defer mln_plugin.index_buffer_destroy(indexes)
	attributes := [?]mln_plugin.Vertex_Attribute {
		{"pos", .Float2, u32(offset_of(Vertex, pos))},
		{"color", .Float4, u32(offset_of(Vertex, color))},
	}
	bindings := [?]mln_plugin.Vertex_Binding{{buffer = buffer, stride = stride, attributes = attributes[:]}}
	index_count := support.try_int_cast(u32, len(vertices) / 4 * 6) or_else max(u32)
	ranges := [?]mln_plugin.Draw_Range{mln_plugin.draw_range_indexes(index_count)}
	desc := mln_plugin.Mesh_Desc {
		program            = meshes.program,
		projection_variant = variant,
		color_mode         = .Alpha_Blended,
		cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
		draw_mode          = mln_plugin.Draw_Mode_Triangles{},
		vertex_bindings    = bindings[:],
		vertex_count       = len(vertices),
		indexes            = indexes,
		ranges             = ranges[:],
	}
	return mln_plugin.resources_create_mesh(res, &desc)
}
