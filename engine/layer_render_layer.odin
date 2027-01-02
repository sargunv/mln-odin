package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// A render layer is the renderer's side of a style layer: its type's layer
// (`Layer_Type`), whose hooks see the frame's tiles and what they hold for
// the type (the input marker), and what the engine keeps of it around them
// (`Hosted`): its base, its values of its type, its value of each tile it
// draws and its draws. `Render_Layer` is what the engine does with a render
// layer of any type. The orchestrator owns the render layers, in the
// style's order.

// A layer's bucket in a layout, which the layers of its layout group
// share, with the layer's values it was laid out with, whichever the
// layer's type.
@(private)
Erased_Layer_Bucket :: struct {
	bucket:       ^Erased_Bucket, // Borrowed: valid while the layout's contents live.
	// The index of the bucket among the layout's buckets.
	bucket_index: int,
	// The values of the layer that the bucket was laid out with.
	layer:        ^Erased_Evaluated_Layer, // Borrowed: valid while the layout's contents live.
}

// A source's render tiles in a frame, with what each of them shows, and
// the tiles that the frame's updates of the layers found
// (`Layer_Update_Parameters.found`), as the engine sees them. A copyable view,
// passed by value. Borrowed: valid until the frame's tiles or its found tiles
// change.
@(private)
Frame_Source_Tiles :: struct {
	tiles:     []Render_Tile,
	// What each of `tiles` shows, at its index.
	contents:  []Maybe(Tile_Content),
	found:     []Found_Tile,
	// Uncovered ideal regions overlapping a rendered ancestor, sorted by id.
	occluders: []Unwrapped_Tile_ID,
}

// The world copies that a tile of the copy `own` may overlap `tile` in, from
// `first` on: on Mercator its own; on the `globe`, any of `tile`'s and the
// copies either side (none where those are past an `i16`).
@(private = "file")
candidate_wraps :: proc(own: i16, tile: Unwrapped_Tile_ID, globe: bool) -> (first: i16, count: int) {
	if !globe {
		return own, 1
	}
	first = tile.wrap - 1
	last := tile.wrap + 1
	return first, max(int(last) - int(first) + 1, 0)
}

// `frame_source_tiles_overlapping_occluders`'s iterator. Borrows the frame's
// tiles.
@(private)
Frame_Source_Tiles_Overlapping_Occluders_Iter :: struct {
	occluders: []Unwrapped_Tile_ID, // Borrowed: valid until the frame's tiles change.
	tile:      Unwrapped_Tile_ID,
	globe:     bool,
	// The occluder the iteration is at.
	index:     int,
	// How many of the world copies of `occluders[index]` it has tried.
	copy:      int,
}

// Uncovered ideal regions that overlap `tile`, each in the world copy
// that overlaps it.
@(private)
frame_source_tiles_overlapping_occluders :: proc(
	self: Frame_Source_Tiles,
	tile: Unwrapped_Tile_ID,
	globe: bool,
) -> Frame_Source_Tiles_Overlapping_Occluders_Iter {
	return {occluders = self.occluders, tile = tile, globe = globe}
}

// The next region that overlaps the tile.
@(private)
frame_source_tiles_overlapping_occluders_next :: proc(
	it: ^Frame_Source_Tiles_Overlapping_Occluders_Iter,
) -> (
	occluder: Unwrapped_Tile_ID,
	ok: bool,
) {
	for it.index < len(it.occluders) {
		occ := it.occluders[it.index]
		first, copies := candidate_wraps(occ.wrap, it.tile, it.globe)
		for it.copy < copies {
			copy_ := Unwrapped_Tile_ID{first + i16(it.copy), occ.canonical}
			it.copy += 1
			if overlaps(copy_, TILE_BOUNDS, it.tile) {
				return copy_, true
			}
		}
		it.index += 1
		it.copy = 0
	}
	return {}, false
}

// What the tile at `index` shows.
@(private)
frame_source_tiles_content :: proc(self: Frame_Source_Tiles, index: int) -> Maybe(Tile_Content) {
	if index < 0 || index >= len(self.contents) {
		return nil
	}
	return self.contents[index]
}

// The render tile at `index`, or nil. Borrowed: valid until the frame's tiles
// change.
@(private)
frame_source_tiles_tile :: proc(self: Frame_Source_Tiles, index: int) -> ^Render_Tile {
	if index < 0 || index >= len(self.tiles) {
		return nil
	}
	return &self.tiles[index]
}

// The tiles at the indexes of `order`, in that order, as the layer `layer_id`
// of a type that draws from the input `I` sees them, each with what it shows
// the layer, found by the layer's id. `found` keeps where. None, and nothing in
// `found`, when no tile in `order` holds data or an active fade for the layer.
// Returns memory from `allocator`.
@(private = "file")
frame_source_tiles_find :: proc(
	self: Frame_Source_Tiles,
	$I: typeid,
	order: []int,
	layer_id: string,
	found: ^[dynamic]Found_Tile,
	allocator := context.temp_allocator,
) -> []Frame_Tile(I) {
	first_active := -1
	first_tile: Frame_Tile(I)
	first_view: Maybe(View_Place)
	for index, position in order {
		tile := frame_source_tiles_tile(self, index)
		if tile == nil {
			continue
		}
		frame_tile, view := frame_tile_find(I, tile, frame_source_tiles_content(self, index), layer_id)
		if view != nil || tile.fade != nil {
			first_active, first_tile, first_view = position, frame_tile, view
			break
		}
	}
	if first_active < 0 {
		return nil
	}
	tiles := make([dynamic]Frame_Tile(I), 0, len(order), allocator)
	for index, position in order {
		tile := frame_source_tiles_tile(self, index)
		if tile == nil {
			continue
		}
		frame_tile: Frame_Tile(I)
		view: Maybe(View_Place)
		switch {
		case position < first_active:
			frame_tile = frame_tile_empty(I, tile)
		case position == first_active:
			frame_tile, view = first_tile, first_view
		case:
			frame_tile, view = frame_tile_find(I, tile, frame_source_tiles_content(self, index), layer_id)
		}
		append(&tiles, frame_tile_with_fade(frame_tile, frame_source_tiles_fade(self, I, tile, layer_id)))
		append(found, Found_Tile{tile = index, view = view})
	}
	return tiles[:]
}

// `frame_source_tiles_find` for a layer whose update doesn't want the tiles:
// adds to `found` what it adds, and returns the passes that what the tiles hold
// for the layer was laid out for, and the tiles' ids. Returns memory from
// `allocator`.
@(private = "file", require_results)
frame_source_tiles_find_ids :: proc(
	self: Frame_Source_Tiles,
	$I: typeid,
	order: []int,
	layer_id: string,
	found: ^[dynamic]Found_Tile,
	allocator := context.temp_allocator,
) -> (
	ids: []Overscaled_Tile_ID,
	passes: Passes,
) {
	start := len(found)
	active := false
	ids_ := make([dynamic]Overscaled_Tile_ID, 0, len(order), allocator)
	for index in order {
		tile := frame_source_tiles_tile(self, index)
		if tile == nil {
			continue
		}
		view: Maybe(View_Place)
		if content, has_content := frame_source_tiles_content(self, index).?; has_content {
			if data, place, holds := input_find_find(I, content, layer_id); holds {
				passes |= input_find_passes(I, data)
				view = place
			}
		}
		active ||= view != nil || tile.fade != nil
		append(found, Found_Tile{tile = index, view = view})
		append(&ids_, render_tile_overscaled_tile_id(tile))
	}
	if !active {
		resize(found, start)
		return nil, {}
	}
	return ids_[:], passes
}

// The found tiles at `found`, a range of them; none for a range past them.
@(private)
frame_source_tiles_found :: proc(self: Frame_Source_Tiles, found: support.Range(int)) -> []Found_Tile {
	if found.start < 0 || found.start > found.end || found.end > len(self.found) {
		return nil
	}
	return self.found[found.start:found.end]
}

// The tiles of `found`, as `frame_source_tiles_find` found them for the layer
// `layer_id`, whose type draws from the input `I`, in the same frame. Returns
// memory from `allocator`.
@(private)
frame_source_tiles_at :: proc(
	self: Frame_Source_Tiles,
	$I: typeid,
	found: []Found_Tile,
	layer_id: string,
	allocator := context.temp_allocator,
) -> []Frame_Tile(I) {
	tiles := make([dynamic]Frame_Tile(I), 0, len(found), allocator)
	for item in found {
		render_tile := frame_source_tiles_tile(self, item.tile)
		assert(render_tile != nil, "a tile found past the frame's render tiles")
		if render_tile == nil {
			continue
		}
		frame_tile := frame_tile_at(I, render_tile, frame_source_tiles_content(self, item.tile), layer_id, item.view)
		if render_tile.fade != nil {
			frame_tile = frame_tile_with_fade(frame_tile, frame_source_tiles_fade(self, I, render_tile, layer_id))
		}
		append(&tiles, frame_tile)
	}
	return tiles[:]
}

// How `tile` fades for the layer `layer_id`, whose type draws from the input
// `I`, with what its parent holds for the layer.
@(private = "file")
frame_source_tiles_fade :: proc(
	self: Frame_Source_Tiles,
	$I: typeid,
	tile: ^Render_Tile,
	layer_id: string,
) -> Maybe(Tile_Tile_Fade(I)) {
	fade, fades := tile.fade.?
	if !fades {
		return nil
	}
	parent: Maybe(Tile_Tile_Fade_Parent(I))
	if index, has_parent := fade.parent.?; has_parent {
		if above := frame_source_tiles_tile(self, index); above != nil {
			parent_tile, _ := frame_tile_find(I, above, frame_source_tiles_content(self, index), layer_id)
			if data, ok := parent_tile.data.?; ok {
				parent = Tile_Tile_Fade_Parent(I) {
					tile_id   = render_tile_overscaled_tile_id(above),
					tile_data = data,
				}
			}
		}
	}
	return Tile_Tile_Fade(I){parent = parent, elapsed = fade.elapsed, fade_in = fade.fade_in}
}

// The tiles of the found tiles at `found`, as `frame_source_tiles_at` gives
// them, that overlap `tile` (what they show covers part of it), each in the
// world copy that does: on Mercator their own, so those of `tile`'s copy; on
// the `globe`, which has no copies, whatever their copy, one by `tile`'s. A
// drape of `tile` draws each in that copy (`frame_tile_draw_id`). Returns
// memory from `allocator`.
@(private)
frame_source_tiles_overlapping :: proc(
	self: Frame_Source_Tiles,
	$I: typeid,
	found: support.Range(int),
	layer_id: string,
	tile: Unwrapped_Tile_ID,
	globe: bool,
	allocator := context.temp_allocator,
) -> []Frame_Tile(I) {
	found_ := frame_source_tiles_found(self, found)
	tiles := make([dynamic]Frame_Tile(I), 0, len(found_), allocator)
	it := frame_source_tiles_overlaps(self, found_, tile, globe)
	for item, render_tile, wrap in frame_source_tiles_overlaps_next(&it) {
		frame_tile := frame_tile_at(I, render_tile, frame_source_tiles_content(self, item.tile), layer_id, item.view)
		append(&tiles, frame_tile_in_copy(frame_tile, wrap))
	}
	return tiles[:]
}

// `frame_source_tiles_stamps`'s iterator: the overlapping tiles, then the
// overlapping occluders. Borrows the frame's tiles.
@(private)
Frame_Source_Tiles_Stamps_Iter :: struct {
	overlaps:  Frame_Source_Tiles_Overlaps_Iter,
	occluders: Frame_Source_Tiles_Overlapping_Occluders_Iter,
}

// What a layer draws of the tiles that `frame_source_tiles_overlapping` gives,
// in its order, under the ids it draws them in. A tile's mask counts only where
// it overlaps `tile`, so that a distant sub-tile's change doesn't change the
// key of a drape. A tile that draws nothing there has no stamp.
@(private)
frame_source_tiles_stamps :: proc(
	self: Frame_Source_Tiles,
	found: support.Range(int),
	tile: Unwrapped_Tile_ID,
	globe: bool,
) -> Frame_Source_Tiles_Stamps_Iter {
	found_ := frame_source_tiles_found(self, found)
	return {
		overlaps = frame_source_tiles_overlaps(self, found_, tile, globe),
		occluders = frame_source_tiles_overlapping_occluders(self, tile, globe),
	}
}

// The next stamp.
@(private)
frame_source_tiles_stamps_next :: proc(it: ^Frame_Source_Tiles_Stamps_Iter) -> (stamp: Tile_Stamp, ok: bool) {
	for found, render_tile, wrap in frame_source_tiles_overlaps_next(&it.overlaps) {
		mask := render_tile.mask
		if !tile_mask_is_whole(&mask) && render_tile.fade == nil {
			mask = restrict_mask_to_drape(
				render_tile.id.canonical,
				&render_tile.mask,
				it.overlaps.tile.canonical,
			) or_continue
		}
		stamp.tile = render_tile_overscaled_tile_id(render_tile)
		stamp.tile.wrap = wrap
		stamp.source_wrap = render_tile.id.wrap
		stamp.fading = render_tile.fade != nil
		content, has_content := frame_source_tiles_content(it.overlaps.tiles, found.tile).?
		place, has_place := found.view.?
		if has_content && has_place {
			if from, stamped := tile_content_stamp(content, place, &mask).?; stamped {
				stamp.bucket = from.id
				stamp.generations = from.generations
			}
		}
		return stamp, true
	}
	occ := frame_source_tiles_overlapping_occluders_next(&it.occluders) or_return
	return {tile = unwrapped_tile_id_overscale_to(occ, occ.canonical.z), source_wrap = occ.wrap}, true
}

// The parts of `mask`, a mask of `tile`, that overlap `drape`: whole where one of
// them covers all of it, and false where none does. Returns temp memory.
@(private = "file", require_results)
restrict_mask_to_drape :: proc(
	tile: mln_style.Canonical_Tile_ID,
	mask: ^Tile_Mask,
	drape: mln_style.Canonical_Tile_ID,
) -> (
	restricted: Tile_Mask,
	ok: bool,
) {
	if tile_mask_is_whole(mask) {
		return Tile_Mask_Whole{}, true
	}
	overlapping := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for part in tile_mask_parts(mask) {
		z := int(tile.z) + int(part.z)
		if z > 31 {
			continue
		}
		covered := mln_style.Canonical_Tile_ID {
			z = u8(z),
			x = (tile.x << part.z) + part.x,
			y = (tile.y << part.z) + part.y,
		}
		if covered.z <= drape.z {
			if mln_style.canonical_tile_id_scaled_to(drape, covered.z) == covered {
				return Tile_Mask_Whole{}, true
			}
		} else if mln_style.canonical_tile_id_is_child_of(covered, drape) {
			append(&overlapping, part)
		}
	}
	if len(overlapping) == 0 {
		return {}, false
	}
	return tile_mask_from_parts(overlapping), true
}

// `frame_source_tiles_overlaps`'s iterator. Borrows the frame's tiles.
@(private)
Frame_Source_Tiles_Overlaps_Iter :: struct {
	tiles: Frame_Source_Tiles,
	found: []Found_Tile, // Borrowed: valid until the frame's found tiles change.
	tile:  Unwrapped_Tile_ID,
	globe: bool,
	// The found tile the iteration is at.
	index: int,
	// How many of the world copies of `found[index]` it has tried.
	copy:  int,
}

// The tiles of `found` that overlap `tile`, with their render tiles and
// the world copies they overlap it in: on Mercator their own; on the
// `globe`, any of `tile`'s and the copies either side, which an image
// source's image that crosses the antimeridian reaches into.
@(private)
frame_source_tiles_overlaps :: proc(
	self: Frame_Source_Tiles,
	found: []Found_Tile,
	tile: Unwrapped_Tile_ID,
	globe: bool,
) -> Frame_Source_Tiles_Overlaps_Iter {
	return {tiles = self, found = found, tile = tile, globe = globe}
}

// The next overlapping tile, in the copy `wrap`. Borrowed: valid until the
// frame's tiles change.
@(private)
frame_source_tiles_overlaps_next :: proc(
	it: ^Frame_Source_Tiles_Overlaps_Iter,
) -> (
	found: ^Found_Tile,
	render_tile: ^Render_Tile,
	wrap: i16,
	ok: bool,
) {
	for it.index < len(it.found) {
		item := &it.found[it.index]
		if above := frame_source_tiles_tile(it.tiles, item.tile); above != nil {
			bounds := TILE_BOUNDS
			if content, has_content := frame_source_tiles_content(it.tiles, item.tile).?; has_content {
				bounds = tile_content_bounds(content)
			}
			canonical := above.id.canonical
			first, copies := candidate_wraps(above.id.wrap, it.tile, it.globe)
			for it.copy < copies {
				candidate := first + i16(it.copy)
				it.copy += 1
				if overlaps(Unwrapped_Tile_ID{candidate, canonical}, bounds, it.tile) {
					return item, above, candidate, true
				}
			}
		}
		it.index += 1
		it.copy = 0
	}
	return nil, nil, 0, false
}

// What a layer reads in the frame's update, besides its tiles. Stack-built;
// its pointers and slices are borrowed: valid until the layer's update
// returns.
@(private)
Layer_Update_Parameters :: struct {
	// The frame's camera.
	view:              ^View,
	// The update the frame draws.
	update_parameters: ^Update_Parameters,
	// The layer's source, nil for a layer without one or a source type
	// the renderer has no render source for.
	source:            ^Render_Source,
	// Which tiles of the layer's source the store has.
	stored:            Stored_Tiles,
	// Whether layers keep their values of tiles that leave the frame: on a
	// map whose camera moves, and that keeps the tiles themselves.
	retain_offscreen:  bool,
	// What each of the source's render tiles shows, at its index.
	contents:          []Maybe(Tile_Content),
	// Uncovered ideal regions overlapping a rendered ancestor, sorted by id.
	occluders:         []Unwrapped_Tile_ID,
	// The images of the style.
	images:            ^Image_Store,
	// The shared texture atlas for packing layer-owned pattern images.
	atlas:             ^Dynamic_Texture_Atlas,
	// Per-layer-type placement participants holding the latest committed
	// placement state for each world copy.
	placements:        ^Placements,
	// The tiles of the frame's layers, as their updates find them, which
	// the update adds the layer's to: those the encode draws.
	found:             ^[dynamic]Found_Tile,
}

// Tells a layer which tiles of its source the store has. It isn't the
// `Source_Tiles` itself, whose type would then be in a cycle with the layer's. The
// zero value is of no source with tiles.
@(private)
Stored_Tiles :: struct {
	// `Source_Tiles.removals`.
	removals: u64,
	has:      support.Closure(proc(env: rawptr, id: Data_Tile_ID) -> bool),
}

// Drops the values that `tiles` keeps of tiles off screen which the store no
// longer has. `removals` is the source's `Source_Tiles.removals` at the last
// call.
@(private)
layer_update_parameters_prune_offscreen :: proc(self: ^Layer_Update_Parameters, tiles: ^Tile_Map($T), removals: ^u64) {
	if len(tiles.offscreen) == 0 || self.stored.has.call == nil || self.stored.removals == removals^ {
		return
	}
	removals^ = self.stored.removals
	tile_map_retain_offscreen(tiles, proc(tile_id: Overscaled_Tile_ID, stored: ^Stored_Tiles) -> bool {
			return stored.has.call(stored.has.env, overscaled_tile_id_data_id(tile_id))
		}, &self.stored)
}

// Shared read-only frame stores passed into layer draw updates. A copyable
// view, passed by value. Borrowed: valid until the frame's encode ends.
@(private)
Frame_Stores :: struct {
	images:     ^Image_Store,
	atlas:      ^Dynamic_Texture_Atlas,
	placements: ^Placements,
}

// The source's tiles, and their indexes in `order`, with the tiles that only the
// sun sees if the layer casts a shadow, as `casters` says; `ok` is false for a layer
// without a source. Borrowed: valid until the source updates.
@(private, require_results)
layer_update_parameters_tiles :: proc(
	self: ^Layer_Update_Parameters,
	order: Tile_Order,
	casters: bool,
) -> (
	tiles: Frame_Source_Tiles,
	indexes: []int,
	ok: bool,
) {
	source := self.source
	if source == nil {
		return {}, nil, false
	}
	return {tiles = render_source_render_tiles(source), contents = self.contents, occluders = self.occluders},
		render_source_tile_order(source, order, casters),
		true
}

// What every render layer has, whatever its type. Free it with
// `render_layer_base_destroy`.
@(private)
Render_Layer_Base :: struct {
	evaluated_properties: ^Erased_Evaluated_Layer, // Strong.
	style:                ^mln_style.Erased_Layer_Style, // Strong.
	passes:               Passes,
	// What the layer's last evaluation said of how it draws.
	evaluation:           Evaluation,
	style_dependencies:   mln_style.Dependencies,
	// Whether the frame draws the layer.
	is_renderable:        bool,
	// The projection variant this layer's draws are built with.
	projection_variant:   mln_gfx.Projection_Variant,
	// The shared target that the frame's draws of the layer draw into
	// instead of the map, if any.
	route:                Maybe(int),
	// Whether this layer draws its source layer's vertex heights this frame.
	raised:               bool,
	// Whether a volume later in the style needs this raised layer's depth.
	writes_late_depth:    bool,
	// Where the tiles the layer's update found are among the frame's
	// (`Layer_Update_Parameters.found`).
	found:                support.Range(int),
	// Per-frame conservative `(min, max)` content elevation bounds in meters
	// relative to ground, optionally reported by a layer during its update
	// (for example once decoded draw resources such as 3D models are loaded).
	elevation_bounds:     [2]f32,
	// The sprite plugins' images that the layer asks for outside its tiles'
	// layouts.
	image_dependencies:   Image_Dependencies, // Owned.
}

@(private)
render_layer_base_destroy :: proc(self: ^Render_Layer_Base) {
	erased_evaluated_layer_release(self.evaluated_properties)
	mln_style.erased_layer_style_release(self.style)
	image_dependencies_destroy(&self.image_dependencies)
	self^ = {}
}

@(private)
render_layer_base_set_found :: proc(self: ^Render_Layer_Base, found: support.Range(int)) {
	self.found = found
}

// The base of a layer whose values are `properties`, one strong reference
// that the base takes, before its first evaluation. What it comes to keep is from
// `allocator`. Free it with `render_layer_base_destroy`.
@(private)
render_layer_base_make :: proc(
	properties: ^Erased_Evaluated_Layer,
	allocator := context.allocator,
) -> Render_Layer_Base {
	return {
		evaluated_properties = properties,
		style = erased_evaluated_layer_shared_style(properties),
		image_dependencies = make(Image_Dependencies, allocator),
	}
}

// A layer's values of its style half `S` (a style layer marker, see
// `mln_style.Style_Layer_Type_Type`): its style, its paint values in
// transition, and their evaluation for the last frame. Free it with
// `layer_values_destroy`.
Layer_Values :: struct($S: typeid) {
	style:         ^mln_style.Layer_Style(S), // Strong.
	// Owned.
	transitioning: intrinsics.type_field_type(S, "transitioning"),
	evaluated:     ^Evaluated_Layer(S), // Strong.
}

// `allocator` is the one that the paint values in transition came from.
layer_values_destroy :: proc(self: ^Layer_Values($S), allocator := context.allocator) {
	if self.style != nil {
		// The style's table outlives the style.
		type := self.style.type
		support.arc_release(self.style)
		if type.paint_set.destroy_transitioning != nil {
			type.paint_set.destroy_transitioning(&self.transitioning, allocator)
		}
	}
	support.arc_release(self.evaluated)
	self^ = {}
}

// The combined dependencies of the paint values in transition
// `self.transitioning`.
@(private = "file")
layer_values_dependencies :: proc(self: ^Layer_Values($S)) -> mln_style.Dependencies {
	dependencies := self.style.type.paint_set.dependencies
	return dependencies(&self.transitioning) if dependencies != nil else {}
}

// The paint values that the layer's transitions go between, where they aren't
// those of `style`: see `Style_Layer_Type_Type.paint_for_evaluation`. Free it
// with the type's `destroy_paint` if `changed`.
@(private = "file", require_results)
layer_paint_for_evaluation :: proc(
	style: ^mln_style.Layer_Style($S),
) -> (
	paint: intrinsics.type_field_type(S, "paint"),
	changed: bool,
) {
	if style.type.paint_for_evaluation == nil {
		return
	}
	return style.type.paint_for_evaluation(style)
}

// The values of the layer `style` of `layer_type`, before any
// transition, and the base of a render layer that holds them. Takes ownership
// of one strong reference to each. Returns memory from `allocator`, which must
// be the `context.allocator` that the values are later evaluated and freed
// with; free them with `render_layer_base_destroy` and `layer_values_destroy`.
@(private)
layer_values_make :: proc(
	style: ^mln_style.Layer_Style($S),
	layer_type: ^Erased_Layer_Type,
	allocator := context.allocator,
) -> (
	base: Render_Layer_Base,
	values: Layer_Values(S),
) {
	context.allocator = allocator
	if untransitioned := style.type.paint_set.untransitioned; untransitioned != nil {
		paint, changed := layer_paint_for_evaluation(style)
		values.transitioning = untransitioned(&paint if changed else &style.paint)
		if changed {
			style.type.destroy_paint(&paint)
		}
	}
	values.evaluated = evaluated_layer_create(support.arc_clone(style), layer_type)
	base = render_layer_base_make(erased_evaluated_layer_retain(&values.evaluated.erased_evaluated_layer))
	values.style = style
	base.style_dependencies = layer_values_dependencies(&values)
	return base, values
}

// The paint values evaluated for a frame, copying from the last
// evaluation each value that can't have changed, with the frame's
// cross-fade where the type `crossfades`, and no render passes yet. A new
// block from `allocator` with one strong reference, which the caller may still
// change; release it with `support.arc_release`.
@(private)
layer_values_evaluate :: proc(
	self: ^Layer_Values($S),
	parameters: ^mln_style.Property_Evaluation_Parameters,
	crossfades: bool,
	allocator := context.allocator,
) -> ^Evaluated_Layer(S) {
	context.allocator = allocator
	paint: intrinsics.type_field_type(Evaluated_Layer(S), "paint")
	if evaluate := self.style.type.paint_set.evaluate_with_previous; evaluate != nil {
		paint = evaluate(&self.transitioning, parameters, &self.evaluated.paint)
	}
	layer_type := erased_layer_type_retain(self.evaluated.layer_type)
	evaluated := evaluated_layer_with_paint(support.arc_clone(self.style), paint, layer_type)
	if crossfades {
		evaluated.crossfade = mln_style.property_evaluation_parameters_crossfade_parameters(parameters)
	}
	return evaluated
}

// Makes `evaluated` the layer's values, drawing in `base`'s passes. Takes
// ownership of the reference, which must be the only one. `self` is a
// `Layer_Values` or a `Dynamic_Layer_Values`.
@(private)
layer_values_set_evaluated :: proc(self: ^$V, base: ^Render_Layer_Base, evaluated: ^$E) {
	evaluated.render_passes = base.passes
	support.arc_release(self.evaluated)
	self.evaluated = evaluated
	erased_evaluated_layer_release(base.evaluated_properties)
	base.evaluated_properties = erased_evaluated_layer_retain(&evaluated.erased_evaluated_layer)
}

// Per-frame placement parameters for a dynamic layer whose
// `participates_in_placement` is `true`.
//
// Start from `DYNAMIC_PLACEMENT_PARAMS_DEFAULT`, not from the zero value.
Dynamic_Placement_Params :: struct {
	overlap:          Overlap,
	ignore_placement: bool,
	pitch_with_map:   bool,
	rotate_with_map:  bool,
	translate_px:     [2]f32,
	translate_anchor: mln_style.Translate_Anchor_Type,
	box_scale:        f32,
}

DYNAMIC_PLACEMENT_PARAMS_DEFAULT :: Dynamic_Placement_Params {
	overlap          = .Never,
	translate_px     = {0.0, 0.0},
	translate_anchor = .Map,
	box_scale        = 1.0,
}

// What a layer's evaluation says of how it draws with its values.
Evaluation :: struct {
	// Whether the layer draws anything.
	draws:                      bool,
	// Whether the layer may draw in the opaque pass, which the frame draws
	// front to back before it blends the rest.
	opaque:                     bool,
	// The one solid color the layer is, which the frame clears to instead
	// of drawing the layer when it is the style's bottom layer.
	solid:                      Maybe(mln_style.Color),
	// Whether the layer draws a drape by the map's bearing: something of
	// it is anchored to the viewport.
	drapes_by_bearing:          bool,
	// Whether the layer draws a drape by the map's zoom beyond its evaluated
	// paint properties (e.g. screen-space line widths, patterns, or
	// translations).
	drapes_by_zoom:             bool,
	// Whether a layer of a `Layer_Type` that stands on terrain (the
	// `Render_Layer_Ground_Depth` of `On_Terrain`) also draws onto the ground
	// under it. Over terrain, the engine then also prepares it for each drape
	// of the draped layers under it (`layer_frame_is_drape`), where it draws
	// over them, flat, by its `drapes_by_bearing` and `drapes_by_zoom`.
	draws_on_ground:            bool,
	// `Repaint_Now`, or when the layer changes next on its own (in
	// continuous mode): `Repaint_At`, where the map schedules a repaint.
	repaint:                    Repaint,
	// Whether the layer draws the shapes the frame's placement tested
	// (`Layer_Frame.collision_shapes`): the placement records them
	// while a layer the frame draws reads them.
	reads_collision_shapes:     bool,
	// How the layer blends with what is drawn below it. For a `Layer_Type`, the
	// engine sets this from its style.
	blend:                      mln_style.Layer_Blend_Type,
	// Placement parameters for a placing dynamic layer (nil skips
	// placement for this frame).
	placement:                  Maybe(Dynamic_Placement_Params),
	// The layer's lowest constant or zoom-evaluated elevation in meters (0 or
	// negative), used to extend the far plane below ground.
	min_elevation:              f32,
	// The layer's highest constant or zoom-evaluated elevation in meters (0 or
	// positive), used to bound the shadow volume when a camera-only height
	// expression exceeds a tile's layout-zoom estimate.
	max_elevation:              f32,
	// Whether the layer's tile buckets may hold data-driven elevations below
	// 0 m (`Bucket_Type.min_elevation`).
	min_elevation_from_buckets: bool,
	// Whether the layer casts directional shadows into the frame's shadow map
	// when `light.shadow-intensity > 0`.
	casts_shadow:               bool,
	// Explicit layer lighting mix in `[0, 1]`, or nil to inherit
	// `light.org.maplibre.mlnrs:ground-lighting-mix` for draped ground layers.
	lighting_mix:               Maybe(f32),
	// Whether the layer changed something that it evaluates apart from its paint
	// values, such as a color ramp: the engine then takes the values as changed,
	// even where they equal the last frame's.
	changed:                    bool,
}

// The layer draws nothing.
EVALUATION_NONE :: Evaluation{}
// The layer draws, translucent.
EVALUATION_TRANSLUCENT :: Evaluation {
	draws          = true,
	drapes_by_zoom = true,
}
// The layer draws, and may draw in the opaque pass.
EVALUATION_OPAQUE :: Evaluation {
	draws          = true,
	opaque         = true,
	drapes_by_zoom = true,
}

// The passes a layer of this evaluation draws in.
@(private)
evaluation_passes :: proc(self: Evaluation) -> Passes {
	switch {
	case !self.draws:
		return {}
	case self.opaque:
		return PASSES_ALL
	}
	return {.Translucent}
}

// What a layer's `Layer_Type.evaluate` reads and completes, for a layer of the
// style half `S`. A view, passed by value. Borrowed: valid until the hook
// returns.
Evaluate_Cx :: struct($S: typeid) {
	// The layer's values before the evaluation: its style, its paint values
	// in transition and their last evaluation.
	values:     ^Layer_Values(S),
	// What the values were evaluated for.
	parameters: ^mln_style.Property_Evaluation_Parameters,
	// The new evaluation of the values, which becomes the layer's once the
	// hook returns.
	evaluated:  ^Evaluated_Layer(S),
}

// How a layer type meets terrain.
On_Terrain :: union #no_nil {
	On_Terrain_Flat,
	On_Terrain_Drapes,
	// The layer draws at the height of the terrain under each point. Its
	// program can read ground heights (`GROUND_HEIGHT`) and request a depth
	// texture (`GROUND_DEPTH`, draw_ground.odin).
	Render_Layer_Ground_Depth,
}

// The layer draws flat, at sea level.
On_Terrain_Flat :: struct {}

// The layer drapes over terrain: it draws flat into the terrain tiles'
// textures (`render_layer_update_drape_draws`) rather than onto the
// frame.
On_Terrain_Drapes :: struct {}

// When a standing layer needs the terrain's depth texture.
Render_Layer_Ground_Depth :: enum u8 {
	// The geometry supplies its own depth.
	None,
	// Hide features behind nearer terrain.
	Occlusion,
	// Fog a screen-space pass by the depth of the ground at each pixel.
	Fog,
}

// Whether the layer drapes over terrain.
@(private)
on_terrain_drapes :: proc(self: On_Terrain) -> bool {
	_, ok := self.(On_Terrain_Drapes)
	return ok
}

// Whether the layer stands on terrain.
@(private)
on_terrain_stands :: proc(self: On_Terrain) -> bool {
	_, ok := self.(Render_Layer_Ground_Depth)
	return ok
}

@(private)
on_terrain_reads_ground_depth :: proc(self: On_Terrain, fog: bool) -> bool {
	depth, ok := self.(Render_Layer_Ground_Depth)
	return ok && (depth == .Occlusion || fog && depth == .Fog)
}

// What a layer's `Layer_Type.prepare` reads and changes: its base and
// values, its values of the tiles it draws (a `Tile_Map` of its tile value
// `T`), which the frame and its drapes share, by the tiles' own ids
// (`frame_tile_id`), and the frame it makes its draws for, the map's or a
// drape's. Stack-built; its pointers and slices are borrowed: valid until the
// hook returns.
Render_Layer_Prepare_Cx :: struct($S, $T: typeid) {
	base:       ^Render_Layer_Base,
	values:     ^Layer_Values(S),
	tiles:      ^Tile_Map(T),
	// For a layer that picks its tiles (`Layer_Type.PICKS_TILES`),
	// those the frame draws, in id order: those it picked, or a drape's
	// tile. Empty for another layer.
	picked:     []Overscaled_Tile_ID,
	// What the layer makes its meshes and targets with.
	res:        Resources,
	frame:      ^Layer_Frame,
	// The frame's shared targets, in the map's frame; nil in a drape.
	targets:    ^Shared_Targets,
	// The renderer's placement participants, holding per-world-copy placement
	// state for placing layer types.
	placements: ^Placements,
	// The shared texture atlas for resolving `Pattern_Lease` pages to textures.
	atlas:      ^Dynamic_Texture_Atlas,
}

// Returns the registered placement participant of type `P` (the struct of a
// `Placement_Type`), or nil. Borrowed: valid until the hook returns.
@(require_results)
render_layer_prepare_cx_placement :: proc(self: ^Render_Layer_Prepare_Cx($S, $T), $P: typeid) -> ^P {
	return placements_get(self.placements, P)
}

// Resolves a `Pattern_Lease` acquired during `Layer_Type.update` to its
// uploaded atlas texture, a new reference; `ok` is false while it has none.
@(require_results)
render_layer_prepare_cx_pattern_texture :: proc(
	self: ^Render_Layer_Prepare_Cx($S, $T),
	lease: ^Pattern_Lease,
) -> (
	texture: Texture,
	ok: bool,
) {
	page := dynamic_texture_atlas_page_texture(self.atlas, lease.lease.page)
	if page == nil {
		return {}, false
	}
	return store_shared_clone(page), true
}

// The texture of the frame's shared target `name`, a new reference. Its texel
// at `(x, y)` is what the layers routed into it drew at the frame's device
// pixel `(x, y)`; the read orders the target's pass before the layer's draws. A
// layer reads the targets only in the map's frame, for its draws over the map:
// `ok` is false in a drape, and, with a warning, for a name that the frame has
// no target of.
render_layer_prepare_cx_read_target :: proc(
	self: ^Render_Layer_Prepare_Cx($S, $T),
	name: string,
) -> (
	texture: Texture,
	ok: bool,
) {
	if self.targets == nil {
		return {}, false
	}
	return shared_targets_read(self.targets, mln_style.erased_layer_style_base(self.base.style).id, name)
}

// Pixel dimensions of the attachment that `Draws.main` draws into: the
// routed shared target's size if routed, or the frame's renderable size.
@(require_results)
render_layer_prepare_cx_destination_size :: proc(self: ^Render_Layer_Prepare_Cx($S, $T)) -> mln_gfx.Size {
	if target, routed := self.base.route.?; routed && self.targets != nil {
		return shared_targets_size(self.targets, target)
	}
	return self.frame.renderable_size
}

// Resolved pixel dimensions and channel precision of the declared shared
// target `name`, without recording a read dependency.
@(require_results)
render_layer_prepare_cx_target_info :: proc(
	self: ^Render_Layer_Prepare_Cx($S, $T),
	name: string,
) -> (
	size: mln_gfx.Size,
	kind: mln_gfx.Texture_Channel_Data_Type,
	ok: bool,
) {
	if self.targets == nil {
		return {}, {}, false
	}
	return shared_targets_info(self.targets, name)
}

// What a layer's `Layer_Type.tile` reads to make a tile's value. Stack-built;
// its pointers are borrowed: valid until the hook returns.
Tile_Cx :: struct($S: typeid) {
	base:   ^Render_Layer_Base,
	values: ^Layer_Values(S),
	// What the layer makes its meshes and targets with.
	res:    Resources,
	// The frame the value is made in: the map's, or for a layer that
	// drapes, the drape's that first draws it, whose value every drape
	// the tile overlaps draws.
	frame:  ^Layer_Frame,
}

// What of a frame, besides the layer's own values, tells which shader variants
// a layer is likely to draw with.
Shader_Env :: struct {
	// Whether the frame's projection is the globe.
	globe:           bool,
	// Whether the frame draws over 3D terrain.
	terrain:         bool,
	// Whether directional shadows can draw in the frame.
	shadows:         bool,
	// Whether the style's light lights the ground (`ground-lighting-mix` > 0).
	ground_lighting: bool,
}

// What a layer's `Layer_Type.shaders` reads, and the keys it adds.
// Stack-built; its pointers are borrowed: valid until the hook returns.
Shaders_Cx :: struct($S: typeid) {
	base:       ^Render_Layer_Base,
	values:     ^Layer_Values(S),
	// What the layer makes the keys with (`resources_shader_key`).
	res:        Resources,
	// The projection the layer's draws would draw in: the frame's, on
	// terrain where the layer stands on it, or Mercator where it drapes
	// over it.
	projection: mln_gfx.Projection_Variant,
	env:        Shader_Env,
	// The keys added, each owned by the array.
	keys:       ^[dynamic]mln_gfx.Shader_Key,
}

// Adds `key`, whose ownership it takes, to the shaders the renderer compiles
// ahead.
shaders_cx_add :: proc(self: ^Shaders_Cx($S), key: mln_gfx.Shader_Key) {
	append(self.keys, key)
}

// Adds the shader of the masks of the layer's tiles, for a layer whose
// draws clip to them (`Draw.clip`).
shaders_cx_add_clip_masks :: proc(self: ^Shaders_Cx($S)) {
	variant: mln_gfx.Projection_Variant = .Globe if mln_gfx.projection_variant_is_globe(self.projection) else .Mercator
	shaders_cx_add(self, resources_shader_key(&self.res, &programs_clipping_mask, {}, variant))
}

// Adds the shader that composites a layer's draws onto the frame, for
// a layer whose draws composite (`group_composite`).
shaders_cx_add_composite :: proc(self: ^Shaders_Cx($S)) {
	shaders_cx_add(self, resources_shader_key(&self.res, &programs_layer_composite, {}, .Mercator))
}

// What a layer's `Layer_Type.update` reads, besides its tiles. Stack-built;
// its pointers are borrowed: valid until the hook returns.
Render_Layer_Update_Cx :: struct($S: typeid) {
	values:             ^Layer_Values(S),
	parameters:         ^Layer_Update_Parameters,
	picked:             ^[dynamic]Overscaled_Tile_ID,
	draws_dirty:        ^bool,
	// The type's `PICKS_TILES`, which `render_layer_update_cx_pick_tiles`
	// asserts.
	picks_tiles:        bool,
	image_dependencies: ^Image_Dependencies,
}

// The style's image `id`, or nil, which the layer uses as `kind`: a sprite
// provider's image is made for it, and kept up to date. Borrowed: valid until the
// style's images change.
@(require_results)
render_layer_update_cx_style_image :: proc(
	self: ^Render_Layer_Update_Cx($S),
	id: string,
	kind: Image_Store_Image_Type,
) -> ^mln_style.Style_Image {
	if image_store_owns_sprite(self.parameters.images, id) {
		image_dependencies_need(self.image_dependencies, id, image_request(kind))
	}
	return image_store_image(self.parameters.images, id)
}

// The deepest zoom the layer's source has tiles of; nil for a layer
// without a source or a source without tiles.
@(require_results)
render_layer_update_cx_source_max_zoom :: proc(self: ^Render_Layer_Update_Cx($S)) -> Maybe(u8) {
	if self.parameters.source == nil {
		return nil
	}
	return render_source_max_zoom(self.parameters.source)
}

// Makes `tiles` those that a layer that picks its tiles
// (`Layer_Type.PICKS_TILES`) draws in the map's frame.
render_layer_update_cx_pick_tiles :: proc(self: ^Render_Layer_Update_Cx($S), tiles: []Overscaled_Tile_ID) {
	assert(self.picks_tiles, "a layer that doesn't pick its tiles picked some")
	clear(self.picked)
	append(self.picked, ..tiles)
	slice.sort_by_cmp(self.picked[:], overscaled_tile_id_cmp)
	resize(self.picked, len(slice.unique(self.picked[:])))
}

// Packs `patterns` onto one shared RGBA atlas page and marks the layer's draws
// dirty so `Layer_Type.prepare` rebinds the updated texture and UBO. The caller
// owns the lease; `ok` is false where they don't pack.
render_layer_update_cx_pack_patterns :: proc(
	self: ^Render_Layer_Update_Cx($S),
	patterns: []^mln_style.Style_Image,
) -> (
	lease: Pattern_Lease,
	ok: bool,
) {
	lease = dynamic_texture_atlas_pack_patterns(self.parameters.atlas, patterns) or_return
	self.draws_dirty^ = true
	return lease, true
}

// Marks the layer's retained draws dirty so `Layer_Type.prepare` runs on the
// next encode even when tiles and epochs haven't changed.
render_layer_update_cx_mark_draws_dirty :: proc(self: ^Render_Layer_Update_Cx($S)) {
	self.draws_dirty^ = true
}

// A drape a layer draws in: its terrain tile, whether the frame is on the
// globe, and the tiles of every drape of the frame, in id order, which a
// layer that picks its tiles keeps values of. A copyable view, passed by
// value.
@(private)
Drape_Tile :: struct {
	tile:   Overscaled_Tile_ID,
	globe:  bool,
	tiles:  []Overscaled_Tile_ID, // Borrowed: valid until the frame's encode ends.
	stores: Frame_Stores,
}

// The draws a layer makes in a frame: the map's, which read the frame's
// shared targets, or a drape's, into the drape's draws of the layer. Borrowed:
// valid until the layer's draws are made.
@(private = "file")
Draws_For :: union #no_nil {
	// The map's draws.
	^Shared_Targets,
	Draws_For_Drape,
}

@(private = "file")
Draws_For_Drape :: struct {
	draws:   ^Draws,
	tile_id: ^Overscaled_Tile_ID,
}

// A layer type's render half: what it makes of its values, its tiles'
// data and the frame, whose hooks the engine calls on a render layer of the
// type (`Hosted`). The engine keeps the layer's base, its values of the
// style half, its value of each tile it draws, which the
// map's frame and every drape the tile overlaps draw, and its draws
// (`Draws`) in the frame and in each drape it draws in.
//
// A layer type is one constant table, which the package that has the type
// declares. What a nil proc stands for is at each.
//
// - `L` is the layer: one value per style layer of the type.
// - `S` is the marker of the type's style half: its name, its kind of source
//   and its properties.
// - `I` is the marker of what the type's layers draw from: the features of a
//   geometry source's tiles, which a layout lays out into a bucket per tile
//   (`Features`), a raster or raster-dem source's tiles (`Raster_Tiles`,
//   `Dem_Tiles`), or none, for a type without a source (`No_Tiles`). An input of
//   another kind of source than the style half names is refused at registration.
// - `T` is what the engine keeps of each tile the layer draws for it, from when
//   the layer makes it (`tile`) until what the tile shows the layer changes;
//   `struct{}` for nothing.
Layer_Type :: struct($L, $S, $I, $T: typeid) {
	// The style half's table.
	style:               ^mln_style.Style_Layer_Type_Type(S),
	// The table of the layout of `Features`; left out for an input that
	// doesn't lay out.
	layout:              intrinsics.type_field_type(I, "layout"),
	// The order the layer draws its source's tiles in.
	TILE_ORDER:          Tile_Order,
	// Whether the layer draws geometry with Z directly in 3D. With
	// two-dimensional data the usual terrain and routing rules apply.
	DRAWS_HEIGHTS:       bool,
	// How the layer meets terrain.
	TERRAIN:             On_Terrain,
	// Whether the layer draws 3D geometry, whose depth it writes in the
	// range of `paint_parameters_depth_mode_for_3d`. The layers above the
	// lowest such layer that draws draw without a depth test, and on the
	// globe the planet's depth hides its geometry behind the horizon.
	VOLUME:              bool,
	// Whether the frame's draws of the layer can draw into a shared target
	// instead of the map. 3D geometry draws only on the map. nil: `!VOLUME`.
	ROUTES:              Maybe(bool),
	// Whether a layer of a type without a source draws tiles it picks in
	// its update (`render_layer_update_cx_pick_tiles`), and in a drape the
	// drape's tile (`Render_Layer_Prepare_Cx.picked`); one that picks none
	// draws nothing. One that doesn't pick draws without tiles.
	PICKS_TILES:         bool,
	// Whether the layer's tile values hold nothing of its style's values,
	// so that they stay through a restyle.
	RESTYLE_KEEPS_TILES: bool,
	// Whether this layer currently uses cross-faded properties (such as a
	// pattern or line dasharray) whose evaluation takes the frame's
	// cross-fade. nil: false.
	crossfades:          proc(values: ^Layer_Values(S)) -> bool,
	// Whether the type's layers draw on the tiles that are fading out
	// while a placement fades their marks out.
	FADES_TILES:         bool,
	// How long a tile that a layer of `values` draws takes to fade in once
	// it can draw, from the tile it replaces or from nothing, and a tile it
	// replaces takes to fade out (`Frame_Tile.fade`); zero for none, the
	// default (nil). A source's tiles fade for the longest of its layers'.
	tile_fade:           proc(values: ^Evaluated_Layer(S)) -> time.Duration,
	// Whether the type's layers place their marks, with a participant in
	// placement (`Placement_Type`) that registers with the type
	// (`registry_builder_add_placing_layer_type`).
	PLACES:              bool,
	// Whether the engine may retain the layer's map draws across frames when
	// the frame's camera/target state, the layer's evaluated properties, and
	// its tiles haven't changed. Opt in only for layers whose `prepare`
	// depends solely on those inputs (not `time_point`, `collision_shapes`,
	// shared targets, or external state).
	RETAIN_DRAWS:        bool,
	// The layer of the values `values`, before they transition. What it owns
	// comes from `allocator`, which is also the hooks' `context.allocator`.
	// Never nil.
	new:                 proc(values: ^Layer_Values(S), allocator: runtime.Allocator) -> L `debug:"new"`,
	// Called once the layer's paint values are evaluated for a frame,
	// before they become the layer's: the layer derives the values of
	// `cx.evaluated` that its type derives from others, remakes what it
	// makes of them, such as a color ramp, and says how it draws with them.
	// nil: `EVALUATION_TRANSLUCENT`.
	evaluate:            proc(layer: ^L, cx: Evaluate_Cx(S)) -> Evaluation,
	// Custom terrain surface shading for this layer's drapes in `frame`,
	// whose draws then put view-independent data in them while
	// `layer_frame_drape_lit` is true; nil (the proc's result, or a nil proc)
	// for a layer whose drapes hold its final colors. The result borrows
	// `layer`.
	surface_shading:     proc(layer: ^L, values: ^Layer_Values(S), frame: ^Layer_Frame) -> ^Surface_Shading,
	// Adds to `cx` the keys of the shaders that the layer's draws are
	// likely to draw with in `cx.projection`, from its values, which the
	// engine asks for once the layer has values, before it has tiles, and
	// again after a restyle or for another projection. The renderer
	// compiles them ahead of the layer's first draws, off the thread that
	// draws where the backend can (`mln_gfx.gpu_prepare_shader`). A guess: a
	// key that no draw uses costs a compile, and a draw of a key not added
	// compiles it as it draws. nil: adds none.
	shaders:             proc(layer: ^L, cx: ^Shaders_Cx(S)),
	// Called in the frame's update of the layer with `tiles`, the frame's
	// tiles of its source in the order the layer draws them, each with
	// what it holds for the layer; none for a type without a source
	// (`No_Tiles`). The layer collects
	// here what the update needs of its tiles' data; a type that places
	// collects what it places in its participant instead
	// (`Placement_Type.collect`). One
	// without a source that picks its tiles picks them here. nil: nothing.
	update:              proc(layer: ^L, cx: ^Render_Layer_Update_Cx(S), tiles: []Frame_Tile(I)),
	// Whether a layer of `values`, whose type has a source and an `update`,
	// needs it in this frame. The engine makes no `Frame_Tile`s for an update
	// that it doesn't run. nil: true.
	wants_update:        proc(layer: ^L, values: ^Layer_Values(S)) -> bool,
	// Whether `tile`, a tile's value the layer made, still draws the tile
	// in the current frame. The engine retires a value the layer doesn't keep
	// before the layer makes the frame's draws. nil: true.
	keeps:               proc(layer: ^L, cx: ^Tile_Cx(S), tile: ^T) -> bool,
	// The value of `tile`, which holds `data` for the layer, for a tile
	// the engine keeps no value of: nil where the tile shows nothing to
	// draw. The engine keeps it until the tile shows the layer something
	// else (another bucket, or contents of another generation), leaves the
	// frame, or the layer's draws drop. The map's frame and every drape
	// the tile overlaps, in any world copy, draw the same value, so it
	// holds nothing of the frame or the copy it is first drawn in.
	//
	// `previous`, whose ownership the hook takes, is the tile's value before,
	// if the engine retired it rather than dropped it: when the tile came to
	// show other contents or another generation of them, the layer stopped
	// keeping it (`keeps`), or its draws dropped for a restyle or the
	// frame's projection. A layer takes from it what it made of contents
	// that are still the tile's, such as a texture of the tile's image,
	// rather than making them again. A nil proc drops it and makes none.
	tile:                proc(
		layer: ^L,
		cx: ^Tile_Cx(S),
		tile: Frame_Tile(I),
		data: intrinsics.type_field_type(I, "data"),
		previous: Maybe(T),
	) -> Maybe(T),
	// Makes the layer's draws of the frame, the map's or a drape's, in the
	// frame's encode, of a layer that draws in a pass and has tiles to draw,
	// once the engine made the values of the tiles that had none
	// (`tile`): from `tiles`, the frame's tiles of the layer,
	// in the order the update gave them, each with what it holds for the
	// layer, or in a drape those that overlap the drape's tile, each in the
	// world copy the drape draws it in (`frame_tile_draw_id`); none for a
	// type without a source, which draws the tiles it picked
	// (`Render_Layer_Prepare_Cx.picked`). The layer pushes its draws, with the
	// values of their blocks, into `out`, which holds no draws yet, and copies
	// again into the tile values what changed of their buckets
	// (`tile_map_take_changes`), which every frame that draws them
	// then draws. The engine then writes, uploads and draws them, and draws
	// the masks of the layer's tiles where a draw clips. nil: draws nothing.
	prepare:             proc(layer: ^L, cx: ^Render_Layer_Prepare_Cx(S, T), tiles: []Frame_Tile(I), out: ^Draws),
	// Draws with the backend's commands that the frame lends the layer
	// `at` its time in the frame, where its draws asked for them
	// (`draws_lend`): `lent`, which the layer may use only until this
	// returns. A frame without commands to lend, such as one outside a
	// pass at `Lend_At.Pass`, lends none.
	//
	// What the layer makes with the commands, the engine doesn't know of:
	// the layer frees it through work it queues for after the GPU
	// (`Lent.after_gpu`), at the latest as it drops, which is when it
	// leaves the renderer. nil: draws nothing.
	lend:                proc(layer: ^L, at: Lend_At, lent: Lent),
	// How far outside a feature of `data`, a tile's bucket of the layer, a
	// query still hits it, from `layer`'s current values and the bucket's
	// statistics of them. The engine asks only a type whose input lays
	// out. nil: 0.
	query_radius:        proc(data: intrinsics.type_field_type(I, "data"), layer: ^Evaluated_Layer(S)) -> f32,
	// Whether a query hits the feature `feature` with `geometry`, with
	// `feature_state`: whether it intersects `region` of its tile as the
	// layer of `values` draws it at the view's zoom; a miss (nil) unless a
	// layer type overrides it. A type whose features stand at points and hide
	// behind the ground (`Render_Layer_Ground_Depth` in `TERRAIN`) hits only
	// those that show, which `query_region_shows` tells. A type that draws 3D
	// geometry (`VOLUME`) tells how far from the camera it hits (the `f64` of
	// `Hit`).
	hit:                 proc(
		layer: ^L,
		values: ^Layer_Values(S),
		region: ^Query_Region,
		feature: ^mln_style.Geometry_Tile_Feature,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		feature_state: ^mln_style.Feature_State,
	) -> Hit,
	// Adds to `hits` the features that `query`'s geometry hits of what the
	// layer shows other than its tiles' features, such as a mark it places
	// itself, topmost first. As for tiles' features, a query answers for
	// the last update: the engine asks a layer that the update would draw,
	// with its view and values, which may come before a frame draws them,
	// so a layer answers from `query` rather than from what it kept from
	// drawing. The engine names the features' layer and source and keeps
	// those that the query's filter takes. `hits` owns what is added. nil:
	// adds none.
	hit_frame:           proc(layer: ^L, query: ^Frame_Query(S), hits: ^[dynamic]Tile_Feature),
	// Frees what a layer owns; nil when `L` owns nothing.
	destroy:             proc(layer: ^L),
	// Frees what a tile's value owns; nil when `T` owns nothing.
	destroy_tile:        proc(tile: ^T),
}

// A rendered-feature query of a layer of the style half `S`, for what it shows
// other than its tiles' features, as of the last update
// (`Layer_Type.hit_frame`). Stack-built; its pointers and slices are borrowed:
// valid until the query returns.
Frame_Query :: struct($S: typeid) {
	values:   ^Layer_Values(S),
	view:     ^View,
	geometry: []Screen_Coordinate,
	ground:   ^Terrain_Elevation, // nil without terrain.
}

// Over terrain, the ground the frame drew under the points of `tile`,
// for a layer that meets terrain (`Layer_Type.TERRAIN`); not ok without
// terrain or for a layer that draws flat.
@(require_results)
frame_query_ground :: proc(self: ^Frame_Query($S), tile: Unwrapped_Tile_ID) -> (ground: Tile_Ground, ok: bool) {
	if self.ground == nil {
		return {}, false
	}
	return {ground = self.ground, tile = tile}, true
}

// What the shaders depend on that a layer adds ahead of its draws.
@(private)
Shaders_Added :: struct {
	projection: mln_gfx.Projection_Variant,
	env:        Shader_Env,
}

// A render layer of a `Layer_Type(L, S, I, T)`: the layer, and what the engine
// keeps of it, its base, its values, its tile values and its draws of the
// map's frame.
//
// `hosted_create` boxes one as the `^Render_Layer` it embeds; one made by value
// is freed with `hosted_destroy` and must not move while its interface is in
// use.
@(private)
Hosted :: struct($L, $S, $I, $T: typeid) {
	render_layer:    Render_Layer,
	type:            ^Layer_Type(L, S, I, T), // Borrowed: the type's constant table.
	base:            Render_Layer_Base, // Owned.
	values:          Layer_Values(S), // Owned.
	tiles:           Tile_Map(T), // Owned.
	// The tiles that a layer that picks its tiles picked in its update,
	// in id order, which it draws in the map's frame.
	picked:          [dynamic]Overscaled_Tile_ID, // Owned.
	draws:           Draws, // Owned.
	// Whether the layer's map draws must be rebuilt on the next frame.
	draws_dirty:     bool,
	// The relevant frame epochs that `draws` was last prepared against.
	prepared_epochs: Maybe(Draw_Frame_Epochs),
	// The uncovered-region occluders last merged into `draws`'s stencil masks.
	clip_occluders:  [dynamic]Unwrapped_Tile_ID, // Owned.
	// The projection and environment whose shaders the layer added while it
	// drew (`Layer_Type.shaders`), until a restyle.
	shaders_added:   Maybe(Shaders_Added),
	// Those whose shaders it added before it draws. Apart from
	// `shaders_added`, as the environments of the two may differ, by their
	// shadows, in one frame.
	shaders_ahead:   Maybe(Shaders_Added),
	// The last update's `Layer_Update_Parameters.retain_offscreen`, and the
	// `removals` of `layer_update_parameters_prune_offscreen`.
	retains:         bool,
	removals:        u64,
	layer:           L, // Owned.
	// What the layer and its containers come from, and the hooks'
	// `context.allocator`.
	allocator:       runtime.Allocator,
}

// The render layer of the layer `style`, before its values transition. Takes
// ownership of one strong reference to `style`. Returns memory from
// `allocator`; free it with `hosted_destroy`.
@(private)
hosted_make :: proc(
	type: ^Layer_Type($L, $S, $I, $T),
	style: ^mln_style.Layer_Style(S),
	allocator := context.allocator,
) -> Hosted(L, S, I, T) {
	context.allocator = allocator
	base, values := layer_values_make(style, layer_type_entry(type))
	layer := type.new(&values, allocator)
	return {
		render_layer = {vtable = hosted_vtable(L, S, I, T)},
		type = type,
		base = base,
		values = values,
		tiles = tile_map_default(T, type.destroy_tile),
		picked = make([dynamic]Overscaled_Tile_ID),
		draws = draws_default(),
		draws_dirty = true,
		clip_occluders = make([dynamic]Unwrapped_Tile_ID),
		layer = layer,
		allocator = allocator,
	}
}

// Destroys the layer last, after its values, tiles and draws. It doesn't free
// the box of `hosted_create`, which `render_layer_destroy` does.
@(private)
hosted_destroy :: proc(self: ^Hosted($L, $S, $I, $T)) {
	allocator := self.allocator if self.allocator.procedure != nil else context.allocator
	render_layer_base_destroy(&self.base)
	layer_values_destroy(&self.values, allocator)
	tile_map_destroy(&self.tiles, allocator)
	delete(self.picked)
	draws_destroy(&self.draws)
	delete(self.clip_occluders)
	if self.type != nil && self.type.destroy != nil {
		support.destroy_with(&self.layer, self.type.destroy, allocator)
	}
	self^ = {}
}

// The subset of `epochs` that affect the layer.
@(private = "file")
hosted_relevant_epochs :: proc(self: ^Hosted($L, $S, $I, $T), epochs: Draw_Frame_Epochs) -> Draw_Frame_Epochs {
	return {
		base = epochs.base,
		light = epochs.light,
		ground = epochs.ground if on_terrain_stands(hosted_terrain(self)) else 0,
		shadow = epochs.shadow,
		images = epochs.images,
	}
}

// `hosted_make`, boxed as a `Render_Layer` from `allocator`; free it with
// `render_layer_destroy`.
@(private)
hosted_create :: proc(
	type: ^Layer_Type($L, $S, $I, $T),
	style: ^mln_style.Layer_Style(S),
	allocator := context.allocator,
) -> ^Render_Layer {
	self := new(Hosted(L, S, I, T), allocator)
	self^ = hosted_make(type, style, allocator)
	return &self.render_layer
}

when FEATURE_BENCH {
	// The layer and its values, which benchmarks fill as the layer's
	// update would. Borrowed: valid while `self` lives.
	@(private)
	hosted_layer :: proc(self: ^Hosted($L, $S, $I, $T)) -> (layer: ^L, values: ^Layer_Values(S)) {
		return &self.layer, &self.values
	}
}

// Makes `variant` the projection the layer draws in: where its draws
// were of another, drops them and retires its tile values.
@(private = "file")
hosted_use_projection_variant :: proc(self: ^Hosted($L, $S, $I, $T), variant: mln_gfx.Projection_Variant) {
	if variant != self.base.projection_variant {
		self.base.projection_variant = variant
		hosted_retire_draws(self)
	}
}

// Drops the frame's draws of the layer and retires its tile values,
// which the next values of their tiles may take from: until the
// layer's next draws are done, the draws keep what they kept for the
// retired values' meshes. The tiles stay.
@(private = "file")
hosted_retire_draws :: proc(self: ^Hosted($L, $S, $I, $T)) {
	tile_map_retire(&self.tiles)
	draws_clear(&self.draws)
	self.draws_dirty = true
	self.prepared_epochs = nil
}

// Readies the values of `tiles`, the tiles the layer draws, before the
// layer makes its draws of them: retires each that was made from
// something else than what its tile shows the layer, or that the layer
// doesn't keep (`Layer_Type.keeps`), and makes those the layer has
// none of (`Layer_Type.tile`), from their previous values. For a
// layer that picks its tiles, retires those of its picked tiles that it
// doesn't keep.
//
// Returns `changed`, whether any tile's value, bucket data, or
// active fade changed since the previous frame, and `fading`, whether any
// tile is currently fading (so the next frame rebuilds once the fade ends).
@(private = "file")
hosted_ready_tiles :: proc(
	self: ^Hosted($L, $S, $I, $T),
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	frame: ^Layer_Frame,
	tiles: []Frame_Tile(I),
	can_skip_empty: bool,
) -> (
	changed: bool,
	fading: bool,
) {
	context.allocator = self.allocator // the tiles' `destroy_t`'s
	// The value of a tile that the layer doesn't keep, which the engine
	// retires.
	drops :: proc(self: ^Hosted(L, S, I, T), cx: ^Tile_Cx(S), value: ^Maybe(T)) -> bool {
		// The compiler's `&value.(T)` is `ok` for a nil `Maybe` of a pointer too.
		if value^ == nil || self.type.keeps == nil {
			return false
		}
		held, _ := &value.(T)
		return !self.type.keeps(&self.layer, cx, held)
	}
	cx := Tile_Cx(S) {
		base = &self.base,
		values = &self.values,
		res = {gpu = gpu, context_ = context_},
		frame = frame,
	}
	if !has_tiles(I) {
		it := tile_map_entries(&self.tiles)
		for _, listed in tile_map_entries_next(&it) {
			entry := listed
			if drops(self, &cx, entry.value) {
				tile_entry_retire(&entry)
				changed = true
			}
		}
		return changed, false
	}
	for tile in tiles {
		entry := tile_map_entry(&self.tiles, frame_tile_id(tile)) or_continue
		if tile.fade != nil {
			changed = true
			fading = true
		}
		if tile_entry_show(&entry, frame_tile_made_from(tile)) {
			changed = true
		}
		if tile_entry_has_changes(&entry) {
			changed = true
		}
		if drops(self, &cx, entry.value) {
			tile_entry_retire(&entry)
			changed = true
		}
		if entry.value^ == nil && (!can_skip_empty || !entry.state.tile_built) {
			data := tile.data.? or_continue
			// A new value copies its bucket as it is.
			tile_entry_take_changes(&entry)
			previous := tile_entry_take_previous(&entry)
			if self.type.tile != nil {
				entry.value^ = self.type.tile(&self.layer, &cx, tile, data, previous)
			} else if previous != nil && self.type.destroy_tile != nil {
				held, _ := &previous.(T)
				self.type.destroy_tile(held)
			}
			tile_entry_mark_tile_built(&entry)
			if entry.value^ != nil {
				changed = true
			}
		}
	}
	return changed, fading
}

// Makes the layer's draws of `into`'s frame, the map's or a drape's,
// if it draws in a pass: starts them, readies its tile values of
// `tiles` (`hosted_ready_tiles`), runs its
// `Layer_Type.prepare` and writes the buffers of the draws it made,
// with the paint parameters of `parameters`' frame where it has its own
// (a drape's), and the masks of `tiles` where a draw clips. One that
// draws in no pass with its values of the frame draws nothing, and
// keeps its tile values.
@(private = "file")
hosted_draw :: proc(
	self: ^Hosted($L, $S, $I, $T),
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	tiles: []Frame_Tile(I),
	occluders: []Unwrapped_Tile_ID,
	into: Draws_For,
	stores: Frame_Stores,
) {
	epochs := hosted_relevant_epochs(self, parameters.draw_epochs)
	targets, is_map := into.(^Shared_Targets)
	drape, _ := into.(Draws_For_Drape)
	can_retain :=
		self.type.RETAIN_DRAWS &&
		is_map &&
		!targets.active &&
		!self.draws_dirty &&
		self.prepared_epochs == epochs &&
		slice.equal(self.clip_occluders[:], occluders) &&
		self.draws.started &&
		!draws_has_targets(&self.draws) &&
		!draws_lends_any(&self.draws) &&
		self.base.evaluation.repaint == Repaint_Idle{} &&
		!self.base.evaluation.reads_collision_shapes

	if self.base.passes == {} {
		if can_retain {
			return
		}
		if !is_map {
			draws_begin(drape.draws)
			return
		}
		draws_begin(&self.draws)
		self.draws_dirty = false
		self.prepared_epochs = epochs
		clear(&self.clip_occluders)
		return
	}
	frame := paint_parameters_frame(parameters)
	defer layer_frame_destroy(&frame)
	tiles_changed, has_fading_tile := hosted_ready_tiles(self, gpu, parameters.context_, &frame, tiles, can_retain)
	if can_retain && !tiles_changed {
		return
	}
	draws := &self.draws if is_map else drape.draws
	picked := self.picked[:] if is_map else slice.from_ptr(drape.tile_id, 1)
	draws_begin(draws)
	if self.type.prepare != nil {
		cx := Render_Layer_Prepare_Cx(S, T) {
			base = &self.base,
			values = &self.values,
			tiles = &self.tiles,
			picked = picked,
			res = {gpu = gpu, context_ = parameters.context_},
			frame = &frame,
			targets = targets,
			placements = stores.placements,
			atlas = stores.atlas,
		}
		self.type.prepare(&self.layer, &cx, tiles, draws)
	}
	draw_tiles := make([dynamic]Unwrapped_Tile_ID, 0, len(tiles), context.temp_allocator)
	for tile in tiles {
		if !frame_tile_shadow_only(tile) {
			append(&draw_tiles, overscaled_tile_id_to_unwrapped(frame_tile_draw_id(tile)))
		}
	}
	finish_layer_draws(draws, gpu, parameters, draw_tiles[:], occluders)
	if is_map {
		// Keep dirty while any tile is fading so the first frame after
		// expiry rebuilds with final opacity instead of reusing a partial fade.
		self.draws_dirty = has_fading_tile
		self.prepared_epochs = epochs
		clear(&self.clip_occluders)
		append(&self.clip_occluders, ..occluders)
	}
}

// Finalizes `draws` after a layer's `prepare` hook, attaching the frame's
// paint parameters and deduplicated clip tiles when `occluders` are present.
@(private)
finish_layer_draws :: proc(
	draws: ^Draws,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	draw_tiles: []Unwrapped_Tile_ID,
	occluders: []Unwrapped_Tile_ID,
) {
	own, has_own := paint_parameters_own_paint_params(parameters)
	paint_params := &own if has_own else nil
	if parameters.shadow != nil && parameters.shadow.fit.cascades {
		draws_project_cascades(draws)
	}
	if len(occluders) == 0 {
		draws_finish(draws, gpu, parameters.context_, paint_params, draw_tiles)
		return
	}
	clip_tiles := make([dynamic]Unwrapped_Tile_ID, 0, len(draw_tiles) + len(occluders), context.temp_allocator)
	append(&clip_tiles, ..draw_tiles)
	append(&clip_tiles, ..occluders)
	support.sort_unstable_by_cmp(clip_tiles[:], unwrapped_tile_id_cmp)
	draws_finish(draws, gpu, parameters.context_, paint_params, slice.unique(clip_tiles[:]))
}

// Lends the backend's commands of `gpu` `at` its time in the frame of
// `parameters` to `callback`, where the frame has them to lend: in a pass,
// the open one. A lend that fails fails the frame. Calls `callback`, with
// `data`, at most once; what it is lent is valid until it returns.
@(private)
lend_layer_commands :: proc(
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	at: Lend_At,
	callback: proc(lent: Lent, data: $D),
	data: D,
) {
	transform, lends := parameters.lent_transform.?
	if !lends {
		return
	}
	frame := paint_parameters_frame(parameters)
	defer layer_frame_destroy(&frame)
	layer_depth: Maybe(f64)
	switch at {
	case .Before_Passes:
	case .Pass:
		if _, _, in_pass := paint_parameters_pass_target(parameters); !in_pass {
			return
		}
		layer_depth = f64(paint_parameters_layer_depth(parameters))
	}
	Lend_Env :: struct {
		callback: proc(lent: Lent, data: D), // Nil once called.
		data:     D,
		lent:     Lent,
	}
	env := Lend_Env {
		callback = callback,
		data = data,
		lent = {
			frame = &frame,
			transform = &transform,
			layer_depth = layer_depth,
			after_gpu = &parameters.context_.after_gpu.handle,
		},
	}
	err := mln_gfx.gpu_lend(gpu, {
		call = proc(env: rawptr, raw: any) {
			env := (^Lend_Env)(env)
			if callback := env.callback; callback != nil {
				env.callback = nil
				lent := env.lent
				lent.raw = raw
				callback(lent, env.data)
			}
		},
		env = &env,
	})
	if err != nil {
		draw_context_fail(parameters.context_, draw_error_message("Lending a layer the frame's commands failed", err))
	}
}

// Lends `layer`, of the type `type`, the backend's commands of `gpu` `at` its
// time in the frame of `parameters`.
@(private = "file")
lend :: proc(
	type: ^Layer_Type($L, $S, $I, $T),
	layer: ^L,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	at: Lend_At,
) {
	Env :: struct {
		type:  ^Layer_Type(L, S, I, T),
		layer: ^L,
		at:    Lend_At,
	}
	env := Env{type, layer, at}
	lend_layer_commands(gpu, parameters, at, proc(lent: Lent, env: ^Env) {
			if env.type.lend != nil {
				env.type.lend(env.layer, env.at, lent)
			}
		}, &env)
}

// Whether layers whose type draws from the input `I` draw from their source's
// tiles: false for a type without a source.
@(private = "file")
has_tiles :: proc($I: typeid) -> bool {
	return input_find_kind(I) != .None
}

// How the layer participates in the scene's depth ordering this frame.
@(private)
Scene_Geometry :: enum {
	// Uses style order, including layers draped on terrain.
	Planar,
	// Draws at source heights, preserving style order between raised layers.
	Raised,
	// Occludes and is occluded by other geometry in scene depth.
	Volume,
}

@(private, require_results)
scene_geometry_uses_scene_depth :: proc(self: Scene_Geometry) -> bool {
	return self != .Planar
}

// What the engine does with a render layer, whatever its type: its base,
// its values, which this transitions without knowing their type, its tile
// values and its draws, which it writes, uploads and draws. It runs
// the layer's `Layer_Type` hooks with what is common to every layer type
// around them.
//
// An interface, embedded in the implementation's box, which
// `render_layer_destroy` frees.
@(private)
Render_Layer :: struct {
	vtable: ^Render_Layer_VTable,
}

@(private)
Render_Layer_VTable :: struct {
	base:                     proc(self: ^Render_Layer) -> ^Render_Layer_Base,
	// nil: the id of `render_layer_base`'s style.
	id:                       proc(self: ^Render_Layer) -> string,
	tile_order:               proc(self: ^Render_Layer) -> Tile_Order,
	// nil: true.
	renders_source:           proc(self: ^Render_Layer) -> bool,
	restyle:                  proc(
		self: ^Render_Layer,
		parameters: ^mln_style.Transition_Parameters,
		style: ^mln_style.Erased_Layer_Style,
	),
	transition:               proc(self: ^Render_Layer, parameters: ^mln_style.Transition_Parameters),
	evaluate:                 proc(self: ^Render_Layer, parameters: ^mln_style.Property_Evaluation_Parameters),
	has_transition:           proc(self: ^Render_Layer) -> bool,
	// nil: false.
	uses_crossfade:           proc(self: ^Render_Layer) -> bool,
	has_crossfade:            proc(self: ^Render_Layer) -> bool,
	update:                   proc(self: ^Render_Layer, parameters: ^Layer_Update_Parameters),
	// nil: adds none.
	add_shaders:              proc(
		self: ^Render_Layer,
		res: Resources,
		env: Shader_Env,
		deferred: bool,
		keys: ^[dynamic]mln_gfx.Shader_Key,
	),
	update_draws:             proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		parameters: ^Paint_Parameters,
		source: Maybe(Frame_Source_Tiles),
		targets: ^Shared_Targets,
		stores: Frame_Stores,
	),
	// nil: the layer draws no vertex heights.
	set_height_range:         proc(self: ^Render_Layer, range: Maybe(mln_style.Range(f32)), under_volume: bool),
	terrain:                  proc(self: ^Render_Layer) -> On_Terrain,
	// nil: false.
	draws_on_ground:          proc(self: ^Render_Layer) -> bool,
	geometry:                 proc(self: ^Render_Layer) -> Scene_Geometry,
	// nil: its evaluation's `casts_shadow`.
	casts_shadow:             proc(self: ^Render_Layer) -> bool,
	routes:                   proc(self: ^Render_Layer) -> bool,
	set_route:                proc(self: ^Render_Layer, route: Maybe(int)),
	is_routed:                proc(self: ^Render_Layer) -> bool,
	lends_in_pass:            proc(self: ^Render_Layer) -> bool,
	// nil: whether its evaluation's `blend` does.
	reads_backdrop:           proc(self: ^Render_Layer) -> bool,
	// nil: whether its evaluation's `blend` isn't `.Normal`.
	blends:                   proc(self: ^Render_Layer) -> bool,
	surface_shading:          proc(self: ^Render_Layer, frame: ^Layer_Frame) -> ^Surface_Shading,
	found:                    proc(self: ^Render_Layer) -> Maybe(support.Range(int)),
	update_drape_draws:       proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		parameters: ^Paint_Parameters,
		source: Maybe(Frame_Source_Tiles),
		drape: Drape_Tile,
		draws: ^Draws,
	),
	mark_changed:             proc(self: ^Render_Layer, changed: ^Changed_Buckets),
	handle_wrap_jump:         proc(self: ^Render_Layer, wrap_delta: i16),
	set_renderable:           proc(self: ^Render_Layer, renderable: bool),
	// nil: true.
	update_paint_resources:   proc(
		self: ^Render_Layer,
		drawn, retry_failed: bool,
		hold: support.Closure(
			proc(env: rawptr, layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref) -> Held_Resources,
		),
	) -> bool,
	// nil: `{0, 0}`.
	paint_resources_revision: proc(self: ^Render_Layer) -> [2]u64,
	remove_all_draws:         proc(self: ^Render_Layer),
	remove_frame_draws:       proc(self: ^Render_Layer),
	// nil: keeps none.
	clear_offscreen:          proc(self: ^Render_Layer),
	main_group:               proc(self: ^Render_Layer) -> ^Group,
	// nil: nil.
	frame_draws:              proc(self: ^Render_Layer) -> ^Draws,
	draw_groups:              proc(self: ^Render_Layer) -> []Group,
	shadow_group:             proc(self: ^Render_Layer) -> ^Group,
	upload:                   proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		context_: ^Draw_Context,
		clip_depth: Maybe(Clip_Layer_Depth),
	),
	render_shadows:           proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		parameters: ^Paint_Parameters,
		cascade: Shadow_Cascade,
	),
	render:                   proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		parameters: ^Paint_Parameters,
		order: Draw_Order,
		routed: bool,
	),
	before_passes:            proc(self: ^Render_Layer, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters),
	hit:                      proc(
		self: ^Render_Layer,
		region: ^Query_Region,
		feature: ^mln_style.Geometry_Tile_Feature,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		feature_state: ^mln_style.Feature_State,
	) -> Hit,
	hit_frame:                proc(
		self: ^Render_Layer,
		view: ^View,
		geometry: []Screen_Coordinate,
		ground: ^Terrain_Elevation,
		hits: ^[dynamic]Tile_Feature,
	),
	// nil: what the base's passes and style say.
	needs_rendering:          proc(self: ^Render_Layer) -> bool,
	// nil: its evaluation's `repaint`.
	repaint:                  proc(self: ^Render_Layer) -> Repaint,
	// nil: what the style's zoom bounds say.
	supports_zoom:            proc(self: ^Render_Layer, zoom: f64) -> bool,
	// nil: the base's `is_renderable`.
	is_renderable:            proc(self: ^Render_Layer) -> bool,
	// nil: the base's `style_dependencies`.
	style_dependencies:       proc(self: ^Render_Layer) -> mln_style.Dependencies,
	// Destroys the implementation and frees its box.
	destroy:                  proc(self: ^Render_Layer),
}

// Destroys the layer and frees its box. Nil is allowed.
render_layer_destroy :: proc(self: ^Render_Layer) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// What every render layer has. Borrowed: valid while `self` lives.
render_layer_base :: proc(self: ^Render_Layer) -> ^Render_Layer_Base {
	return self.vtable.base(self)
}

// The layer's id. Borrowed: valid until the layer's next restyle.
@(private)
render_layer_id :: proc(self: ^Render_Layer) -> string {
	if self.vtable.id != nil {
		return self.vtable.id(self)
	}
	return mln_style.erased_layer_style_base(render_layer_base(self).style).id
}

// The order the layer draws its source's tiles in.
@(private)
render_layer_tile_order :: proc(self: ^Render_Layer) -> Tile_Order {
	return self.vtable.tile_order(self)
}

// Whether this layer renders its own source's tiles (false for data-only
// modifier layers such as `mln_plugin.Layer_Input.Geometry_Data`).
@(private)
render_layer_renders_source :: proc(self: ^Render_Layer) -> bool {
	return self.vtable.renders_source == nil || self.vtable.renders_source(self)
}

// Makes `style`, the changed style of the layer (of the same id and
// type), the layer's (a new reference), drops the draws, which were built for
// the previous style's values, with the tile values unless the layer keeps
// them (`Layer_Type.RESTYLE_KEEPS_TILES`), and begins transitions to
// the new values. A style of another type leaves the layer's. The next
// encode builds the draws again from the tiles' buckets.
@(private)
render_layer_restyle :: proc(
	self: ^Render_Layer,
	parameters: ^mln_style.Transition_Parameters,
	style: ^mln_style.Erased_Layer_Style,
) {
	self.vtable.restyle(self, parameters, style)
}

// Begins transitions for the paint values that changed since the last
// frame, to those of the layer's style.
@(private)
render_layer_transition :: proc(self: ^Render_Layer, parameters: ^mln_style.Transition_Parameters) {
	self.vtable.transition(self, parameters)
}

// Evaluates the layer's paint values for a frame of `parameters`,
// which the layer completes (`Layer_Type.evaluate`), and sets the
// passes the layer draws in with them.
render_layer_evaluate :: proc(self: ^Render_Layer, parameters: ^mln_style.Property_Evaluation_Parameters) {
	self.vtable.evaluate(self, parameters)
}

// Whether a paint value of the layer is still in transition.
@(private)
render_layer_has_transition :: proc(self: ^Render_Layer) -> bool {
	return self.vtable.has_transition(self)
}

// Whether the layer currently has a cross-faded property (such as a
// pattern or line dasharray) that cross-fades across integer zoom levels.
@(private)
render_layer_uses_crossfade :: proc(self: ^Render_Layer) -> bool {
	return self.vtable.uses_crossfade != nil && self.vtable.uses_crossfade(self)
}

// Whether the layer has a pattern or dasharray property and is in a
// cross-fade.
@(private)
render_layer_has_crossfade :: proc(self: ^Render_Layer) -> bool {
	return self.vtable.has_crossfade(self)
}

// The frame's update of the layer: finds the tiles of `parameters`'
// source the layer draws, which it adds to `parameters.found`, adds the
// passes their buckets were laid out for to the layer's, runs the
// layer's `Layer_Type.update`, and keeps entries for the tiles; or,
// for a type without a source, runs its update without tiles.
@(private)
render_layer_update :: proc(self: ^Render_Layer, parameters: ^Layer_Update_Parameters) {
	self.vtable.update(self, parameters)
}

// Adds to `keys` the keys of the shaders the layer's draws are likely
// to draw with in a frame of `env` (`Layer_Type.shaders`): once the layer
// has values and draws in a pass, and again after a restyle or for
// another projection or environment. If `deferred`, also for a layer outside
// its zoom range, or that draws in no pass but may at another zoom. None
// by default: the layer's draws compile their shaders as they draw. `keys`
// owns what is added.
@(private)
render_layer_add_shaders :: proc(
	self: ^Render_Layer,
	res: Resources,
	env: Shader_Env,
	deferred: bool,
	keys: ^[dynamic]mln_gfx.Shader_Key,
) {
	if self.vtable.add_shaders != nil {
		self.vtable.add_shaders(self, res, env, deferred, keys)
	}
}

// The encode's update of the layer's draws: picks the shader variant
// for the frame's projection, standing on the frame's ground where the
// layer stands and the frame has one, dropping the draws and tile values
// when it changed; drops them of a layer that has nothing to draw, and
// otherwise starts its draws of the frame; for a layer that draws in a
// pass, readies the tile values and runs the layer's
// `Layer_Type.prepare` with the tiles of its type that its update
// found in `source`, or none for a type without a source, and writes
// the buffers of its draws.
@(private)
render_layer_update_draws :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	source: Maybe(Frame_Source_Tiles),
	targets: ^Shared_Targets,
	stores: Frame_Stores,
) {
	self.vtable.update_draws(self, gpu, parameters, source, targets, stores)
}

// Updates the bounds of vertex heights a layer draws, before the frame sets the
// far plane, and whether another volume follows it.
@(private)
render_layer_set_height_range :: proc(self: ^Render_Layer, range: Maybe(mln_style.Range(f32)), under_volume: bool) {
	if self.vtable.set_height_range != nil {
		self.vtable.set_height_range(self, range, under_volume)
	}
}

// How the layer meets terrain (`Layer_Type.TERRAIN`, standing when raised).
@(private)
render_layer_terrain :: proc(self: ^Render_Layer) -> On_Terrain {
	return self.vtable.terrain(self)
}

// Whether the layer stands on terrain and, with its values of the
// frame, draws onto the ground under it
// (`Evaluation.draws_on_ground`): only a layer of a `Layer_Type`
// does.
@(private)
render_layer_draws_on_ground :: proc(self: ^Render_Layer) -> bool {
	return self.vtable.draws_on_ground != nil && self.vtable.draws_on_ground(self)
}

// The geometry drawn with this frame's source data.
@(private)
render_layer_geometry :: proc(self: ^Render_Layer) -> Scene_Geometry {
	return self.vtable.geometry(self)
}

// Whether the layer casts directional shadows into the frame's shadow map.
@(private)
render_layer_casts_shadow :: proc(self: ^Render_Layer) -> bool {
	if self.vtable.casts_shadow != nil {
		return self.vtable.casts_shadow(self)
	}
	return render_layer_base(self).evaluation.casts_shadow
}

// Explicit layer lighting mix in `[0, 1]`, or nil to inherit
// `light.org.maplibre.mlnrs:ground-lighting-mix` for draped ground layers.
@(private, require_results)
render_layer_lighting_mix :: proc(self: ^Render_Layer) -> Maybe(f32) {
	return render_layer_base(self).evaluation.lighting_mix
}

// The layer's lighting mix, or `light`'s mix of the ground where the layer
// has none of its own.
@(private, require_results)
render_layer_resolved_lighting_mix :: proc(self: ^Render_Layer, light: ^Evaluated_Light) -> f32 {
	mix := render_layer_lighting_mix(self).? or_else mln_style.NO_NUMBER
	return mln_style.light_properties_resolved_ground_lighting_mix(light, mix)
}

// Whether the layer's draws can draw into a shared target
// (`Layer_Type.ROUTES`).
@(private)
render_layer_routes :: proc(self: ^Render_Layer) -> bool {
	return self.vtable.routes(self)
}

// Makes `route` the shared target that the frame's draws of the layer
// draw into instead of the map, or with nil the map.
@(private)
render_layer_set_route :: proc(self: ^Render_Layer, route: Maybe(int)) {
	self.vtable.set_route(self, route)
}

// Whether the layer currently draws into a shared target instead of the
// map.
@(private)
render_layer_is_routed :: proc(self: ^Render_Layer) -> bool {
	return self.vtable.is_routed(self)
}

// Whether the frame lends the layer its pass after the layer's main
// group (`Lend_At.Pass`), where the layer draws what the engine
// doesn't know the depth of.
@(private)
render_layer_lends_in_pass :: proc(self: ^Render_Layer) -> bool {
	return self.vtable.lends_in_pass(self)
}

// Whether the layer's blend with its values of the frame reads what is
// drawn beneath it, which a shared target's pass can't give it.
@(private)
render_layer_reads_backdrop :: proc(self: ^Render_Layer) -> bool {
	if self.vtable.reads_backdrop != nil {
		return self.vtable.reads_backdrop(self)
	}
	return reads_backdrop(render_layer_base(self).evaluation.blend)
}

// Whether the layer blends with what is under it otherwise than by
// covering it, with its values of the frame: a layer blend
// (`mln_style.Style_Layer_Type_Type.layer_blend`) other than `.Normal`.
@(private)
render_layer_blends :: proc(self: ^Render_Layer) -> bool {
	if self.vtable.blends != nil {
		return self.vtable.blends(self)
	}
	return render_layer_base(self).evaluation.blend != .Normal
}

// Custom terrain surface shading for the layer's drapes
// (`Layer_Type.surface_shading`), or nil. Borrowed: valid while `self` lives.
@(private)
render_layer_surface_shading :: proc(self: ^Render_Layer, frame: ^Layer_Frame) -> ^Surface_Shading {
	return self.vtable.surface_shading(self, frame)
}

// Where the tiles the layer's update found are among the frame's
// (`Layer_Update_Parameters.found`); nil for a type without a
// source.
@(private)
render_layer_found :: proc(self: ^Render_Layer) -> Maybe(support.Range(int)) {
	return self.vtable.found(self)
}

// The encode's update of the layer's draws into `drape`, `draws`, as
// `render_layer_update_draws` makes the frame's, with the
// drape's `parameters`, from the tiles of `source` the layer's update
// found that overlap the drape's tile
// (`frame_source_tiles_overlapping`), or from the drape's tile itself
// for a type without a source that picks its tiles, in the Mercator
// projection, a drape's. The drape draws the layer's tile values,
// which the frame's other drapes share: for a layer that picks its
// tiles, those of the tiles of every drape.
@(private)
render_layer_update_drape_draws :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	source: Maybe(Frame_Source_Tiles),
	drape: Drape_Tile,
	draws: ^Draws,
) {
	self.vtable.update_drape_draws(self, gpu, parameters, source, drape, draws)
}

// Records that the buckets in `changed` changed, for the tiles whose
// values were made from them.
@(private)
render_layer_mark_changed :: proc(self: ^Render_Layer, changed: ^Changed_Buckets) {
	self.vtable.mark_changed(self, changed)
}

// Moves the layer's value of each tile to the tile `wrap_delta` world
// copies east of it: the tiles are the same ones under new ids once the
// map's center has crossed the antimeridian, and their values stay
// rather than being made again.
@(private)
render_layer_handle_wrap_jump :: proc(self: ^Render_Layer, wrap_delta: i16) {
	self.vtable.handle_wrap_jump(self, wrap_delta)
}

// Includes the layer in the frame's drawing or excludes it. A layer
// excluded drops its draws and its tiles with their values, previous
// ones too: its updates don't run until it is included again, and they
// then rebuild everything from the source's tiles.
@(private)
render_layer_set_renderable :: proc(self: ^Render_Layer, renderable: bool) {
	self.vtable.set_renderable(self, renderable)
}

// Holds the files that the layer's paint resource properties name, of
// its dynamic layer type, through `hold`, when the frame draws the
// layer (`drawn`), and lets go of them otherwise. When `retry_failed` is
// set, restarts any transiently failed resources in the reconciled set.
// Returns whether every held paint resource has settled (loaded or
// failed). The layer owns what `hold` returns.
@(private)
render_layer_update_paint_resources :: proc(
	self: ^Render_Layer,
	drawn, retry_failed: bool,
	hold: support.Closure(
		proc(env: rawptr, layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref) -> Held_Resources,
	),
) -> bool {
	if self.vtable.update_paint_resources == nil {
		return true
	}
	return self.vtable.update_paint_resources(self, drawn, retry_failed, hold)
}

// Changes whenever the layer's paint resources change, load, or fail
// (for terrain drape cache invalidation).
@(private)
render_layer_paint_resources_revision :: proc(self: ^Render_Layer) -> [2]u64 {
	if self.vtable.paint_resources_revision == nil {
		return {0, 0}
	}
	return self.vtable.paint_resources_revision(self)
}

// Drops the layer's tile values, previous ones too, and the frame's
// draws of the layer, which then let go of what they kept for the
// values' meshes. The tiles stay.
@(private)
render_layer_remove_all_draws :: proc(self: ^Render_Layer) {
	self.vtable.remove_all_draws(self)
}

// Drops the map frame's draws of the layer, which a frame over terrain
// draws only in drapes; its tile values stay, for the drapes.
@(private)
render_layer_remove_frame_draws :: proc(self: ^Render_Layer) {
	self.vtable.remove_frame_draws(self)
}

// Drops the layer's values of tiles that left the frame. Those of the frame's
// tiles stay.
@(private)
render_layer_clear_offscreen :: proc(self: ^Render_Layer) {
	if self.vtable.clear_offscreen != nil {
		self.vtable.clear_offscreen(self)
	}
}

// The main draw group, where an isolated ground receiver takes its shadow.
// Borrowed: valid while the layer lives.
@(private, require_results)
render_layer_main_group :: proc(self: ^Render_Layer) -> ^Group {
	return self.vtable.main_group(self)
}

// The layer's draws of the frame, or nil unless the frame draws the layer.
// Borrowed: valid until the layer's draws change.
@(private, require_results)
render_layer_frame_draws :: proc(self: ^Render_Layer) -> ^Draws {
	return self.vtable.frame_draws(self) if self.vtable.frame_draws != nil else nil
}

// The groups of the layer's draws of the frame that take a place
// in the layers' order and depth, in drawing order: none unless the
// frame draws the layer. They are the groups `render_layer_upload` and
// `render_layer_render` upload and draw. Borrowed: valid until the layer's
// draws change.
@(private, require_results)
render_layer_draw_groups :: proc(self: ^Render_Layer) -> []Group {
	return self.vtable.draw_groups(self)
}

// The layer's shadow-caster draw group, or nil if it has no shadow draws.
// Borrowed: valid until the layer's draws change.
@(private, require_results)
render_layer_shadow_group :: proc(self: ^Render_Layer) -> ^Group {
	return self.vtable.shadow_group(self)
}

// Uploads the meshes and per-draw projections of the layer's draws,
// before the frame draws them.
@(private)
render_layer_upload :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	clip_depth: Maybe(Clip_Layer_Depth),
) {
	self.vtable.upload(self, gpu, context_, clip_depth)
}

// Draws the layer's shadow-caster draws into the open depth-only shadow pass.
@(private)
render_layer_render_shadows :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	cascade: Shadow_Cascade,
) {
	self.vtable.render_shadows(self, gpu, parameters, cascade)
}

// Draws the pass's draws of the layer's groups into the open pass of
// `gpu`, the context's, in `order`, each at its depth, and, in the
// translucent pass, lends the layer the pass after its main group where
// its draws asked for it (`Lend_At.Pass`): the map's pass, or with
// `routed` the pass of the shared target the layer is routed into. In
// the other, the layer takes its depth and draws nothing.
@(private)
render_layer_render :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	order: Draw_Order,
	routed: bool,
) {
	self.vtable.render(self, gpu, parameters, order, routed)
}

// Before the frame's passes, outside any pass of `gpu`, the context's:
// draws into the targets of the layer's draws of the frame
// (`draws_target`), and then lends the layer the frame's commands
// where its draws asked for them (`Lend_At.Before_Passes`).
@(private)
render_layer_before_passes :: proc(self: ^Render_Layer, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	self.vtable.before_passes(self, gpu, parameters)
}

// See `Layer_Type.hit`.
@(private)
render_layer_hit :: proc(
	self: ^Render_Layer,
	region: ^Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> Hit {
	return self.vtable.hit(self, region, feature, geometry, feature_state)
}

// See `Layer_Type.hit_frame`: what `geometry`, in `view`'s logical pixels, hits
// of what the layer shows, over `ground` where the map has terrain, else nil.
// Nothing for a layer the last update wouldn't draw. `hits` owns what is added.
@(private)
render_layer_hit_frame :: proc(
	self: ^Render_Layer,
	view: ^View,
	geometry: []Screen_Coordinate,
	ground: ^Terrain_Elevation,
	hits: ^[dynamic]Tile_Feature,
) {
	self.vtable.hit_frame(self, view, geometry, ground, hits)
}

// Whether the layer draws in a pass and is visible.
@(private)
render_layer_needs_rendering :: proc(self: ^Render_Layer) -> bool {
	if self.vtable.needs_rendering != nil {
		return self.vtable.needs_rendering(self)
	}
	base := render_layer_base(self)
	return base.passes != {} && mln_style.erased_layer_style_base(base.style).visibility != .None
}

// What the layer's last evaluation asked for: another frame on the next
// vsync, or when it changes next on its own.
render_layer_repaint :: proc(self: ^Render_Layer) -> Repaint {
	if self.vtable.repaint != nil {
		return self.vtable.repaint(self)
	}
	return render_layer_base(self).evaluation.repaint
}

// Whether the layer draws at `zoom`. A minimum zoom of 0 is no
// minimum: the globe zooms below 0 toward the poles.
@(private)
render_layer_supports_zoom :: proc(self: ^Render_Layer, zoom: f64) -> bool {
	if self.vtable.supports_zoom != nil {
		return self.vtable.supports_zoom(self, zoom)
	}
	zoom_or_zero := 0.0 if zoom < 0.0 else zoom
	style := mln_style.erased_layer_style_base(render_layer_base(self).style)
	return style.min_zoom <= zoom_or_zero && zoom < style.max_zoom
}

// Whether the frame draws the layer.
@(private)
render_layer_is_renderable :: proc(self: ^Render_Layer) -> bool {
	if self.vtable.is_renderable != nil {
		return self.vtable.is_renderable(self)
	}
	return render_layer_base(self).is_renderable
}

// What the layer's paint values depend on.
@(private)
render_layer_style_dependencies :: proc(self: ^Render_Layer) -> mln_style.Dependencies {
	if self.vtable.style_dependencies != nil {
		return self.vtable.style_dependencies(self)
	}
	return render_layer_base(self).style_dependencies
}

// The `Render_Layer` vtable of `Hosted(L, S, I, T)`: one constant vtable per
// layer type. The slots that it leaves nil take the defaults of
// `Render_Layer_VTable`.
@(private = "file")
hosted_vtable :: proc($L, $S, $I, $T: typeid) -> ^Render_Layer_VTable {
	self_of :: proc(s: ^Render_Layer) -> ^Hosted(L, S, I, T) {
		return container_of(s, Hosted(L, S, I, T), "render_layer")
	}
	@(static, rodata)
	vtable := Render_Layer_VTable {
		base = proc(s: ^Render_Layer) -> ^Render_Layer_Base {
			self := self_of(s)
			return &self.base
		},
		tile_order = proc(s: ^Render_Layer) -> Tile_Order {
			return self_of(s).type.TILE_ORDER
		},
		restyle = proc(
			s: ^Render_Layer,
			parameters: ^mln_style.Transition_Parameters,
			style: ^mln_style.Erased_Layer_Style,
		) {
			self := self_of(s)
			self.shaders_added = nil
			self.shaders_ahead = nil
			if self.type.RESTYLE_KEEPS_TILES {
				draws_clear(&self.draws)
				self.draws_dirty = true
				self.prepared_epochs = nil
				tile_map_reset_built(&self.tiles)
			} else {
				hosted_retire_draws(self)
			}
			if recovered := mln_style.layer_style_recover(S, style); recovered != nil {
				support.arc_release(self.values.style)
				self.values.style = recovered
				previous := self.base.style
				self.base.style = mln_style.erased_layer_style_retain(style)
				mln_style.erased_layer_style_release(previous)
			}
			hosted_transition(self, parameters)
		},
		transition = proc(s: ^Render_Layer, parameters: ^mln_style.Transition_Parameters) {
			hosted_transition(self_of(s), parameters)
		},
		evaluate = proc(s: ^Render_Layer, parameters: ^mln_style.Property_Evaluation_Parameters) {
			self := self_of(s)
			evaluated := layer_values_evaluate(&self.values, parameters, hosted_uses_crossfade(self))
			evaluation := EVALUATION_TRANSLUCENT
			if self.type.evaluate != nil {
				evaluation = self.type.evaluate(
					&self.layer,
					{values = &self.values, parameters = parameters, evaluated = evaluated},
				)
			}
			layer_blend := self.type.style.layer_blend
			evaluation.blend = layer_blend(&evaluated.paint) if layer_blend != nil else .Normal
			self.base.passes = evaluation_passes(evaluation)
			self.base.evaluation = evaluation
			self.draws_dirty = true
			evaluated.render_passes = self.base.passes
			if !evaluation.changed && evaluated_layer_equal(evaluated, self.values.evaluated) {
				// Whoever has the last values keeps them.
				support.arc_release(evaluated)
				return
			}
			layer_values_set_evaluated(&self.values, &self.base, evaluated)
			tile_map_reset_built(&self.tiles)
		},
		has_transition = proc(s: ^Render_Layer) -> bool {
			self := self_of(s)
			has_transition := self.type.style.paint_set.has_transition
			return has_transition != nil && has_transition(&self.values.transitioning)
		},
		uses_crossfade = proc(s: ^Render_Layer) -> bool {
			return hosted_uses_crossfade(self_of(s))
		},
		has_crossfade = proc(s: ^Render_Layer) -> bool {
			self := self_of(s)
			return hosted_uses_crossfade(self) && self.values.evaluated.crossfade.t != 1.0
		},
		update = proc(s: ^Render_Layer, parameters: ^Layer_Update_Parameters) {
			self := self_of(s)
			base := &self.base
			image_dependencies_clear(&base.image_dependencies)
			cx := Render_Layer_Update_Cx(S) {
				values             = &self.values,
				parameters         = parameters,
				picked             = &self.picked,
				draws_dirty        = &self.draws_dirty,
				picks_tiles        = self.type.PICKS_TILES,
				image_dependencies = &base.image_dependencies,
			}
			self.retains = parameters.retain_offscreen
			if !has_tiles(I) {
				if !self.retains {
					tile_map_clear_offscreen(&self.tiles)
				}
				if self.type.update != nil {
					self.type.update(&self.layer, &cx, nil)
				}
				return
			}
			updates := self.type.update != nil
			if updates && self.type.wants_update != nil {
				updates = self.type.wants_update(&self.layer, &self.values)
			}
			prev_passes := base.passes
			base.passes = evaluation_passes(base.evaluation)
			start := len(parameters.found)
			tiles: []Frame_Tile(I) // none where the layer doesn't update
			ids: []Overscaled_Tile_ID
			casters := render_layer_casts_shadow(s)
			if source, order, ok := layer_update_parameters_tiles(parameters, self.type.TILE_ORDER, casters); ok {
				layer_id := mln_style.erased_layer_style_base(base.style).id
				if updates {
					tiles = frame_source_tiles_find(source, I, order, layer_id, parameters.found)
					ids = make([]Overscaled_Tile_ID, len(tiles), context.temp_allocator)
					for tile, i in tiles {
						ids[i] = frame_tile_id(tile)
						if data, holds := tile.data.?; holds {
							base.passes |= input_find_passes(I, data)
						}
					}
				} else {
					passes: Passes
					ids, passes = frame_source_tiles_find_ids(source, I, order, layer_id, parameters.found)
					base.passes |= passes
				}
			}
			base.found = {start, len(parameters.found)}
			if base.passes != prev_passes {
				self.draws_dirty = true
			}
			if len(ids) == 0 {
				if !tile_map_is_empty(&self.tiles) {
					if updates {
						self.type.update(&self.layer, &cx, nil)
					}
					self.draws_dirty = true
				}
			} else if updates {
				self.type.update(&self.layer, &cx, tiles)
			}
			if tile_map_set_tiles(&self.tiles, ids, self.retains) {
				self.draws_dirty = true
			}
			layer_update_parameters_prune_offscreen(parameters, &self.tiles, &self.removals)
		},
		add_shaders = proc(
			s: ^Render_Layer,
			res: Resources,
			env: Shader_Env,
			deferred: bool,
			keys: ^[dynamic]mln_gfx.Shader_Key,
		) {
			self := self_of(s)
			projection := mln_gfx.Projection_Variant.Mercator
			if meets := hosted_terrain(self); !env.terrain || !on_terrain_drapes(meets) {
				projection = mln_gfx.projection_variant_make(env.globe, env.terrain && on_terrain_stands(meets))
			}
			added := Shaders_Added{projection, env}
			draws := self.values.evaluated.render_passes != {}
			if deferred {
				draws ||= .Zoom in self.base.style_dependencies
				if !draws || self.shaders_added == added || self.shaders_ahead == added {
					return
				}
				self.shaders_ahead = added
			} else {
				if !draws || self.shaders_added == added {
					return
				}
				self.shaders_added = added
			}
			if self.type.shaders == nil {
				return
			}
			cx := Shaders_Cx(S) {
				base       = &self.base,
				values     = &self.values,
				res        = res,
				projection = projection,
				env        = env,
				keys       = keys,
			}
			self.type.shaders(&self.layer, &cx)
		},
		update_draws = proc(
			s: ^Render_Layer,
			gpu: ^mln_gfx.Gpu,
			parameters: ^Paint_Parameters,
			source: Maybe(Frame_Source_Tiles),
			targets: ^Shared_Targets,
			stores: Frame_Stores,
		) {
			self := self_of(s)
			use_frame_projection :: proc(self: ^Hosted(L, S, I, T), parameters: ^Paint_Parameters) {
				stands := on_terrain_stands(hosted_terrain(self)) && parameters.ground != nil
				globe := view_is_globe(&parameters.transform_params.view)
				hosted_use_projection_variant(self, mln_gfx.projection_variant_make(globe, stands))
			}
			if !has_tiles(I) {
				use_frame_projection(self, parameters)
				// A layer that picks tiles draws those its update picked.
				if self.type.PICKS_TILES && tile_map_set_tiles(&self.tiles, self.picked[:], self.retains) {
					self.draws_dirty = true
				}
				if self.type.PICKS_TILES && tile_map_is_empty(&self.tiles) {
					hosted_remove_frame_draws(self)
				} else {
					hosted_draw(self, gpu, parameters, nil, nil, targets, stores)
				}
				return
			}
			if frame_tiles, ok := source.?; ok {
				found := frame_source_tiles_found(frame_tiles, self.base.found)
				if len(found) != 0 {
					use_frame_projection(self, parameters)
					tiles := frame_source_tiles_at(frame_tiles, I, found, render_layer_id(&self.render_layer))
					hosted_draw(self, gpu, parameters, tiles, frame_tiles.occluders, targets, stores)
					return
				}
			}
			hosted_remove_frame_draws(self)
		},
		set_height_range = proc(s: ^Render_Layer, range: Maybe(mln_style.Range(f32)), under_volume: bool) {
			self := self_of(s)
			heights, raised := range.?
			writes_late_depth := raised && under_volume
			if self.base.writes_late_depth != writes_late_depth {
				self.base.writes_late_depth = writes_late_depth
				self.draws_dirty = true
			}
			if self.base.raised != raised {
				hosted_retire_draws(self)
				self.shaders_added = nil
				self.shaders_ahead = nil
				self.base.raised = raised
			}
			self.base.elevation_bounds = {heights.min, heights.max}
		},
		terrain = proc(s: ^Render_Layer) -> On_Terrain {
			return hosted_terrain(self_of(s))
		},
		draws_on_ground = proc(s: ^Render_Layer) -> bool {
			return hosted_draws_on_ground(self_of(s))
		},
		geometry = proc(s: ^Render_Layer) -> Scene_Geometry {
			self := self_of(s)
			if self.type.VOLUME {
				return .Volume
			}
			return .Raised if self.base.raised else .Planar
		},
		casts_shadow = proc(s: ^Render_Layer) -> bool {
			self := self_of(s)
			return self.base.evaluation.casts_shadow && (!self.type.DRAWS_HEIGHTS || self.base.raised)
		},
		routes = proc(s: ^Render_Layer) -> bool {
			self := self_of(s)
			return (self.type.ROUTES.? or_else !self.type.VOLUME) && !self.base.raised
		},
		set_route = proc(s: ^Render_Layer, route: Maybe(int)) {
			self := self_of(s)
			if self.base.route != route {
				self.base.route = route
				self.draws_dirty = true
			}
		},
		is_routed = proc(s: ^Render_Layer) -> bool {
			return self_of(s).base.route != nil
		},
		lends_in_pass = proc(s: ^Render_Layer) -> bool {
			self := self_of(s)
			return self.base.is_renderable && self.draws.lends[.Pass]
		},
		surface_shading = proc(s: ^Render_Layer, frame: ^Layer_Frame) -> ^Surface_Shading {
			self := self_of(s)
			if self.type.surface_shading == nil {
				return nil
			}
			return self.type.surface_shading(&self.layer, &self.values, frame)
		},
		found = proc(s: ^Render_Layer) -> Maybe(support.Range(int)) {
			self := self_of(s)
			if !has_tiles(I) {
				return nil
			}
			return self.base.found
		},
		update_drape_draws = proc(
			s: ^Render_Layer,
			gpu: ^mln_gfx.Gpu,
			parameters: ^Paint_Parameters,
			source: Maybe(Frame_Source_Tiles),
			drape: Drape_Tile,
			draws: ^Draws,
		) {
			self := self_of(s)
			drape := drape
			// Only a layer that drapes, or that draws onto the ground it stands
			// on, draws in a drape.
			if on_terrain_drapes(hosted_terrain(self)) {
				// A drape is flat: the layer's draws are Mercator's.
				hosted_use_projection_variant(self, .Mercator)
			} else {
				on_ground := hosted_draws_on_ground(self)
				assert(on_ground, "a layer that doesn't drape in a drape")
				if !on_ground {
					return
				}
			}
			into := Draws_For_Drape {
				draws   = draws,
				tile_id = &drape.tile,
			}
			if !has_tiles(I) {
				if self.type.PICKS_TILES {
					tile_map_set_tiles(&self.tiles, drape.tiles)
				}
				hosted_draw(self, gpu, parameters, nil, nil, into, drape.stores)
				return
			}
			tiles: []Frame_Tile(I)
			occluders := make([dynamic]Unwrapped_Tile_ID, context.temp_allocator)
			if frame_tiles, ok := source.?; ok {
				drape_id := overscaled_tile_id_to_unwrapped(drape.tile)
				tiles = frame_source_tiles_overlapping(
					frame_tiles,
					I,
					self.base.found,
					render_layer_id(&self.render_layer),
					drape_id,
					drape.globe,
				)
				it := frame_source_tiles_overlapping_occluders(frame_tiles, drape_id, drape.globe)
				for occluder in frame_source_tiles_overlapping_occluders_next(&it) {
					append(&occluders, occluder)
				}
			}
			if len(tiles) == 0 {
				draws_clear(draws)
			} else {
				hosted_draw(self, gpu, parameters, tiles, occluders[:], into, drape.stores)
			}
		},
		mark_changed = proc(s: ^Render_Layer, changed: ^Changed_Buckets) {
			self := self_of(s)
			if tile_map_mark_changed(&self.tiles, changed) {
				self.draws_dirty = true
			}
		},
		handle_wrap_jump = proc(s: ^Render_Layer, wrap_delta: i16) {
			self := self_of(s)
			tile_map_shift_wraps(&self.tiles, wrap_delta)
			self.draws_dirty = true
		},
		set_renderable = proc(s: ^Render_Layer, renderable: bool) {
			self := self_of(s)
			self.base.is_renderable = renderable
			self.draws_dirty = true
			self.prepared_epochs = nil
			if !renderable {
				image_dependencies_clear(&self.base.image_dependencies)
				tile_map_clear_tiles(&self.tiles)
				draws_clear(&self.draws)
				clear(&self.clip_occluders)
			}
		},
		remove_all_draws = proc(s: ^Render_Layer) {
			hosted_remove_all_draws(self_of(s))
		},
		remove_frame_draws = proc(s: ^Render_Layer) {
			hosted_remove_frame_draws(self_of(s))
		},
		clear_offscreen = proc(s: ^Render_Layer) {
			self := self_of(s)
			tile_map_clear_offscreen(&self.tiles, self.allocator)
			draws_sweep_bindings(&self.draws)
		},
		main_group = proc(s: ^Render_Layer) -> ^Group {
			return &self_of(s).draws.main
		},
		frame_draws = proc(s: ^Render_Layer) -> ^Draws {
			self := self_of(s)
			return &self.draws if self.base.is_renderable else nil
		},
		draw_groups = proc(s: ^Render_Layer) -> []Group {
			self := self_of(s)
			return draws_groups(&self.draws) if self.base.is_renderable else nil
		},
		shadow_group = proc(s: ^Render_Layer) -> ^Group {
			self := self_of(s)
			return draws_shadow_group(&self.draws) if self.base.is_renderable else nil
		},
		upload = proc(
			s: ^Render_Layer,
			gpu: ^mln_gfx.Gpu,
			context_: ^Draw_Context,
			clip_depth: Maybe(Clip_Layer_Depth),
		) {
			self := self_of(s)
			if self.base.is_renderable {
				draws_upload(&self.draws, gpu, context_, clip_depth)
			}
		},
		render_shadows = proc(
			s: ^Render_Layer,
			gpu: ^mln_gfx.Gpu,
			parameters: ^Paint_Parameters,
			cascade: Shadow_Cascade,
		) {
			self := self_of(s)
			if self.base.is_renderable {
				draws_render_shadows(&self.draws, gpu, parameters, cascade)
			}
		},
		render = proc(
			s: ^Render_Layer,
			gpu: ^mln_gfx.Gpu,
			parameters: ^Paint_Parameters,
			order: Draw_Order,
			routed: bool,
		) {
			self := self_of(s)
			if !self.base.is_renderable {
				return
			}
			if (self.base.route != nil) != routed {
				draws_skip(&self.draws, parameters, order)
			} else if draws_render_main(&self.draws, gpu, parameters) {
				if self.draws.lends[.Pass] && parameters.pass_state.pass == .Translucent {
					lend(self.type, &self.layer, gpu, parameters, .Pass)
				}
				draw_order_step(order, parameters)
			}
		},
		before_passes = proc(s: ^Render_Layer, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
			self := self_of(s)
			if !self.base.is_renderable {
				return
			}
			draws_render_targets(&self.draws, gpu, parameters)
			if self.draws.lends[.Before_Passes] {
				lend(self.type, &self.layer, gpu, parameters, .Before_Passes)
			}
		},
		hit = proc(
			s: ^Render_Layer,
			region: ^Query_Region,
			feature: ^mln_style.Geometry_Tile_Feature,
			geometry: ^mln_style.Tile_Feature_Geometry_Collection,
			feature_state: ^mln_style.Feature_State,
		) -> Hit {
			context.allocator = self_of(s).allocator // the type's `hit`'s
			self := self_of(s)
			if self.type.hit == nil {
				return Hit_Miss{}
			}
			return self.type.hit(&self.layer, &self.values, region, feature, geometry, feature_state)
		},
		hit_frame = proc(
			s: ^Render_Layer,
			view: ^View,
			geometry: []Screen_Coordinate,
			ground: ^Terrain_Elevation,
			hits: ^[dynamic]Tile_Feature,
		) {
			context.allocator = self_of(s).allocator // the type's `hit_frame`'s
			self := self_of(s)
			if !self.base.is_renderable || self.type.hit_frame == nil {
				return
			}
			_, flat := hosted_terrain(self).(On_Terrain_Flat)
			query := Frame_Query(S) {
				values   = &self.values,
				view     = view,
				geometry = geometry,
				ground   = nil if flat else ground,
			}
			self.type.hit_frame(&self.layer, &query, hits)
		},
		destroy = proc(s: ^Render_Layer) {
			self := self_of(s)
			allocator := self.allocator
			hosted_destroy(self)
			free(self, allocator)
		},
	}
	return &vtable
}

@(private = "file")
hosted_transition :: proc(self: ^Hosted($L, $S, $I, $T), parameters: ^mln_style.Transition_Parameters) {
	values := &self.values
	prior := values.transitioning
	values.transitioning = {}
	if transitioned := self.type.style.paint_set.transitioned; transitioned != nil {
		style := values.style
		paint, changed := layer_paint_for_evaluation(style)
		values.transitioning = transitioned(&paint if changed else &style.paint, parameters, prior)
		if changed {
			style.type.destroy_paint(&paint)
		}
	}
	self.base.style_dependencies = layer_values_dependencies(values)
}

@(private = "file")
hosted_uses_crossfade :: proc(self: ^Hosted($L, $S, $I, $T)) -> bool {
	return self.type.crossfades != nil && self.type.crossfades(&self.values)
}

// How the layer meets terrain: standing when raised, else as its type does.
@(private = "file")
hosted_terrain :: proc(self: ^Hosted($L, $S, $I, $T)) -> On_Terrain {
	return Render_Layer_Ground_Depth.None if self.base.raised else self.type.TERRAIN
}

@(private = "file")
hosted_draws_on_ground :: proc(self: ^Hosted($L, $S, $I, $T)) -> bool {
	return on_terrain_stands(hosted_terrain(self)) && self.base.evaluation.draws_on_ground
}

@(private = "file")
hosted_remove_all_draws :: proc(self: ^Hosted($L, $S, $I, $T)) {
	tile_map_clear(&self.tiles)
	hosted_remove_frame_draws(self)
}

@(private = "file")
hosted_remove_frame_draws :: proc(self: ^Hosted($L, $S, $I, $T)) {
	draws_clear(&self.draws)
	self.draws_dirty = true
	self.prepared_epochs = nil
	clear(&self.clip_occluders)
}
