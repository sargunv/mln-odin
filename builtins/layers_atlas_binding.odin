package mln_builtins

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// The textures of a tile's glyph and icon atlases, which the draws of
// symbols and patterns sample, filtered as each frame asks.

// Gives a draw the textures of its tile's glyph and icon atlases, and
// the states it samples them with, before each frame draws it.
//
// Free it with `atlas_binding_destroy`.
@(private)
Atlas_Binding :: struct {
	glyph:                      Maybe(mln_engine.Texture), // Owned.
	icon:                       Maybe(mln_engine.Texture), // Owned.
	icon_slot:                  Maybe(mln_gfx.Texture_Slot),
	glyph_slot:                 Maybe(mln_gfx.Texture_Slot),
	is_text:                    bool,
	always_linear_icons:        bool,
	map_aligned:                bool,
	text_size_is_zoom_constant: bool,
}

// A copy with its own handles of the textures. Free it with
// `atlas_binding_destroy`.
@(private, require_results)
atlas_binding_clone :: proc(self: ^Atlas_Binding) -> Atlas_Binding {
	clone := self^
	clone.glyph = maybe_texture_clone(maybe_texture_ptr(&self.glyph))
	clone.icon = maybe_texture_clone(maybe_texture_ptr(&self.icon))
	return clone
}

@(private)
atlas_binding_destroy :: proc(self: ^Atlas_Binding) {
	mln_engine.store_shared_destroy(maybe_texture_ptr(&self.glyph))
	mln_engine.store_shared_destroy(maybe_texture_ptr(&self.icon))
	self^ = {}
}

// The texture in `texture`, or nil. Borrowed: valid until `texture` changes.
@(private = "file", require_results)
maybe_texture_ptr :: proc(texture: ^Maybe(mln_engine.Texture)) -> ^mln_engine.Texture {
	value, _ := &texture.?
	return value
}

// Another handle of `texture`, or nil for nil.
@(private = "file", require_results)
maybe_texture_clone :: proc(texture: ^mln_engine.Texture) -> Maybe(mln_engine.Texture) {
	return mln_engine.store_shared_clone(texture) if texture != nil else nil
}

@(private = "file", require_results)
atlas_binding_base :: proc(
	atlases: ^mln_engine.Tile_Atlas_Textures,
	icon_slot: Maybe(mln_gfx.Texture_Slot),
	glyph_slot: Maybe(mln_gfx.Texture_Slot),
) -> Atlas_Binding {
	assert(icon_slot != glyph_slot)
	return {
		glyph = maybe_texture_clone(mln_engine.tile_atlas_textures_glyph(atlases)),
		icon = maybe_texture_clone(mln_engine.tile_atlas_textures_icon(atlases)),
		icon_slot = icon_slot,
		glyph_slot = glyph_slot,
	}
}

when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_LINE {
	// The binding of a tile's pattern atlas texture to `slot`. Free it with
	// `atlas_binding_destroy`.
	@(private, require_results)
	atlas_binding_pattern :: proc(
		atlases: ^mln_engine.Tile_Atlas_Textures,
		slot: mln_gfx.Texture_Slot,
		linear: bool,
	) -> Atlas_Binding {
		binding := atlas_binding_base(atlases, nil, slot)
		binding.always_linear_icons = linear
		return binding
	}
}

when FEATURE_LAYER_SYMBOL {
	// The binding of a tile's glyph and icon atlas textures for a text draw.
	// Free it with `atlas_binding_destroy`.
	@(private, require_results)
	atlas_binding_text :: proc(
		atlases: ^mln_engine.Tile_Atlas_Textures,
		icon_slot: mln_gfx.Texture_Slot,
		glyph_slot: mln_gfx.Texture_Slot,
		rotation: Alignment,
		text_size_is_zoom_constant: bool,
	) -> Atlas_Binding {
		binding := atlas_binding_base(atlases, icon_slot, glyph_slot)
		binding.is_text = true
		binding.map_aligned = rotation == .Map
		binding.text_size_is_zoom_constant = text_size_is_zoom_constant
		return binding
	}

	// The binding of a tile's glyph and icon atlas textures for an icon draw.
	// Free it with `atlas_binding_destroy`.
	@(private, require_results)
	atlas_binding_icon :: proc(
		atlases: ^mln_engine.Tile_Atlas_Textures,
		icon_slot: mln_gfx.Texture_Slot,
		glyph_slot: mln_gfx.Texture_Slot,
		rotation: Alignment,
		always_linear: bool,
	) -> Atlas_Binding {
		binding := atlas_binding_base(atlases, icon_slot, glyph_slot)
		binding.always_linear_icons = always_linear
		binding.map_aligned = rotation == .Map
		return binding
	}
}

// The textures of a draw with `shader`: the atlases', in the slots the
// shader samples them from. `atlas_binding_bind` sets how they filter. The
// caller owns the handles, or gives them to a `mln_engine.Mesh_Desc`.
@(private, require_results)
atlas_binding_textures :: proc(self: ^Atlas_Binding, shader: ^mln_gfx.Shader_Key) -> mln_engine.Textures {
	textures: mln_engine.Textures
	for b in atlas_binding_bound_textures(self, shader.program) {
		if b.used {
			textures[b.slot] = maybe_texture_clone(b.texture)
		}
	}
	return textures
}

// Gives `mesh` the atlases' textures, sampled as `frame` asks: the
// glyphs' linearly, and the icons' linearly where the icons scale,
// turn or move with the frame's camera.
@(private)
atlas_binding_bind :: proc(
	self: ^Atlas_Binding,
	mesh: ^mln_engine.Objects_Mesh,
	res: ^mln_engine.Resources,
	frame: ^mln_engine.Layer_Frame,
) {
	transformed := self.map_aligned || mln_engine.view_pitch(frame.view) != 0.0
	scaled := !self.text_size_is_zoom_constant if self.is_text else self.always_linear_icons
	linear_filter_for_icons := frame.camera_moving || transformed || scaled
	sampler :: proc(filter: mln_gfx.Texture_Filter_Type) -> mln_gfx.Sampler_State {
		state := mln_gfx.SAMPLER_STATE_DEFAULT
		state.filter = filter
		state.wrap_u = .Clamp
		state.wrap_v = .Clamp
		return state
	}
	icon_filter := mln_gfx.Texture_Filter_Type.Linear if linear_filter_for_icons else .Nearest
	for b in atlas_binding_bound_textures(self, mesh.program) {
		if b.used {
			mln_engine.objects_mesh_set_texture(mesh, res, b.slot, b.texture)
			mln_engine.objects_mesh_set_sampler(mesh, res, b.slot, sampler(.Linear if b.is_glyph else icon_filter))
		}
	}
}

// One of an atlas binding's textures and the slot that a program samples it
// from.
@(private = "file")
Bound_Texture :: struct {
	used:     bool, // The rest is zero without it.
	slot:     mln_gfx.Texture_Slot,
	texture:  ^mln_engine.Texture, // Borrowed: valid while the binding is. May be nil.
	is_glyph: bool,
}

// The atlases' textures that `program` samples, in the order they are set.
@(private = "file", require_results)
atlas_binding_bound_textures :: proc(self: ^Atlas_Binding, program: ^mln_gfx.Program) -> (bound: [2]Bound_Texture) {
	glyph_slot, ok := self.glyph_slot.?
	if !ok {
		return
	}
	glyph, icon := maybe_texture_ptr(&self.glyph), maybe_texture_ptr(&self.icon)
	icon_slot, has_icon_slot := self.icon_slot.?
	if has_icon_slot && atlas_binding_samples_icon(self, program) {
		assert(glyph_slot != icon_slot)
		bound[0] = {true, glyph_slot, glyph, true}
		bound[1] = {true, icon_slot, icon, false}
	} else if self.is_text {
		bound[0] = {true, glyph_slot, glyph, true}
	} else {
		bound[0] = {true, glyph_slot, icon, false}
	}
	return bound
}

// Whether `program` samples the icon texture.
@(private = "file", require_results)
atlas_binding_samples_icon :: proc(self: ^Atlas_Binding, program: ^mln_gfx.Program) -> bool {
	index := int(self.icon_slot.? or_return)
	return index < len(program.textures) && !mln_gfx.program_texture_is_unused(&program.textures[index])
}
