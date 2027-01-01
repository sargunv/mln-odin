package mln_engine

import "base:intrinsics"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// A render tile is a tile as a frame draws it: where it draws, its
// matrices, and what it copies of the tile and its render entry (its id,
// hold-for-fade state and whether it draws a visible layer) when the
// frame's update makes it. It lives in its render source, apart from the
// tile store. The frame's phases look the tile's contents up through its
// source, in the store by the tile's slot and id (`Tile_Content`,
// `Frame_Tile`); the store changes them only in the frame's update, before the
// layers read them.

// A tile of a source that the frame draws: its id, its projection, and what
// of its contents the layers draw. Free it with `render_tile_destroy`.
Render_Tile :: struct {
	id:                 Unwrapped_Tile_ID,
	// The projection contract for this tile; `matrix_` is its main matrix.
	projection:         Projection_Data,
	// The shader block of `projection`, nil until `render_tile_set_projection`.
	projection_ubo:     Maybe(mln_gfx.Projection_UBO),
	matrix_:            matrix[4, 4]f64 `debug:"matrix"`,
	// The overscaled zoom level at which this tile's data was laid out
	// (`>= id.canonical.z`).
	overscaled_z:       u8,
	tile_hold_for_fade: bool,
	// Whether only the sun sees the tile.
	shadow_only:        bool,
	// Where the tile is among its source's, which finds its contents
	// first; nil for a tile that isn't among a source's.
	slot:               Maybe(int),
	// How the tile fades, while it does.
	fade:               Maybe(Render_Fade),
	// Whether the frame has the tile only for another that fades with its
	// image: no layer draws it.
	fade_parent_only:   bool,
	// The parts of the tile's extent that should be drawn, omitting sub-tiles
	// covered by finer rendered tiles.
	mask:               Tile_Mask, // Owned.
}

// How a render tile fades (`Source_Tiles_Tile_Fade`), with its parent's index
// among its source's render tiles.
@(private)
Render_Fade :: struct {
	parent:  Maybe(int),
	elapsed: time.Duration,
	fade_in: bool,
}

// The render tile of `tile`, at `slot` of its source's tiles, drawn as `id`,
// before its first update.
@(private, require_results)
render_tile_make :: proc(id: Unwrapped_Tile_ID, tile: ^Tile, slot: int, hold_for_fade: bool) -> Render_Tile {
	render_tile := render_tile_of_data_id(id, tile.id, hold_for_fade)
	render_tile.slot = slot
	return render_tile
}

// The render tile of the canonical tile `data_id`, drawn as `id`, before it
// is updated, which isn't among a source's tiles.
@(private, require_results)
render_tile_of_data_id :: proc(id: Unwrapped_Tile_ID, data_id: Data_Tile_ID, hold_for_fade: bool) -> Render_Tile {
	assert(id.canonical == data_id.canonical)
	return {
		id                 = id,
		projection         = PROJECTION_DATA_DEFAULT,
		// `render_tile_set_projection` sets it.
		matrix_            = {},
		overscaled_z       = data_id.overscaled_z,
		tile_hold_for_fade = hold_for_fade,
		mask               = Tile_Mask_Whole{},
	}
}

// The render tile of `tile_id`, drawn as `id`, before it is updated, which
// isn't among a source's tiles.
@(private, require_results)
render_tile_of_tile_id :: proc(
	id: Unwrapped_Tile_ID,
	tile_id: Overscaled_Tile_ID,
	hold_for_fade: bool,
) -> Render_Tile {
	return render_tile_of_data_id(id, overscaled_tile_id_data_id(tile_id), hold_for_fade)
}

// Sets the tile's draw mask. Takes ownership of `self` and `mask`; the result
// owns both.
@(private, require_results)
render_tile_with_mask :: proc(self: Render_Tile, mask: Tile_Mask) -> Render_Tile {
	render_tile := self
	tile_mask_destroy(&render_tile.mask)
	render_tile.mask = mask
	return render_tile
}

render_tile_destroy :: proc(self: ^Render_Tile) {
	tile_mask_destroy(&self.mask)
	self^ = {}
}

// The layer's translation in tile units, rotated for its anchor.
@(require_results)
render_tile_tile_unit_translation :: proc(
	id: Unwrapped_Tile_ID,
	translation: [2]f32,
	anchor: mln_style.Translate_Anchor_Type,
	state: ^View,
) -> [2]f32 {
	if translation == {} {
		return {0.0, 0.0}
	}
	angle := f32(view_bearing_rad(state)) if anchor == .Viewport else 0.0
	translate := glam.vec2_rotate(glam.vec2_from_angle(angle), translation)
	zoom := f32(view_zoom(state))
	return {
		unwrapped_tile_id_pixels_to_tile_units(id, translate.x, zoom),
		unwrapped_tile_id_pixels_to_tile_units(id, translate.y, zoom),
	}
}

// The wrap-free canonical tile id in the tile store.
@(require_results)
render_tile_data_id :: proc(self: ^Render_Tile) -> Data_Tile_ID {
	return data_tile_id_make(self.overscaled_z, self.id.canonical)
}

// The tile's overscaled id in this world copy.
@(require_results)
render_tile_overscaled_tile_id :: proc(self: ^Render_Tile) -> Overscaled_Tile_ID {
	return unwrapped_tile_id_overscale_to(self.id, self.overscaled_z)
}

// Sets the tile's projection and its standard matrix for `transform`.
@(private)
render_tile_set_projection :: proc(self: ^Render_Tile, transform: ^Transform_Parameters) {
	self.projection = view_projection_data_with(&transform.view, self.id, &transform.proj_matrix)
	self.projection_ubo = projection_data_ubo(&self.projection)
	self.matrix_ = self.projection.main_matrix
}

// What a frame's tile shows the layers of its source: its contents in the
// tile store, or an image source's image, which each of the source's tiles
// draws. Borrowed: valid until the frame's update changes the store.
@(private)
Tile_Content :: union #no_nil {
	^Contents,
	^Image_Tile,
}

// The bucket or the raster, raster-dem or image contents that the content
// shows at `place`, with the stamp of `mask` (for raster and raster-dem
// tiles) or the mesh/resource revision and the DEM's border generation.
@(private)
tile_content_stamp :: proc(self: Tile_Content, place: View_Place, mask: ^Tile_Mask) -> Maybe(Made_From) {
	switch content in self {
	case ^Contents:
		return contents_stamp(content, place, mask)
	case ^Image_Tile:
		if _, ok := place.(View_Place_Own); ok {
			return image_tile_stamp(content)
		}
	}
	return nil
}

// The box that the content draws over, in its tile's units: min x, min y, max
// x, max y. A tile's contents draw over the tile; an image source's image over
// the box of its quad's corners, which may reach past the tile.
@(private)
tile_content_bounds :: proc(self: Tile_Content) -> [4]i32 {
	switch content in self {
	case ^Contents:
		return TILE_BOUNDS
	case ^Image_Tile:
		return content.bounds
	}
	return {}
}

// The box of a whole tile, in its units.
@(private)
TILE_BOUNDS :: [4]i32{0, 0, mln_style.EXTENT, mln_style.EXTENT}

// Whether `bounds`, a box in the units of the tile `tile`, covers part of the
// tile `other`. A box that only touches its edge doesn't.
@(private)
overlaps :: proc(tile: Unwrapped_Tile_ID, bounds: [4]i32, other: Unwrapped_Tile_ID) -> bool {
	// Both boxes in the tile units of the finer of the two zooms, from the
	// west edge of world copy 0. Up to zoom 30 they stay under 2^62, which
	// an `i64` holds; an `i128` holds a box far outside a tile 32 zooms
	// above the other.
	zoom := max(tile.canonical.z, other.canonical.z)
	if zoom <= 30 {
		return overlaps_in(i64, tile, bounds, other, zoom)
	}
	return overlaps_in(i128, tile, bounds, other, zoom)
}

// `overlaps` at `zoom`, in `T` (`i64` or `i128`).
@(private = "file")
overlaps_in :: proc(
	$T: typeid,
	tile: Unwrapped_Tile_ID,
	bounds: [4]i32,
	other: Unwrapped_Tile_ID,
	zoom: u8,
) -> bool where intrinsics.type_is_integer(T) {
	place :: proc(id: Unwrapped_Tile_ID, zoom: u8) -> (left, top: T, shift: u8) {
		shift = zoom - id.canonical.z
		column := (T(id.wrap) << id.canonical.z) + T(id.canonical.x)
		extent := T(mln_style.EXTENT)
		return (column * extent) << shift, (T(id.canonical.y) * extent) << shift, shift
	}
	left, top, shift := place(tile, zoom)
	min_x, min_y := T(bounds[0]) << shift, T(bounds[1]) << shift
	max_x, max_y := T(bounds[2]) << shift, T(bounds[3]) << shift
	other_left, other_top, other_shift := place(other, zoom)
	other_extent := T(mln_style.EXTENT) << other_shift
	return(
		left + min_x < other_left + other_extent &&
		other_left < left + max_x &&
		top + min_y < other_top + other_extent &&
		other_top < top + max_y \
	)
}

// Where a tile's contents keep what they show a layer. The frame's found
// tiles keep it for layers of every type in one list, so a place of one
// type's inputs can reach another's `input_find_at`, which asserts that it
// doesn't.
@(private)
View_Place :: union #no_nil {
	// The layer's place among the layers of the tile's layout.
	int,
	View_Place_Own,
}

// The tile's own contents, a raster or raster-dem tile's or an image source's
// image, which every layer of its source draws.
@(private)
View_Place_Own :: struct {}

// What a layer draws of a frame's tile: the tile, the bucket or contents it
// shows the layer, and the generations of their mask or mesh and of their
// DEM's border. It changes whenever the layer's draws of the tile would.
@(private)
Tile_Stamp :: struct {
	tile:        Overscaled_Tile_ID,
	// Original source tile wrap before drape re-wrapping; placement state in
	// drape draws can fall back to this wrap when the drawing wrap has none.
	source_wrap: i16,
	bucket:      Maybe(Simple_Identity),
	generations: [2]u64,
	// Whether the source tile is fading, as a child tile with no bucket of its
	// own may be.
	fading:      bool,
}

// A layer's tile of a frame, as the frame's update found it: its index among
// its source's render tiles, and where what it shows the layer is in its
// contents (`input_find_find`).
@(private)
Found_Tile :: struct {
	tile: int,
	view: Maybe(View_Place),
}

// A render tile of a frame, with what it holds for a layer whose type draws
// from the input `I` (whose `data` field has the type of what a tile holds) and
// the world copy the layer draws it in. A copyable view, passed by value.
// Borrowed: valid until the frame ends.
Frame_Tile :: struct($I: typeid) {
	tile: ^Render_Tile, // Borrowed: valid until the frame ends.
	// The world copy the layer draws the tile in: its own, but in a drape
	// one by the drape's.
	wrap: i16,
	data: Maybe(intrinsics.type_field_type(I, "data")),
	fade: Maybe(Tile_Tile_Fade(I)),
}

// How a frame's tile fades in, from its parent's image or from nothing, or
// out to the parent's image, as its parent replaces it, for a layer whose type
// draws from the input `I` and that fades tiles (`Layer_Type.tile_fade`). A
// copyable view, passed by value.
Tile_Tile_Fade :: struct($I: typeid) {
	parent:  Maybe(Tile_Tile_Fade_Parent(I)),
	elapsed: time.Duration,
	fade_in: bool,
}

// The tile above a fading tile: its id, and what it holds for the layer.
Tile_Tile_Fade_Parent :: struct($I: typeid) {
	tile_id:   Overscaled_Tile_ID,
	tile_data: intrinsics.type_field_type(I, "data"),
}

// The loaded tile above the tile, whose image it blends with, and what that
// holds for the layer; `ok` is false for a tile that fades in over what is
// under it.
@(require_results)
tile_tile_fade_parent :: proc(
	self: Tile_Tile_Fade($I),
) -> (
	id: Overscaled_Tile_ID,
	data: intrinsics.type_field_type(I, "data"),
	ok: bool,
) {
	parent := self.parent.? or_return
	return parent.tile_id, parent.tile_data, true
}

// How much of the tile shows at the frame's time, from 0 to 1, for a layer
// that fades tiles over `duration`: of its own image rather than its parent's
// where it has a parent, and otherwise its opacity.
@(require_results)
tile_tile_fade_shown :: proc(self: Tile_Tile_Fade($I), duration: time.Duration) -> f32 {
	done :=
		f32(1.0) if duration == 0 else support.min_num(support.duration_as_secs_f32(self.elapsed) / support.duration_as_secs_f32(duration), 1.0)
	return done if self.fade_in else 1.0 - done
}

// The tile `tile` holding nothing for the layer, without a fade.
@(private, require_results)
frame_tile_empty :: proc($I: typeid, tile: ^Render_Tile) -> Frame_Tile(I) {
	return {tile = tile, wrap = tile.id.wrap}
}

// The tile `tile`, which shows `content`, as the layer `layer_id` sees it, and
// where it found what the tile holds for the layer.
@(private, require_results)
frame_tile_find :: proc(
	$I: typeid,
	tile: ^Render_Tile,
	content: Maybe(Tile_Content),
	layer_id: string,
) -> (
	frame_tile: Frame_Tile(I),
	view: Maybe(View_Place),
) {
	frame_tile = {
		tile = tile,
		wrap = tile.id.wrap,
	}
	if content_, ok := content.?; ok {
		if data, place, found := input_find_find(I, content_, layer_id); found {
			frame_tile.data = data
			view = place
		}
	}
	return frame_tile, view
}

// The tile `tile`, which shows `content`, as the layer `layer_id` sees it,
// with what it holds for the layer at `view` in `content`, where
// `frame_tile_find` found it.
@(private, require_results)
frame_tile_at :: proc(
	$I: typeid,
	tile: ^Render_Tile,
	content: Maybe(Tile_Content),
	layer_id: string,
	view: Maybe(View_Place),
) -> Frame_Tile(I) {
	frame_tile := Frame_Tile(I) {
		tile = tile,
		wrap = tile.id.wrap,
	}
	content_, has_content := content.?
	place, has_place := view.?
	if has_content && has_place {
		if data, ok := input_find_at(I, content_, place); ok {
			assert(input_find_is_for(I, data, layer_id), "a layer found at another's place")
			frame_tile.data = data
		}
	}
	assert((frame_tile.data != nil) == has_place, "a tile's contents changed since the frame's update")
	return frame_tile
}

// The tile, which fades as `fade` says.
@(private, require_results)
frame_tile_with_fade :: proc(self: Frame_Tile($I), fade: Maybe(Tile_Tile_Fade(I))) -> Frame_Tile(I) {
	frame_tile := self
	frame_tile.fade = fade
	return frame_tile
}

// The tile, drawn in the world copy `wrap`.
@(private, require_results)
frame_tile_in_copy :: proc(self: Frame_Tile($I), wrap: i16) -> Frame_Tile(I) {
	frame_tile := self
	frame_tile.wrap = wrap
	return frame_tile
}

// What the layer's value of the tile is made from, if the tile holds anything
// for the layer (`tile_content_stamp`).
@(private)
frame_tile_made_from :: proc(self: Frame_Tile($I)) -> Maybe(Made_From) {
	if data, ok := self.data.?; ok {
		return input_find_made_from(I, data, &self.tile.mask)
	}
	return nil
}

// `data`, if it was laid out to draw in `pass`.
frame_tile_data_for_pass :: proc(
	self: Frame_Tile($I),
	pass: Pass,
) -> (
	data: intrinsics.type_field_type(I, "data"),
	ok: bool,
) {
	data = self.data.? or_return
	if pass not_in input_find_passes(I, data) {
		return {}, false
	}
	return data, true
}

// `data`, if it was laid out to draw in any of `passes`.
frame_tile_data_for_any_pass :: proc(
	self: Frame_Tile($I),
	passes: Passes,
) -> (
	data: intrinsics.type_field_type(I, "data"),
	ok: bool,
) {
	data = self.data.? or_return
	if input_find_passes(I, data) & passes == {} {
		return {}, false
	}
	return data, true
}

// The tile's id.
@(require_results)
frame_tile_id :: proc(self: Frame_Tile($I)) -> Overscaled_Tile_ID {
	return render_tile_overscaled_tile_id(self.tile)
}

// Whether only the sun sees the tile, so that a layer draws it into the shadow
// map alone.
@(require_results)
frame_tile_shadow_only :: proc(self: Frame_Tile($I)) -> bool {
	return self.tile.shadow_only
}

// The id that the layer draws the tile under: its own, but in a drape in the
// world copy the drape draws it in.
@(require_results)
frame_tile_draw_id :: proc(self: Frame_Tile($I)) -> Overscaled_Tile_ID {
	id := frame_tile_id(self)
	id.wrap = self.wrap
	return id
}

// The tile's shader block of its projection in `frame`, without a translation,
// as `tile_projection_ubo` gives it for `TILE_TRANSFORM_NONE`. The map's frame
// has it from the tile, and doesn't look for it.
@(require_results)
frame_tile_projection_ubo :: proc(self: Frame_Tile($I), frame: ^Layer_Frame) -> mln_gfx.Projection_UBO {
	if ubo, made := self.tile.projection_ubo.?;
	   made && self.wrap == self.tile.id.wrap && !layer_frame_is_drape(frame) {
		return ubo
	}
	return tile_projection_ubo(overscaled_tile_id_to_unwrapped(frame_tile_draw_id(self)), frame, TILE_TRANSFORM_NONE)
}
