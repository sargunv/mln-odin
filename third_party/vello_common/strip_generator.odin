package mln_third_party_vello_common

import kurbo "mln:third_party/kurbo"

// The strips of a path and their alphas.
Strip_Storage :: struct {
	// Owned. By row and column. The last one is a sentinel, which has no tiles.
	strips: [dynamic]Strip,
	// Owned. The coverage of the strips' pixels, from 0 to 255.
	alphas: [dynamic]u8,
}

// An empty storage. Free it with `strip_storage_destroy`.
strip_storage_make :: proc(allocator := context.allocator) -> Strip_Storage {
	return {strips = make([dynamic]Strip, allocator), alphas = make([dynamic]u8, allocator)}
}

strip_storage_destroy :: proc(self: ^Strip_Storage) {
	delete(self.strips)
	delete(self.alphas)
	self^ = {}
}

// Empties the storage and keeps its memory.
strip_storage_clear :: proc(self: ^Strip_Storage) {
	clear(&self.strips)
	clear(&self.alphas)
}

strip_storage_is_empty :: proc(self: ^Strip_Storage) -> bool {
	return len(self.strips) == 0 && len(self.alphas) == 0
}

// Makes strips of paths in a viewport. It keeps its memory from path to path.
Strip_Generator :: struct {
	level:       Level,
	line_buf:    [dynamic]Line, // Owned.
	flatten_ctx: Flatten_Ctx,
	tiles:       Tiles,
	width:       u16,
	height:      u16,
}

// A generator for a viewport of this size in pixels, which computes at `level`,
// such as that of `level_detect`. The system must have the level. Free it with
// `strip_generator_destroy`.
strip_generator_make :: proc(width, height: u16, level: Level, allocator := context.allocator) -> Strip_Generator {
	return {
		level = level,
		line_buf = make([dynamic]Line, allocator),
		flatten_ctx = {flattened_cubics = make([dynamic][2]f32, allocator)},
		tiles = tiles_make(width, height, allocator),
		width = width,
		height = height,
	}
}

strip_generator_destroy :: proc(self: ^Strip_Generator) {
	delete(self.line_buf)
	flatten_ctx_destroy(&self.flatten_ctx)
	tiles_destroy(&self.tiles)
	self^ = {}
}

// Sets the viewport's size, for the next paths.
strip_generator_reset :: proc(self: ^Strip_Generator, width, height: u16) {
	self.width = width
	self.height = height
	clear(&self.line_buf)
	tiles_reset(&self.tiles, width, height)
}

// Replaces the strips of `storage` with those of the path `path`, transformed by
// `transform` to pixels. The alphas are appended to the ones that `storage` has,
// so clear it first unless something still uses them.
strip_generator_generate_filled_path :: proc(
	self: ^Strip_Generator,
	path: []kurbo.Path_El,
	fill_rule: Fill,
	transform: kurbo.Affine,
	storage: ^Strip_Storage,
) {
	flatten_fill(self.level, path, transform, &self.line_buf, &self.flatten_ctx, {0, 0, self.width, self.height})
	tiles_make_analytic_aa(&self.tiles, self.line_buf[:], self.width, self.height)
	tiles_sort(&self.tiles)
	clear(&storage.strips)
	render(self.level, &self.tiles, &storage.strips, &storage.alphas, fill_rule, self.line_buf[:])
}
