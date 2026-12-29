package mln_engine

// The glyph and icon (+ pattern) atlas textures of a tile's layout: the
// pages its glyphs and images are on, and their GPU textures, which the
// atlas makes in the frame's upload.
//
// Free it with `tile_atlas_textures_destroy`.
Tile_Atlas_Textures :: struct {
	glyph_page: Maybe(Page_Id),
	icon_page:  Maybe(Page_Id),
	glyph:      Maybe(Texture), // Owned.
	icon:       Maybe(Texture), // Owned.
}

// The same pages, with handles of its own of their textures.
@(require_results)
tile_atlas_textures_clone :: proc(self: ^Tile_Atlas_Textures) -> Tile_Atlas_Textures {
	textures := Tile_Atlas_Textures {
		glyph_page = self.glyph_page,
		icon_page  = self.icon_page,
	}
	if glyph := tile_atlas_textures_glyph(self); glyph != nil {
		textures.glyph = store_shared_clone(glyph)
	}
	if icon := tile_atlas_textures_icon(self); icon != nil {
		textures.icon = store_shared_clone(icon)
	}
	return textures
}

tile_atlas_textures_destroy :: proc(self: ^Tile_Atlas_Textures) {
	store_shared_destroy(tile_atlas_textures_glyph(self))
	store_shared_destroy(tile_atlas_textures_icon(self))
	self^ = {}
}

// Finds the pages' textures in `atlas`, once it uploaded them.
@(private)
tile_atlas_textures_resolve :: proc(self: ^Tile_Atlas_Textures, atlas: ^Dynamic_Texture_Atlas) {
	if self.glyph == nil {
		self.glyph = resolved_page(self.glyph_page, atlas)
	}
	if self.icon == nil {
		self.icon = resolved_page(self.icon_page, atlas)
	}
}

// A handle of the texture of `page` in `atlas`, once it uploaded it. The caller
// owns it.
@(private = "file")
resolved_page :: proc(page: Maybe(Page_Id), atlas: ^Dynamic_Texture_Atlas) -> Maybe(Texture) {
	id, ok := page.?
	if !ok {
		return nil
	}
	texture := dynamic_texture_atlas_page_texture(atlas, id)
	if texture == nil {
		return nil
	}
	return store_shared_clone(texture)
}

// The glyph page's texture, once uploaded, or nil. Borrowed: valid until
// `self` changes.
@(require_results)
tile_atlas_textures_glyph :: proc(self: ^Tile_Atlas_Textures) -> ^Texture {
	texture, ok := &self.glyph.?
	return texture if ok else nil
}

// The icon and pattern page's texture, once uploaded, or nil. Borrowed: valid
// until `self` changes.
@(require_results)
tile_atlas_textures_icon :: proc(self: ^Tile_Atlas_Textures) -> ^Texture {
	texture, ok := &self.icon.?
	return texture if ok else nil
}
