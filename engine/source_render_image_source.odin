package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// An image source draws one image, stretched over the quad of its
// coordinates, in the tiles that the quad covers: its render tiles, one in
// each world copy it draws in, which all show its one image tile.

// The mapping from the unit square onto the image's corners: the perspective
// terms of the projective warp and how far it is blended towards the
// bilinear one, as the "auto" warp blends them, after Heckbert,
// "Fundamentals of Texture Mapping and Image Warping" (1989), 2.2.3 and A.2.
@(private)
Image_Warp :: struct {
	perspective_x: f64,
	perspective_y: f64,
	blend:         f64,
}

@(private = "file")
IMAGE_WARP_DEFAULT :: Image_Warp {
	blend = 1.0,
}

// The cells across a side of the grid that draws a warp blended towards
// the bilinear one.
@(private = "file")
BLENDED_WARP_CELLS :: u32(16)

// The deepest zoom whose tiles a tile id can name: its columns and rows
// count to 2^32.
@(private = "file")
MAX_TILE_ZOOM :: u8(32)

@(private)
is_parallelogram :: proc(corners: ^[4][2]i16) -> bool {
	top_left, top_right := ([2]i32)(corners[0]), ([2]i32)(corners[1])
	bottom_right, bottom_left := ([2]i32)(corners[2]), ([2]i32)(corners[3])
	return top_left + bottom_right == top_right + bottom_left
}

// The corner of a concave quad of `corners` (top left, top right, bottom right,
// bottom left) that points into it, by its index; nil for a quad that isn't
// concave.
@(private)
concave_corner :: proc(corners: ^[4][2]i16) -> Maybe(int) {
	point :: proc(corners: ^[4][2]i16, i: int) -> [2]i64 {
		return ([2]i64)(corners[i % 4])
	}
	// Which way the outline turns at each corner: a concave quad turns
	// against the other three at one.
	turns: [4]i64
	for i in 0 ..< 4 {
		a, b, c_ := point(corners, i + 3), point(corners, i), point(corners, i + 1)
		cross := linalg.cross(b - a, c_ - b)
		turns[i] = i64(cross > 0) - i64(cross < 0)
	}
	for i in 0 ..< 4 {
		against := turns[i] != 0
		for j in 0 ..< 4 {
			against &&= j == i || turns[j] == -turns[i]
		}
		if against {
			return i
		}
	}
	return nil
}

@(private)
image_warp :: proc(corners: ^[4][2]i16) -> Image_Warp {
	PROJECTIVE_FORESHORTENING :: f64(4.0)
	BILINEAR_FORESHORTENING :: f64(512.0)
	// A parallelogram is warped affinely either way.
	if is_parallelogram(corners) {
		return IMAGE_WARP_DEFAULT
	}
	tl, tr := ([2]i32)(corners[0]), ([2]i32)(corners[1])
	br, bl := ([2]i32)(corners[2]), ([2]i32)(corners[3])
	sum := ([2]f64)(tl - tr + br - bl)
	right := ([2]f64)(tr - br)
	down := ([2]f64)(bl - br)
	determinant := linalg.cross(right, down)
	perspective_x := linalg.cross(sum, down) / determinant
	perspective_y := linalg.cross(right, sum) / determinant
	// The homogeneous denominator at the four corners, normalized to one at
	// the top left; its spread is the foreshortening, and it stays finite
	// and positive only while the quad is a perspective view of the image.
	denominators := [4]f64{1.0, 1.0 + perspective_x, 1.0 + perspective_x + perspective_y, 1.0 + perspective_y}
	// The first largest and smallest, which comparisons with a NaN keep.
	largest := denominators[0]
	smallest := denominators[0]
	for denominator in denominators[1:] {
		if largest < denominator {
			largest = denominator
		}
		if denominator < smallest {
			smallest = denominator
		}
	}
	foreshortening := largest / smallest
	blend_term :=
		(1.0 - PROJECTIVE_FORESHORTENING / foreshortening) /
		(1.0 - PROJECTIVE_FORESHORTENING / BILINEAR_FORESHORTENING)
	blend := blend_term if 0.0 < blend_term else 0.0
	if !support.is_finite(foreshortening) ||
	   foreshortening < 1.0 ||
	   foreshortening > BILINEAR_FORESHORTENING ||
	   blend >= 1.0 {
		return IMAGE_WARP_DEFAULT
	}
	return {perspective_x = perspective_x, perspective_y = perspective_y, blend = blend}
}

// Where the raster shader puts the unit square that a draw's vertices span
// (0 to `EXTENT` on both axes), in its tile's units: onto the quad of four
// corners, warped by an `Image_Warp`. The shader evaluates the warp per
// vertex and interpolates the texture coordinates projectively, so a
// projective warp draws exactly on two triangles.
Image_Quad :: struct {
	// The top left corner's x and y, and the top right's.
	coords_top:    [4]f32,
	// The bottom left corner's x and y, and the bottom right's.
	coords_bottom: [4]f32,
	// The warp's perspective terms and its blend towards the bilinear warp,
	// then padding.
	warp:          [4]f32,
}

// The quad of a tile itself, which draws the vertices where they are.
IMAGE_QUAD_TILE :: Image_Quad {
	coords_top    = {0.0, 0.0, f32(mln_style.EXTENT), 0.0},
	coords_bottom = {0.0, f32(mln_style.EXTENT), f32(mln_style.EXTENT), f32(mln_style.EXTENT)},
	warp          = {0.0, 0.0, 1.0, 0.0},
}

@(private, require_results)
image_quad_make :: proc(corners: ^[4][2]i16, warp: ^Image_Warp) -> Image_Quad {
	top_left, top_right := ([2]f32)(corners[0]), ([2]f32)(corners[1])
	bottom_right, bottom_left := ([2]f32)(corners[2]), ([2]f32)(corners[3])
	return {
		coords_top = {top_left[0], top_left[1], top_right[0], top_right[1]},
		coords_bottom = {bottom_left[0], bottom_left[1], bottom_right[0], bottom_right[1]},
		warp = {f32(warp.perspective_x), f32(warp.perspective_y), f32(warp.blend), 0.0},
	}
}

@(private = "file")
to_vertex_coordinate :: proc(value: f64) -> i16 {
	return support.saturating_cast(i16, mln_style.clamp_f64(support.round(value), f64(min(i16)), f64(max(i16))))
}

// The unit square as a grid of `cells` x `cells`, textured edge to edge,
// which the raster shader puts on the image's quad, each cell split along
// its diagonal from the top right, or from the top left if `from_top_left`.
// The mesh is memory from `allocator`, which `tile` owns.
@(private = "file")
build_image_mesh :: proc(tile: ^Image_Tile, cells: u32, from_top_left: bool, allocator := context.allocator) {
	rows := cells + 1
	extent := u32(mln_style.EXTENT)
	vertices := make([dynamic]Raster_Layout_Vertex, 0, int(rows * rows), allocator)
	for j in 0 ..< rows {
		for i in 0 ..< rows {
			x, y := u16(i * extent / cells), u16(j * extent / cells)
			append(&vertices, Raster_Layout_Vertex{{i16(x), i16(y)}, {x, y}})
		}
	}
	indices := make([dynamic]u16, 0, int(cells * cells * 6), allocator)
	for j in 0 ..< cells {
		for i in 0 ..< cells {
			top_left := u16(j * rows + i)
			top_right := top_left + 1
			bottom_left := top_left + u16(rows)
			bottom_right := bottom_left + 1
			if from_top_left {
				append(&indices, top_left, top_right, bottom_right)
				append(&indices, top_left, bottom_right, bottom_left)
			} else {
				append(&indices, top_left, top_right, bottom_left)
				append(&indices, top_right, bottom_left, bottom_right)
			}
		}
	}
	image_tile_set_mesh(tile, vertices, indices)
}

// A vertex of an image source's mesh: its position in tile units (`a1`,
// the attribute `pos`), and where it samples the image (`a2`,
// `texture_pos`), in the same units over the image.
Raster_Layout_Vertex :: struct {
	a1: [2]i16,
	a2: [2]u16,
}
#assert(size_of(Raster_Layout_Vertex) == 8)
#assert(offset_of(Raster_Layout_Vertex, a1) == 0)
#assert(offset_of(Raster_Layout_Vertex, a2) == 4)
#assert(!intrinsics.type_struct_has_implicit_padding(Raster_Layout_Vertex))

// The attributes of a `Raster_Layout_Vertex`, passed beside the type to
// `vertex_binding_of`.
@(rodata)
raster_layout_vertex_attributes := [?]Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Raster_Layout_Vertex, a1))},
	{name = "texture_pos", format = .Short2, offset = u32(offset_of(Raster_Layout_Vertex, a2))},
}

// An image source's mesh in the context's stores, which the raster layers
// that draw the source share: triangles over `Raster_Layout_Vertex`es. Free it
// with `image_mesh_destroy`.
Image_Mesh :: struct {
	vertices: Vertex_Buffer, // Owned.
	indexes:  Index_Buffer, // Owned.
	// The draw call that draws the triangles.
	range:    Draw_Range,
}

image_mesh_destroy :: proc(self: ^Image_Mesh) {
	vertex_buffer_destroy(&self.vertices)
	store_shared_destroy(&self.indexes)
	self^ = {}
}

// Where an image tile's mesh is.
@(private = "file")
Mesh :: union #no_nil {
	// It has none yet.
	Mesh_None,
	// Its vertices and indices, until their upload moves them.
	Mesh_Data,
	// In the context's stores.
	Image_Mesh,
}

@(private = "file")
Mesh_None :: struct {}

@(private = "file")
Mesh_Data :: struct {
	vertices: [dynamic]Raster_Layout_Vertex, // Owned.
	indices:  [dynamic]u16, // Owned.
}

@(private = "file")
mesh_destroy :: proc(self: ^Mesh) {
	switch &mesh in self {
	case Mesh_None:
	case Mesh_Data:
		delete(mesh.vertices)
		delete(mesh.indices)
	case Image_Mesh:
		image_mesh_destroy(&mesh)
	}
	self^ = Mesh_None{}
}

// What an image source shows in each of its tiles: its image (or shared GPU
// texture when driven by dynamic frames), and the mesh of the unit square
// that the image's quad puts in the tile. The raster layers that draw the
// source share them. Free it with `image_tile_destroy`.
Image_Tile :: struct {
	id:              Simple_Identity,
	static_image:    ^mln_style.Shared_Premultiplied_Image, // Strong; nil for none.
	dynamic_texture: Maybe(Texture), // Owned.
	mesh:            Mesh, // Owned.
	// Counts the changes of the mesh, after which the layers build their
	// draws of the image again.
	generation:      u64,
	// The box of the quad's corners, in the tile units of the source's
	// tiles' canonical tile: min x, min y, max x, max y.
	bounds:          [4]i32,
	// Where the mesh's vertices draw, in the same units.
	quad:            Image_Quad,
}

// The tile of a static `image`, which it shares, without a mesh. Takes
// ownership of `image`, a strong reference.
@(private = "file", require_results)
image_tile_make :: proc(image: ^mln_style.Shared_Premultiplied_Image) -> Image_Tile {
	return {id = simple_identity_make(), static_image = image, quad = IMAGE_QUAD_TILE}
}

// A dynamic tile whose standalone GPU texture is uploaded in place from
// `Render_Image_Source.frame`.
@(private = "file", require_results)
image_tile_make_dynamic :: proc() -> Image_Tile {
	return {id = simple_identity_make(), quad = IMAGE_QUAD_TILE}
}

image_tile_destroy :: proc(self: ^Image_Tile) {
	support.arc_release(self.static_image)
	if texture, ok := &self.dynamic_texture.?; ok {
		store_shared_destroy(texture)
	}
	mesh_destroy(&self.mesh)
	self^ = {}
}

// The shared GPU texture for a dynamic image source tile, once uploaded; nil
// before. Borrowed: valid while the tile is.
@(private, require_results)
image_tile_dynamic_texture :: proc(self: ^Image_Tile) -> ^Texture {
	texture, _ := &self.dynamic_texture.?
	return texture
}

// Whether this tile is backed by dynamic frames rather than static pixels.
@(private, require_results)
image_tile_is_dynamic :: proc(self: ^Image_Tile) -> bool {
	return self.static_image == nil
}

// What a layer's value of the tile is made from: its identity, with
// the number of times its mesh changed.
@(private, require_results)
image_tile_stamp :: proc(self: ^Image_Tile) -> Made_From {
	return {self.id, {self.generation, 0}}
}

// Whether the tile has a mesh.
@(private = "file", require_results)
image_tile_has_mesh :: proc(self: ^Image_Tile) -> bool {
	_, none := self.mesh.(Mesh_None)
	return !none
}

// Makes the mesh the triangles of `indices` over `vertices`. Takes ownership
// of both.
@(private = "file")
image_tile_set_mesh :: proc(self: ^Image_Tile, vertices: [dynamic]Raster_Layout_Vertex, indices: [dynamic]u16) {
	mesh_destroy(&self.mesh)
	self.mesh = Mesh_Data {
		vertices = vertices,
		indices  = indices,
	}
	self.generation += 1
}

// The mesh in the context's stores, once its upload moved it; nil before.
// Borrowed: valid until the tile's mesh changes.
@(require_results)
image_tile_mesh :: proc(self: ^Image_Tile) -> ^Image_Mesh {
	switch &mesh in self.mesh {
	case Image_Mesh:
		return &mesh
	case Mesh_Data:
		assert(len(mesh.vertices) == 0, "an image source's mesh drawn before its upload")
	case Mesh_None:
	}
	return nil
}

// Moves the mesh into `context_`'s stores.
@(private = "file")
image_tile_upload_mesh :: proc(self: ^Image_Tile, context_: ^Draw_Context) {
	data, ok := self.mesh.(Mesh_Data)
	if !ok || len(data.vertices) == 0 {
		return
	}
	range := draw_range_indexes(len(data.indices))
	// The stores take the lists over, which the mesh no longer owns.
	self.mesh = Mesh_None{}
	vertices := draw_context_add_vertices(context_, data.vertices)
	self.mesh = Image_Mesh {
		vertices = vertices,
		indexes  = draw_context_add_indexes(context_, indexes_make(data.indices)),
		range    = range,
	}
}

// Uploads `frame` into this dynamic tile's standalone GPU texture in
// place. Returns `true` when a transient GPU failure should be retried on
// the next frame.
@(private = "file")
image_tile_upload_frame :: proc(
	self: ^Image_Tile,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	frame: ^Image_Frame,
) -> bool {
	size := texture_size(image_frame_size(frame))
	if max(size.width, size.height) > context_.caps.max_texture_size {
		draw_context_fail(context_, "Dynamic image source frame exceeds max texture size")
		return false
	}
	texture, made := &self.dynamic_texture.?
	if !made {
		// Advance the tile stamp when its texture first becomes available
		// so raster draw retention rebuilds any cached empty tile value.
		self.generation += 1
		sized := TEXTURE2_D_DEFAULT
		sized.size = size
		self.dynamic_texture = draw_context_add_texture(context_, sized)
		texture, _ = &self.dynamic_texture.?
	}
	if error := draw_context_upload_image_frame(context_, gpu, texture, frame); error != nil {
		draw_context_fail(context_, draw_error_message("Updating a dynamic image source failed", error))
		#partial switch _ in error {
		case mln_gfx.Gpu_Error_Invalid, mln_gfx.Gpu_Error_Unsupported:
			return false
		}
		return true
	}
	return false
}

// Uploads a video source's newest frame into this dynamic tile's
// standalone GPU texture. A failure's text is memory from `allocator`; free
// the status with `upload_status_destroy`.
@(private = "file")
image_tile_upload_video :: proc(
	self: ^Image_Tile,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	video: ^Video_Texture,
	allocator := context.allocator,
) -> Upload_Status {
	status := video_texture_upload(video, gpu, context_, &self.dynamic_texture, allocator)
	if updated, ok := status.(Upload_Status_Updated); ok && updated.rebound {
		self.generation += 1
	}
	return status
}

// Geometry derived from an image source's coordinates and the map's world
// mapping, cached until either changes. Free it with
// `cached_image_geometry_destroy`.
@(private = "file")
Cached_Image_Geometry :: struct {
	world:       mln_style.World_Mapping, // Owned.
	coordinates: [4]mln_style.Lat_Lng,
	// Projected corners and bounds, or nil when a corner is non-finite in
	// `world`.
	projected:   Maybe(Projected_Quad), // Owned.
}

@(private = "file")
cached_image_geometry_destroy :: proc(self: ^Cached_Image_Geometry) {
	mln_style.world_mapping_destroy(&self.world)
	if projected, ok := &self.projected.?; ok {
		projected_quad_destroy(projected)
	}
	self^ = {}
}

// Free it with `quad_resolution_destroy`.
@(private = "file")
Quad_Resolution :: union #no_nil {
	Quad_Resolution_Pending,
	Quad_Resolution_Empty,
	Resolved_Quad,
}

@(private = "file")
Quad_Resolution_Pending :: struct {}

@(private = "file")
Quad_Resolution_Empty :: struct {}

@(private = "file")
quad_resolution_destroy :: proc(self: ^Quad_Resolution) {
	switch &resolved in self {
	case Quad_Resolution_Pending, Quad_Resolution_Empty:
	case Resolved_Quad:
		resolved_quad_destroy(&resolved)
	}
	self^ = Quad_Resolution_Pending{}
}

// Free it with `projected_quad_destroy`.
@(private = "file")
Projected_Quad :: struct {
	tile_coordinates: [4]Tile_Coordinate_Point,
	sw_point:         Tile_Coordinate_Point,
	ne_point:         Tile_Coordinate_Point,
	d_max:            f64,
	zoom:             u8,
	// Tile cover and quad geometry, populated once the quad is large enough to
	// draw. `Quad_Resolution_Empty` caches an empty cover (outside latitude
	// range or world square).
	resolved:         Quad_Resolution, // Owned.
}

@(private = "file")
projected_quad_destroy :: proc(self: ^Projected_Quad) {
	quad_resolution_destroy(&self.resolved)
	self^ = {}
}

// Free it with `resolved_quad_destroy`.
@(private = "file")
Resolved_Quad :: struct {
	anchor_tile:         Unwrapped_Tile_ID,
	tile_cover_ids:      [dynamic]Unwrapped_Tile_ID, // Owned.
	geom_coords:         [4][2]i16,
	image_quad:          Image_Quad,
	bounds:              [4]i32,
	// Whether a non-globe view needs a subdivided grid (blended warp on a
	// convex non-parallelogram quad).
	blended_grid:        bool,
	// Whether the mesh's cell diagonals split from top-left to bottom-right
	// (for a quad concave at corner 0 or 2).
	split_from_top_left: bool,
}

@(private = "file")
resolved_quad_destroy :: proc(self: ^Resolved_Quad) {
	delete(self.tile_cover_ids)
	self^ = {}
}

// Copies `world`. Free the result with `cached_image_geometry_destroy`.
@(private = "file", require_results)
cached_image_geometry_project :: proc(
	world: ^mln_style.World_Mapping,
	coordinates: [4]mln_style.Lat_Lng,
) -> Cached_Image_Geometry {
	coordinates := coordinates
	tile_coordinates: [4]Tile_Coordinate_Point
	for &lat_lng, i in coordinates {
		tile_coordinates[i] = mln_style.world_mapping_world_from_lat_lng(world, &lat_lng)
	}
	ne_point := Tile_Coordinate_Point{math.NEG_INF_F64, math.NEG_INF_F64}
	sw_point := Tile_Coordinate_Point{math.INF_F64, math.INF_F64}
	for point in tile_coordinates {
		// A corner that a registered projection has no place for leaves the
		// image nowhere to draw.
		if !support.is_finite(point) {
			return {world = mln_style.world_mapping_clone(world), coordinates = coordinates}
		}
		sw_point.x = support.min_num(sw_point.x, point.x)
		ne_point.x = support.max_num(ne_point.x, point.x)
		sw_point.y = support.min_num(sw_point.y, point.y)
		ne_point.y = support.max_num(ne_point.y, point.y)
	}

	// Calculate the optimum zoom level to determine the tile ids to use
	// for transforms: the deepest whose tiles are no smaller than the
	// quad, as deep as a tile id goes.
	size := ne_point - sw_point
	d_max := support.max_num(size.x, size.y)
	zoom := support.saturating_cast(
		u8,
		support.clamp_nan(support.floor(-support.log2(d_max)), 0.0, f64(MAX_TILE_ZOOM)),
	)

	return {
		world = mln_style.world_mapping_clone(world),
		coordinates = coordinates,
		projected = Projected_Quad {
			tile_coordinates = tile_coordinates,
			sw_point = sw_point,
			ne_point = ne_point,
			d_max = d_max,
			zoom = zoom,
		},
	}
}

// The quad's cover and geometry, resolved by the first call; nil for an empty
// cover. The cover is memory from `allocator`, which `self` owns. Borrowed:
// valid while `self` is.
@(private = "file")
projected_quad_resolve :: proc(
	self: ^Projected_Quad,
	world: ^mln_style.World_Mapping,
	coordinates: ^[4]mln_style.Lat_Lng,
	allocator := context.allocator,
) -> ^Resolved_Quad {
	resolve :: proc(
		self: ^Projected_Quad,
		world: ^mln_style.World_Mapping,
		coordinates: ^[4]mln_style.Lat_Lng,
		allocator: runtime.Allocator,
	) -> Quad_Resolution {
		latitudes := mln_style.world_mapping_latitude_range(world)
		all_north, all_south := true, true
		for coordinate in coordinates {
			latitude := coordinate.lat
			all_north &&= latitude > latitudes[1]
			all_south &&= latitude < latitudes[0]
		}
		tile_cover_ids: [dynamic]Unwrapped_Tile_ID
		if !(all_north || all_south) {
			tile_cover_ids = tile_range_unwrapped_for_world_box(
				world,
				&{min = self.sw_point, max = self.ne_point},
				self.zoom,
				allocator,
			)
		}
		// The cover is empty, for example, when the image lies wholly outside
		// the latitudes a Web Mercator map can show (beyond about ±85.05°), or
		// outside a registered projection's world square.
		if len(tile_cover_ids) == 0 {
			delete(tile_cover_ids)
			return Quad_Resolution_Empty{}
		}
		anchor_tile := tile_cover_ids[0]

		// The corners in the units of the cover's first tile, rounded to the
		// nearest unit, so that an edge falls on the pixels the render tests'
		// expected images draw it on.
		scale := support.powi(f64(2.0), i32(anchor_tile.canonical.z))
		extent := f64(mln_style.EXTENT)
		geom_coords: [4][2]i16
		for point, i in self.tile_coordinates {
			x := point.x * scale - f64(anchor_tile.canonical.x) - f64(anchor_tile.wrap) * scale
			y := point.y * scale - f64(anchor_tile.canonical.y)
			geom_coords[i] = {to_vertex_coordinate(x * extent), to_vertex_coordinate(y * extent)}
		}

		warp := image_warp(&geom_coords)
		concave := concave_corner(&geom_coords)
		image_quad := image_quad_make(&geom_coords, &warp)
		bounds := [4]i32{max(i32), max(i32), min(i32), min(i32)}
		for corner in geom_coords {
			x, y := i32(corner.x), i32(corner.y)
			bounds = {min(bounds[0], x), min(bounds[1], y), max(bounds[2], x), max(bounds[3], y)}
		}

		return Resolved_Quad {
			anchor_tile = anchor_tile,
			tile_cover_ids = tile_cover_ids,
			geom_coords = geom_coords,
			image_quad = image_quad,
			bounds = bounds,
			blended_grid = warp.blend > 0.0 && !is_parallelogram(&geom_coords) && concave == nil,
			split_from_top_left = concave == 0 || concave == 2,
		}
	}
	if _, pending := self.resolved.(Quad_Resolution_Pending); pending {
		self.resolved = resolve(self, world, coordinates, allocator)
	}
	quad, _ := &self.resolved.(Resolved_Quad)
	return quad
}

// Free it with `render_image_source_destroy`.
@(private)
Render_Image_Source :: struct {
	base:            Render_Source_Base, // Owned.
	// Reads the image from each version of the source.
	image_of:        Image_Of,
	// Cached result of `image_of(&base.style_source)`, updated only when
	// `base.style_source` changes.
	source_image:    Maybe(Source_Image), // Owned.
	// Latest dynamic frame published for this source without reloading it.
	frame:           ^Shared_Image_Frame, // Strong; nil for none.
	// Whether `frame` needs uploading into `tile`'s standalone GPU texture.
	frame_dirty:     bool,
	// Stream uploader for a video source feeding `tile`'s standalone GPU texture.
	video:           ^Video_Texture, // Owned; nil for none.
	// Projection- and coordinate-dependent quad geometry, cached until either
	// changes.
	cached_geometry: ^Cached_Image_Geometry, // Owned; nil for none.
	tile:            ^Image_Tile, // Owned; nil for none.
	// The tile the image draws in, in each world copy it draws in: one
	// canonical tile under different wraps.
	tile_ids:        [dynamic]Unwrapped_Tile_ID, // Owned.
	// The tiles of `tile_ids` that the frame draws, and their order.
	render_tiles:    [dynamic]Render_Tile, // Owned.
	order:           [dynamic]int, // Owned.
	mesh_corners:    [4][2]i16,
	mesh_cells:      u32,
	// That of the boxes, the lists and what they own.
	allocator:       runtime.Allocator,
}

// Takes ownership of `style_source`. Returns memory from `allocator`; free it
// with `render_image_source_destroy`.
@(private, require_results)
render_image_source_make :: proc(
	style_source: mln_style.Source,
	image_of: Image_Of,
	allocator := context.allocator,
) -> Render_Image_Source {
	style_source := style_source
	source_image := image_of(&style_source)
	return {
		base = {style_source = style_source},
		image_of = image_of,
		source_image = source_image,
		tile_ids = make([dynamic]Unwrapped_Tile_ID, allocator),
		render_tiles = make([dynamic]Render_Tile, allocator),
		order = make([dynamic]int, allocator),
		allocator = allocator,
	}
}

@(private)
render_image_source_destroy :: proc(self: ^Render_Image_Source) {
	mln_style.source_destroy(&self.base.style_source)
	if source_image, ok := &self.source_image.?; ok {
		source_image_destroy(source_image)
	}
	support.arc_release(self.frame)
	render_image_source_set_video(self, nil)
	render_image_source_set_cached_geometry(self, nil)
	render_image_source_set_tile(self, nil)
	delete(self.tile_ids)
	render_image_source_release_render_data(self)
	delete(self.render_tiles)
	delete(self.order)
	self^ = {}
}

// Frees the uploader before. Takes ownership of `video`, a box from the
// source's allocator, or nil for none.
@(private = "file")
render_image_source_set_video :: proc(self: ^Render_Image_Source, video: ^Video_Texture) {
	replaced := self.video
	self.video = video
	if replaced != nil {
		video_texture_destroy(replaced)
		free(replaced, self.allocator)
	}
}

// Frees the geometry before. Takes ownership of `geometry`, a box from the
// source's allocator, or nil for none.
@(private = "file")
render_image_source_set_cached_geometry :: proc(self: ^Render_Image_Source, geometry: ^Cached_Image_Geometry) {
	replaced := self.cached_geometry
	self.cached_geometry = geometry
	if replaced != nil {
		cached_image_geometry_destroy(replaced)
		free(replaced, self.allocator)
	}
}

// Frees the tile before. Takes ownership of `tile`, a box from the source's
// allocator, or nil for none.
@(private = "file")
render_image_source_set_tile :: proc(self: ^Render_Image_Source, tile: ^Image_Tile) {
	replaced := self.tile
	self.tile = tile
	if replaced != nil {
		image_tile_destroy(replaced)
		free(replaced, self.allocator)
	}
}

// Updates the dynamic frame bound to this source. Returns whether the frame
// changed, so terrain drapes can redraw. Borrows `frame`, nil for none: the
// source takes a reference of its own.
@(private)
render_image_source_set_frame :: proc(self: ^Render_Image_Source, frame: ^Shared_Image_Frame) -> bool {
	if self.frame == frame {
		return false
	}
	replaced := self.frame
	self.frame = support.arc_clone(frame)
	support.arc_release(replaced)
	self.frame_dirty = self.frame != nil
	if self.frame == nil && self.video == nil && self.tile != nil && image_tile_is_dynamic(self.tile) {
		render_image_source_set_tile(self, nil)
	}
	return true
}

// Drops any GPU-backed dynamic frame and resets video upload state on
// context loss.
@(private)
render_image_source_clear_gpu_frames :: proc(self: ^Render_Image_Source) {
	if self.frame != nil && image_frame_is_gpu(&self.frame.image_frame) {
		support.arc_release(self.frame)
		self.frame = nil
		self.frame_dirty = false
		if self.tile != nil && image_tile_is_dynamic(self.tile) {
			render_image_source_set_tile(self, nil)
		}
	}
	if self.video != nil {
		video_texture_reset(self.video)
		if self.tile != nil && image_tile_is_dynamic(self.tile) {
			render_image_source_set_tile(self, nil)
		}
	}
}

// Whether the source's image has arrived. A source without an image
// (one made without a url) has nothing to load, so a still render of it
// finishes.
@(private = "file")
render_image_source_loaded :: proc(self: ^Render_Image_Source) -> bool {
	if source_image, ok := &self.source_image.?; ok {
		if pixels, has_image := source_image.image.?; has_image {
			switch image in pixels {
			case ^Frame_Slot:
				return frame_slot_is_settled(image)
			case ^mln_style.Shared_Premultiplied_Image:
				return self.tile != nil || self.frame != nil
			}
		}
	}
	return true
}

// A source that draws nowhere holds no frame back: the style tracks
// the load of its image.
@(private)
render_image_source_is_loaded :: proc(self: ^Render_Image_Source) -> bool {
	return !self.base.enabled || render_image_source_loaded(self)
}

// Takes ownership of `style_source`.
@(private)
render_image_source_update :: proc(
	self: ^Render_Image_Source,
	style_source: mln_style.Source,
	needs_rendering: bool,
	parameters: ^Tile_Parameters,
) {
	style_source := style_source
	if !mln_style.source_ptr_eq(&self.base.style_source, &style_source) {
		replaced := self.source_image
		self.source_image = self.image_of(&style_source)
		if source_image, ok := &replaced.?; ok {
			source_image_destroy(source_image)
		}
		mln_style.source_destroy(&self.base.style_source)
		self.base.style_source = style_source
	} else {
		mln_style.source_destroy(&style_source)
	}
	self.base.enabled = needs_rendering
	if !needs_rendering {
		return
	}

	source_image, has_source_image := &self.source_image.?
	if !has_source_image {
		self.base.enabled = false
		return
	}
	coords := source_image.coordinates
	// Both borrow from `source_image`, which stays until the update ends; what
	// the update keeps takes a reference of its own.
	stream: ^Frame_Slot
	static_image: ^mln_style.Shared_Premultiplied_Image
	if pixels, has_image := source_image.image.?; has_image {
		switch image in pixels {
		case ^Frame_Slot:
			stream = image
		case ^mln_style.Shared_Premultiplied_Image:
			// Pixels that don't fill the image fail their upload, which reports it.
			still := &image.premultiplied_image
			if !mln_style.size_is_empty(still.size) && len(still.data) != 0 {
				static_image = image
			}
		}
	}
	if stream == nil && self.frame == nil && static_image == nil {
		render_image_source_set_video(self, nil)
		render_image_source_set_tile(self, nil)
		self.base.enabled = false
		return
	}

	view := parameters.view
	world := view_world(view)
	cache_hit :=
		self.cached_geometry != nil &&
		mln_style.world_mapping_equal(self.cached_geometry.world, world^) &&
		self.cached_geometry.coordinates == coords
	if !cache_hit {
		render_image_source_set_cached_geometry(
			self,
			new_clone(cached_image_geometry_project(world, coords), self.allocator),
		)
	}
	projected, is_projected := &self.cached_geometry.projected.?
	if !is_projected {
		self.base.enabled = false
		return
	}

	// Only enable if the long side of the image is > 2 pixels. Resulting
	// in a display of at least 2 x 1 px image
	self.base.enabled = projected.d_max * support.exp2(view_zoom(view)) * mln_style.TILE_SIZE_D > 2.0
	if !self.base.enabled {
		return
	}

	zoom := projected.zoom
	quad := projected_quad_resolve(projected, world, &coords, self.allocator)
	if quad == nil {
		self.base.enabled = false
		return
	}
	anchor_tile := quad.anchor_tile
	clear(&self.tile_ids)

	// A wrap does not move a tile on the globe, so the image draws once
	// there, in the world copy the cover chose.
	globe := view_is_globe(view)
	// The image draws in each world copy whose quad overlaps the view's
	// tiles: while terrain draws, the terrain's, raised ground's too, as
	// every source covers the view then.
	ideal_tiles: []Overscaled_Tile_ID
	if terrain := parameters.terrain; terrain != nil {
		ideal_tiles = make([]Overscaled_Tile_ID, len(terrain.tiles), context.temp_allocator)
		for tile, i in terrain.tiles {
			ideal_tiles[i] = tile.id
		}
	} else {
		ideal_tiles = tile_store_tile_cover(
			&{
				view              = view,
				zoom_tolerance    = parameters.tile_lod_zoom_tolerance,
				// The image ends at its quad's edges.
				content_overflows = false,
			},
			view_integer_zoom(view),
			mln_style.Range(u8){min = 0, max = zoom},
			nil,
			context.temp_allocator,
		)
	}
	for tile in ideal_tiles {
		for covering_tile in quad.tile_cover_ids {
			if covering_tile.canonical == tile.canonical ||
			   mln_style.canonical_tile_id_is_child_of(covering_tile.canonical, tile.canonical) ||
			   mln_style.canonical_tile_id_is_child_of(tile.canonical, covering_tile.canonical) {
				// The copy that puts this covering tile on the view's
				// tile: where the quad crosses the antimeridian, the
				// covering tile may lie in the world next to the
				// first's, and one view tile may see two copies. A
				// copy too many worlds from the first has no tile id.
				wrap := support.try_int_cast(
					i16,
					i32(tile.wrap) - i32(covering_tile.wrap) + i32(anchor_tile.wrap),
				) or_continue
				wrapped_tile_id := Unwrapped_Tile_ID{wrap, anchor_tile.canonical}
				if globe {
					append(&self.tile_ids, wrapped_tile_id)
					break
				}
				if !slice.contains(self.tile_ids[:], wrapped_tile_id) {
					append(&self.tile_ids, wrapped_tile_id)
				}
			}
		}
		if globe && len(self.tile_ids) != 0 {
			break
		}
	}

	self.base.enabled = len(self.tile_ids) != 0
	if !self.base.enabled {
		return
	}

	// A dynamic frame or video stream keeps one tile identity, mesh, and
	// standalone GPU texture across frame updates. A changed stream or
	// static image gets a new tile whose id tells the layers to rebind.
	if stream != nil {
		if self.video != nil && video_texture_is_same_stream(self.video, stream) {
			if self.tile == nil || !image_tile_is_dynamic(self.tile) {
				render_image_source_set_tile(self, new_clone(image_tile_make_dynamic(), self.allocator))
			}
		} else {
			render_image_source_set_video(
				self,
				new_clone(video_texture_make(support.arc_clone(stream), self.allocator), self.allocator),
			)
			render_image_source_set_tile(self, new_clone(image_tile_make_dynamic(), self.allocator))
		}
	} else if self.frame != nil {
		render_image_source_set_video(self, nil)
		if self.tile == nil || !image_tile_is_dynamic(self.tile) {
			self.frame_dirty = true
			render_image_source_set_tile(self, new_clone(image_tile_make_dynamic(), self.allocator))
		}
	} else if static_image != nil {
		render_image_source_set_video(self, nil)
		if self.tile == nil || self.tile.static_image != static_image {
			render_image_source_set_tile(
				self,
				new_clone(image_tile_make(support.arc_clone(static_image)), self.allocator),
			)
		}
	} else {
		render_image_source_set_video(self, nil)
		self.base.enabled = false
		return
	}
	tile := self.tile

	// The globe bends the quad over the sphere with the tile mesh
	// granularity of its tile. Two triangles draw a parallelogram's
	// affine warp and a projective warp exactly; one blended towards the
	// bilinear warp is neither, and would bend along their diagonal, so
	// it draws on a grid. A concave quad's bilinear warp folds over
	// itself, out of the quad: it draws on two triangles split along the
	// diagonal inside it.
	cells: u32
	if globe {
		cells = mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
			mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.tile,
			anchor_tile.canonical.z,
		)
	} else if quad.blended_grid {
		cells = BLENDED_WARP_CELLS
	} else {
		cells = 1
	}
	if !image_tile_has_mesh(tile) || quad.geom_coords != self.mesh_corners || cells != self.mesh_cells {
		build_image_mesh(tile, cells, quad.split_from_top_left, self.allocator)
		tile.quad = quad.image_quad
		tile.bounds = quad.bounds
		self.mesh_corners = quad.geom_coords
		self.mesh_cells = cells
	}
}

// Makes a render tile of each tile the image draws in, once it has
// arrived. An image shrunk out of sight or out of view draws in none.
@(private)
render_image_source_update_render_tiles :: proc(self: ^Render_Image_Source, parameters: ^Render_Tile_Parameters) {
	render_image_source_release_render_data(self)
	// A playing video source can keep drawing its last frame while the
	// player replaces a frame the backend refused.
	if !self.base.enabled || self.tile == nil {
		return
	}
	for id, index in self.tile_ids {
		tile := render_tile_of_tile_id(id, unwrapped_tile_id_overscale_to(id, id.canonical.z), false)
		render_tile_set_projection(&tile, parameters.transform)
		append(&self.render_tiles, tile)
		append(&self.order, index)
	}
}

// A disabled source's tile ids and corners may be of other
// coordinates: it draws in no tile.
@(private)
render_image_source_release_render_data :: proc(self: ^Render_Image_Source) {
	support.destroy_all(self.render_tiles[:], render_tile_destroy)
	clear(&self.render_tiles)
	clear(&self.order)
}

// A failure's text is memory from `allocator`; free the status with
// `upload_status_destroy`.
@(private)
render_image_source_upload :: proc(
	self: ^Render_Image_Source,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	allocator := context.allocator,
) -> Upload_Status {
	tile := self.tile
	if tile == nil {
		return Upload_Status_Unchanged{}
	}
	image_tile_upload_mesh(tile, context_)
	if self.video != nil {
		return image_tile_upload_video(tile, gpu, context_, self.video, allocator)
	}
	if self.frame_dirty && image_tile_is_dynamic(tile) && self.frame != nil {
		self.frame_dirty = image_tile_upload_frame(tile, gpu, context_, &self.frame.image_frame)
	}
	return Upload_Status_Unchanged{}
}

// Adds the image's tile to `contents` for each render tile. What it adds
// borrows the source: valid until its next update.
@(private)
render_image_source_tile_contents :: proc(self: ^Render_Image_Source, contents: ^[dynamic]Maybe(Tile_Content)) {
	tile: Maybe(Tile_Content)
	if self.tile != nil {
		tile = Tile_Content(self.tile)
	}
	for _ in self.render_tiles {
		append(contents, tile)
	}
}

@(private)
render_image_source_dump_debug_logs :: proc(self: ^Render_Image_Source) {
	support.log_event(
		.Info,
		LOG_TARGET_GENERAL,
		"image source debug state",
		{"source_id", support.Str(mln_style.source_id(&self.base.style_source))},
		{"loaded", render_image_source_loaded(self)},
	)
}
