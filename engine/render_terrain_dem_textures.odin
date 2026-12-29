package mln_engine

import "base:runtime"
import mln_style "mln:style"

// The textures of the DEM tiles the terrain's tiles read: each DEM's
// bordered RGBA8 image, which the vertex stage reads texel by texel.

// The DEM textures of a frame's terrain tiles, kept while a tile reads
// them.
//
// Made by `dem_textures_default`; free it with `dem_textures_destroy`.
@(private)
Dem_Textures :: struct {
	// The texture of each DEM a tile reads, by its contents' id, with the
	// generation of the DEM's border it holds.
	textures:  map[Image_Id]Dem_Textures_Texture, // Owned.
	// The DEMs the frame's tiles read so far.
	read:      map[Image_Id]struct{}, // Owned.
	// A transparent 1×1 texture, for the tiles that read no DEM, and for
	// the drape of a tile that the first stack draws nothing in.
	flat:      Maybe(Texture), // Owned.
	allocator: runtime.Allocator,
}

// A DEM's texture and the generation of the DEM's border it holds.
@(private)
Dem_Textures_Texture :: struct {
	texture:           Texture, // Owned.
	border_generation: u64,
}

// No textures. Returns memory from `allocator`; free it with
// `dem_textures_destroy`.
@(private, require_results)
dem_textures_default :: proc(allocator := context.allocator) -> Dem_Textures {
	return {
		textures = make(map[Image_Id]Dem_Textures_Texture, allocator),
		read = make(map[Image_Id]struct{}, allocator),
		allocator = allocator,
	}
}

@(private)
dem_textures_destroy :: proc(self: ^Dem_Textures) {
	for _, &texture in self.textures {
		store_shared_destroy(&texture.texture)
	}
	delete(self.textures)
	delete(self.read)
	if flat, ok := &self.flat.?; ok {
		store_shared_destroy(flat)
	}
	self^ = {}
}

// The texture of `dem`'s DEM, which a tile of the frame reads: the one
// made before, or a new one if there was none or the DEM's border
// changed since (its `generation`). A handle of the caller's.
@(private, require_results)
dem_textures_texture :: proc(self: ^Dem_Textures, context_: ^Draw_Context, dem: ^Dem_Contents) -> Texture {
	id := Image_Id(dem.id)
	generation := dem.generation
	self.read[id] = {}
	made, known := &self.textures[id]
	if known && made.border_generation == generation {
		return store_shared_clone(&made.texture)
	}
	image := mln_style.bitmap_image_clone(&dem.dem.image.premultiplied_image, context_.allocator)
	texture := image_texture(context_, image)
	if known {
		store_shared_destroy(&made.texture)
	}
	self.textures[id] = {texture, generation}
	return store_shared_clone(&texture)
}

// A transparent 1×1 texture: that of the tiles that read no DEM, whose
// shader reads no texel of it, and of the drape of a tile that the
// first stack draws nothing in. A handle of the caller's.
@(private, require_results)
dem_textures_flat :: proc(self: ^Dem_Textures, context_: ^Draw_Context) -> Texture {
	if flat, made := &self.flat.?; made {
		return store_shared_clone(flat)
	}
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}, context_.allocator)
	flat := image_texture(context_, image)
	self.flat = flat
	return store_shared_clone(&flat)
}

// Drops the textures of the DEMs no tile of the frame read, once
// the frame's tiles took theirs.
@(private)
dem_textures_finish_frame :: proc(self: ^Dem_Textures) {
	unread := make([dynamic]Image_Id, context.temp_allocator)
	for id, &texture in self.textures {
		if id not_in self.read {
			store_shared_destroy(&texture.texture)
			append(&unread, id)
		}
	}
	for id in unread {
		delete_key(&self.textures, id)
	}
	clear(&self.read)
}

// The texture, in `context_`, whose first upload writes `image`. Takes
// ownership of `image`.
@(private = "file", require_results)
image_texture :: proc(context_: ^Draw_Context, image: mln_style.Premultiplied_Image) -> Texture {
	texture := TEXTURE2_D_DEFAULT
	texture2_d_set_image(&texture, mln_style.shared_premultiplied_image_create(image, context_.allocator))
	return draw_context_add_texture(context_, texture)
}
