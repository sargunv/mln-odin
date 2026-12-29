package mln_engine

import mln_gfx "mln:gfx"

// What a layer draws with: the other half of the layer contract (layer.odin).
//
// A layer makes its GPU objects through the `Resources` its hooks get and
// keeps their handles: `Vertex_Buffer`s of plain vertices in C's layout, which
// a mesh reads as the attributes of a layout (`Vertex_Binding`, a vertex type's
// `<V>_ATTRIBUTES`), `Index_Buffer`s and `Texture`s; `Objects_Mesh`es, which
// draw a program over them (`Mesh_Desc`), a `Draw_Range` in each draw call; and
// `Target`s, textures of the layer's own that its draws draw into ahead of the
// frame and that its other draws sample. Meshes share the buffers and textures
// they read. An object goes once its last handle drops and the GPU is done
// with it.
//
// Each frame, a layer pushes its draws into its `Draws`: into its main
// `Group`, which draws at its place in the layers' order and depth, and
// into the groups of its targets. A `Draw` of a mesh says where it is
// among the group's draws, whether it may draw in the opaque pass, how it
// tests depth (`Depth`) and whether it clips to its tile, and comes with
// the values of its program's blocks of each draw and, for a draw of a
// tile, the tile's projection (draw_projection.odin). The engine writes the
// blocks once for the group, uploads the meshes, and draws the group in
// the frame's passes.
//
// A layer sees its frame as a `Layer_Frame`: the map's, or a drape's. A
// layer that draws with the backend's own commands asks the frame to lend
// them (`draws_lend`), at a time in the frame (`Lend_At`), and gets them
// with the frame and where it draws the map (`Lent`). What it makes with
// them, the engine doesn't know of: the layer frees it once the GPU is done
// with it, through work it queues for after the GPU (`After_Gpu`).
//
// The objects and their handles belong to the renderer's thread.
//
// Inside the engine, the renderer's graphics state over its backend's `Gpu`
// (draw_context.odin) keeps the stores of what draws share, and the queue that
// releases it in order.

// Binds again in `mesh` the vertices of its bucket's paint values that
// `refresh` makes, where `changes` says feature state rewrote them: a
// layer's `prepare` hook (`Layer_Type`) calls it with the
// changes it took of its tile (`tile_map_take_changes`).
//
// `refresh` is called at most once; it returns
// false for no vertices, and this takes ownership of the binding it returns.
refresh_paint_attributes :: proc(
	mesh: ^Objects_Mesh,
	res: ^Resources,
	changes: Bucket_Changes,
	refresh: proc(res: ^Resources, data: $D) -> (paint: Vertex_Binding, ok: bool),
	data: D,
) {
	if changes.paint {
		if paint, ok := refresh(res, data); ok {
			objects_mesh_set_paint(mesh, res, &paint)
			vertex_binding_destroy(&paint)
		}
	}
}

// The attribute `pos`, a vertex's position: two 16-bit integers, in tile
// units for a vertex of a tile.
POS :: mln_gfx.Attribute {
	name     = "pos",
	format   = .Short2,
	variants = mln_gfx.Variants_All{},
}
