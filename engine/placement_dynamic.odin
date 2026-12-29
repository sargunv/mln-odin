package mln_engine

// Engine-owned placement participant for dynamic / plugin layers whose
// `Dynamic_Layer_Config.participates_in_placement` is `true`.
//
// Interleaves in style order with built-in `symbol` layers on the shared
// `Collision_Index`, supporting `Overlap.{Never, Always, Cooperative}`,
// `ignore_placement`, `pitch_with_map`, `rotate_with_map`, screen-space
// translations, `box_scale`, terrain height & occlusion, `Map_Mode.Tile`
// border-crossing placement, cross-tile deduplication, continuous fade
// continuity, collision debug shapes, and `query_rendered_features`.

import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Cross-tile deduplication identity: `(layer_hash, world_wrap, cross_tile_key)`.
// Scoping by `world_wrap` deduplicates overlapping tiles within the same world
// copy without suppressing separate visible world copies on a flat map.
//
// A map key: `==` and Odin's map hashing compare the memory of a struct of
// plain fields, its padding too, so make one as a whole literal, never field
// by field.
@(private = "file")
Cross_Tile_Id :: struct {
	layer_hash:     u64,
	wrap:           i16,
	cross_tile_key: u64, // Never 0.
}

@(private = "file")
Item_Key :: union #no_nil {
	Item_Key_Bucket_Item,
	Cross_Tile_Id,
}

// An item without a cross-tile key: its bucket's instance id and its index
// there.
@(private = "file")
Item_Key_Bucket_Item :: struct {
	bucket_instance_id: u32,
	item_index:         u32,
}

@(private, require_results)
hash_layer_id :: proc(id: string) -> u64 {
	hasher := support.hasher_make()
	support.hasher_write_string(&hasher, id)
	return support.hasher_finish(&hasher)
}

// A `cross_tile_key` of 0 is none.
@(private = "file", require_results)
item_key :: proc(
	layer_hash: u64,
	wrap: i16,
	bucket_instance_id: u32,
	item_index: int,
	cross_tile_key: u64,
) -> Item_Key {
	if cross_tile_key != 0 {
		return Cross_Tile_Id{layer_hash = layer_hash, wrap = wrap, cross_tile_key = cross_tile_key}
	}
	return Item_Key_Bucket_Item{bucket_instance_id = bucket_instance_id, item_index = u32(item_index)}
}

// `id` in the world copy `wrap`.
@(private = "file", require_results)
cross_tile_id_in_wrap :: proc(id: Cross_Tile_Id, wrap: i16) -> Cross_Tile_Id {
	return {layer_hash = id.layer_hash, wrap = wrap, cross_tile_key = id.cross_tile_key}
}

// Free it with `bucket_placement_data_destroy`.
@(private)
Bucket_Placement_Data :: struct {
	bucket:        Bucket_Key,
	tile:          Placed_Tile,
	feature_index: ^Query_Feature_Index, // Strong. May be nil.
	source_layer:  ^support.Shared_String, // Strong.
	leader_id:     ^support.Shared_String, // Strong.
}

// The copy shares the feature index and both names. Free it with
// `bucket_placement_data_destroy`.
@(private = "file", require_results)
bucket_placement_data_clone :: proc(self: ^Bucket_Placement_Data) -> Bucket_Placement_Data {
	return {
		bucket = self.bucket,
		tile = self.tile,
		feature_index = support.arc_clone(self.feature_index),
		source_layer = support.arc_clone(self.source_layer),
		leader_id = support.arc_clone(self.leader_id),
	}
}

@(private = "file")
bucket_placement_data_destroy :: proc(self: ^Bucket_Placement_Data) {
	support.arc_release(self.feature_index)
	support.arc_release(self.source_layer)
	support.arc_release(self.leader_id)
	self^ = {}
}

// Whether both are the same bucket in the same tile, whatever its feature index
// and names.
@(private = "file", require_results)
bucket_placement_data_equal :: proc(a, b: ^Bucket_Placement_Data) -> bool {
	return a.bucket == b.bucket && placed_tile_equal(&a.tile, &b.tile)
}

// Free it with `dynamic_layer_frame_destroy`.
@(private = "file")
Dynamic_Layer_Frame :: struct {
	key:        int,
	layer_hash: u64,
	style:      ^mln_style.Erased_Layer_Style, // Strong.
	params:     Dynamic_Placement_Params,
	buckets:    [dynamic]Bucket_Placement_Data, // Owned.
}

@(private = "file")
dynamic_layer_frame_destroy :: proc(self: ^Dynamic_Layer_Frame) {
	mln_style.erased_layer_style_release(self.style)
	dynamic_layer_frame_clear_buckets(self)
	delete(self.buckets)
	self^ = {}
}

@(private = "file")
dynamic_layer_frame_clear_buckets :: proc(self: ^Dynamic_Layer_Frame) {
	support.destroy_all(self.buckets[:], bucket_placement_data_destroy)
	clear(&self.buckets)
}

// Free it with `placed_dynamic_bucket_destroy`.
@(private)
Placed_Dynamic_Bucket :: struct {
	layer:       int,
	layer_hash:  u64,
	params:      Dynamic_Placement_Params,
	bucket_id:   Simple_Identity,
	instance_id: u32,
	data:        Bucket_Placement_Data, // Owned.
}

// The copy shares what `data` shares. Free it with
// `placed_dynamic_bucket_destroy`.
@(private, require_results)
placed_dynamic_bucket_clone :: proc(self: ^Placed_Dynamic_Bucket) -> Placed_Dynamic_Bucket {
	copied := self^
	copied.data = bucket_placement_data_clone(&self.data)
	return copied
}

@(private)
placed_dynamic_bucket_destroy :: proc(self: ^Placed_Dynamic_Bucket) {
	bucket_placement_data_destroy(&self.data)
	self^ = {}
}

// Compares copies of the parameters: behind one pointer, a NaN would equal
// itself.
@(private = "file", require_results)
placed_dynamic_bucket_equal :: proc(a, b: ^Placed_Dynamic_Bucket) -> bool {
	params_a, params_b := a.params, b.params
	return(
		a.layer == b.layer &&
		a.layer_hash == b.layer_hash &&
		params_a == params_b &&
		a.bucket_id == b.bucket_id &&
		a.instance_id == b.instance_id &&
		bucket_placement_data_equal(&a.data, &b.data) \
	)
}

@(private = "file")
placed_dynamic_buckets_clear :: proc(buckets: ^[dynamic]Placed_Dynamic_Bucket) {
	support.destroy_all(buckets[:], placed_dynamic_bucket_destroy)
	clear(buckets)
}

// Per-world-copy placement state for a canonical `Dynamic_Bucket`. Free it with
// `placed_dynamic_bucket_state_destroy`.
@(private = "file")
Placed_Dynamic_Bucket_State :: struct {
	instance_id: u32,
	version:     u64,
	states:      [dynamic]Dynamic_Placement_State, // Owned.
}

@(private = "file")
placed_dynamic_bucket_state_destroy :: proc(self: ^Placed_Dynamic_Bucket_State) {
	delete(self.states)
	self^ = {}
}

@(private = "file")
Run_Placement :: struct {
	placed:    bool,
	offscreen: bool,
}

// The instance id of a bucket and the index of one of its items, the owner of a
// cross-tile key in `cross_tile_winners`.
//
// Also a map key, in `Placement_Run.crossing_handled`: make one as a whole
// literal, as a `Cross_Tile_Id`.
@(private = "file")
Dynamic_Placement_Cross_Tile_Winner :: struct {
	bucket_instance_id: u32,
	item_index:         int,
}

// The placement being made. Its maps come from the allocator of the
// `Dynamic_Placement` it is in, whose `dynamic_placement_make` makes them. Free
// it with `placement_run_destroy`.
@(private = "file")
Placement_Run :: struct {
	prev:               Maybe(map[Item_Key]Opacity_State), // Owned.
	next:               map[Item_Key]Run_Placement, // Owned.
	cross_tile_winners: map[Cross_Tile_Id]Dynamic_Placement_Cross_Tile_Winner, // Owned.
	crossing_handled:   map[Dynamic_Placement_Cross_Tile_Winner]struct{}, // Owned.
}

@(private = "file")
placement_run_destroy :: proc(self: ^Placement_Run) {
	if prev, ok := self.prev.?; ok {
		delete(prev)
	}
	delete(self.next)
	delete(self.cross_tile_winners)
	delete(self.crossing_handled)
	self^ = {}
}

// Records the item of `key` as not placed, unless the placement already says
// how it placed.
@(private = "file")
placement_run_keep_unplaced :: proc(self: ^Placement_Run, key: Item_Key) {
	if key not_in self.next {
		self.next[key] = {}
	}
}

// Engine-owned placement participant for one placing `Dynamic_Layer_Type`.
//
// A movable value, whose `Erased_Placement` is `&placement.erased_placement`;
// free it with `dynamic_placement_destroy`. One that `erased_placement_destroy`
// frees is boxed, `new_clone(dynamic_placement_make(name, allocator),
// allocator)`, with one allocator for both.
@(private)
Dynamic_Placement :: struct {
	erased_placement:     Erased_Placement,
	layer_type:           string, // Owned, from `allocator`.
	layers:               [dynamic]Dynamic_Layer_Frame, // Owned.
	active:               int,
	buckets:              [dynamic]Placed_Dynamic_Bucket, // Owned.
	placed:               Maybe([dynamic]Placed_Dynamic_Bucket), // Owned.
	// Per-world-copy placement state keyed by `(bucket_id, wrap)`.
	bucket_states:        map[Changed_Buckets_Wrapped]Placed_Dynamic_Bucket_State, // Owned.
	active_bucket_states: map[Changed_Buckets_Wrapped]struct{}, // Owned.
	// Monotonic placement revision counter preserved across entry retirement
	// and `forget_placement` so returning cached buckets never see a version
	// go backwards.
	next_version:         u64,
	current:              map[Item_Key]Opacity_State, // Owned.
	cross_tile_winners:   map[Cross_Tile_Id]Dynamic_Placement_Cross_Tile_Winner, // Owned.
	run:                  Placement_Run, // Owned.
	// What the fields come from, and the box of a boxed one.
	allocator:            runtime.Allocator,
}

@(private)
dynamic_placement_destroy :: proc(self: ^Dynamic_Placement) {
	delete(self.layer_type, self.allocator)
	support.destroy_list(&self.layers, dynamic_layer_frame_destroy)
	placed_dynamic_buckets_clear(&self.buckets)
	delete(self.buckets)
	dynamic_placement_set_placed(self, nil)
	for _, &state in self.bucket_states {
		placed_dynamic_bucket_state_destroy(&state)
	}
	delete(self.bucket_states)
	delete(self.active_bucket_states)
	delete(self.current)
	delete(self.cross_tile_winners)
	placement_run_destroy(&self.run)
	self^ = {}
}

// A participant for the layer type named `layer_type`, which it copies, that
// keeps nothing yet. Returns memory from `allocator`; free it with
// `dynamic_placement_destroy`.
@(private, require_results)
dynamic_placement_make :: proc(layer_type: string, allocator := context.allocator) -> Dynamic_Placement {
	return {
		erased_placement = {vtable = &dynamic_placement_vtable},
		layer_type = strings.clone(layer_type, allocator),
		layers = make([dynamic]Dynamic_Layer_Frame, allocator),
		buckets = make([dynamic]Placed_Dynamic_Bucket, allocator),
		bucket_states = make(map[Changed_Buckets_Wrapped]Placed_Dynamic_Bucket_State, allocator),
		active_bucket_states = make(map[Changed_Buckets_Wrapped]struct{}, allocator),
		current = make(map[Item_Key]Opacity_State, allocator),
		cross_tile_winners = make(map[Cross_Tile_Id]Dynamic_Placement_Cross_Tile_Winner, allocator),
		run = {
			next = make(map[Item_Key]Run_Placement, allocator),
			cross_tile_winners = make(map[Cross_Tile_Id]Dynamic_Placement_Cross_Tile_Winner, allocator),
			crossing_handled = make(map[Dynamic_Placement_Cross_Tile_Winner]struct{}, allocator),
		},
		allocator = allocator,
	}
}

// `placement` as a `Dynamic_Placement`, or false for another participant.
// Borrowed: valid while `placement` lives.
@(private, require_results)
as_dynamic_placement :: proc(placement: ^Erased_Placement) -> (dynamic_placement: ^Dynamic_Placement, ok: bool) {
	if placement == nil || placement.vtable != &dynamic_placement_vtable {
		return nil, false
	}
	return container_of(placement, Dynamic_Placement, "erased_placement"), true
}

// The placement state of `bucket`'s items in the world copy `wrap`, and its
// version; not ok when the participant keeps none. `states` is borrowed: valid
// until the participant next changes.
@(private, require_results)
dynamic_placement_bucket_state :: proc(
	self: ^Dynamic_Placement,
	bucket: Simple_Identity,
	wrap: i16,
) -> (
	version: u64,
	states: []Dynamic_Placement_State,
	ok: bool,
) {
	state := self.bucket_states[{bucket = bucket, wrap = wrap}] or_return
	return state.version, state.states[:], true
}

// Borrows `style` and takes a reference of its own. The result is borrowed:
// valid until the next call.
@(private = "file")
dynamic_placement_next_layer :: proc(
	self: ^Dynamic_Placement,
	key: int,
	style: ^mln_style.Erased_Layer_Style,
	params: Dynamic_Placement_Params,
) -> ^Dynamic_Layer_Frame {
	if self.active == len(self.layers) {
		append(
			&self.layers,
			Dynamic_Layer_Frame {
				key = key,
				layer_hash = hash_layer_id(mln_style.erased_layer_style_base(style).id),
				style = mln_style.erased_layer_style_retain(style),
				params = params,
				buckets = make([dynamic]Bucket_Placement_Data, self.allocator),
			},
		)
	}
	layer := &self.layers[self.active]
	self.active += 1
	layer.key = key
	if layer.style != style {
		layer.layer_hash = hash_layer_id(mln_style.erased_layer_style_base(style).id)
		mln_style.erased_layer_style_release(layer.style)
		layer.style = mln_style.erased_layer_style_retain(style)
	}
	layer.params = params
	dynamic_layer_frame_clear_buckets(layer)
	return layer
}

// The frame's layer collected by `key`, or nil. Borrowed: valid until the next
// layer is collected.
@(private = "file", require_results)
dynamic_placement_active_layer :: proc(self: ^Dynamic_Placement, key: int) -> ^Dynamic_Layer_Frame {
	for &layer in self.layers[:self.active] {
		if layer.key == key {
			return &layer
		}
	}
	return nil
}

// The range of `self.buckets` of the layer at `position`: they are in the
// order of their layers' positions.
@(private = "file", require_results)
dynamic_placement_layer_buckets :: proc(self: ^Dynamic_Placement, position: int) -> (start, end: int) {
	// The index of the first bucket of `layer` or of a layer after it.
	partition_point :: proc(buckets: []Placed_Dynamic_Bucket, layer: int) -> int {
		low, high := 0, len(buckets)
		for low < high {
			mid := low + (high - low) / 2
			if buckets[mid].layer < layer {
				low = mid + 1
			} else {
				high = mid
			}
		}
		return low
	}
	return partition_point(self.buckets[:], position), partition_point(self.buckets[:], position + 1)
}

// Whether the frame has a bucket of the instance `instance_id`.
@(private = "file", require_results)
dynamic_placement_has_instance :: proc(self: ^Dynamic_Placement, instance_id: u32) -> bool {
	for &bucket in self.buckets {
		if bucket.instance_id == instance_id {
			return true
		}
	}
	return false
}

// Whether the current placement placed the frame's buckets.
@(private = "file", require_results)
dynamic_placement_placed_equals_buckets :: proc(self: ^Dynamic_Placement) -> bool {
	placed, ok := self.placed.?
	if !ok || len(placed) != len(self.buckets) {
		return false
	}
	for &bucket, i in placed {
		if !placed_dynamic_bucket_equal(&bucket, &self.buckets[i]) {
			return false
		}
	}
	return true
}

// Takes ownership of `placed`, whose buckets replace those of the current
// placement.
@(private = "file")
dynamic_placement_set_placed :: proc(self: ^Dynamic_Placement, placed: Maybe([dynamic]Placed_Dynamic_Bucket)) {
	if previous, ok := self.placed.?; ok {
		placed_dynamic_buckets_clear(&previous)
		delete(previous)
	}
	self.placed = placed
}

// Moves the cross-tile keys that the bucket of `instance_id` owns, and their
// opacities, from the world copy `old_wrap` to `wrap`, where another owner
// doesn't have them.
@(private = "file")
dynamic_placement_migrate_winners :: proc(self: ^Dynamic_Placement, instance_id: u32, old_wrap, wrap: i16) {
	migrated := make([dynamic]Cross_Tile_Id, context.temp_allocator)
	for old_cross, owner in self.cross_tile_winners {
		if old_cross.wrap == old_wrap && owner.bucket_instance_id == instance_id {
			append(&migrated, old_cross)
		}
	}
	for old_cross in migrated {
		_, owner := delete_key(&self.cross_tile_winners, old_cross)
		new_cross := cross_tile_id_in_wrap(old_cross, wrap)
		if new_cross not_in self.cross_tile_winners {
			self.cross_tile_winners[new_cross] = owner
		}
		if item_state, ok := self.current[old_cross]; ok {
			delete_key(&self.current, old_cross)
			if new_cross not_in self.current {
				self.current[new_cross] = item_state
			}
		}
	}
}

@(private = "file")
Evaluated_Box :: struct {
	shape:             Shape,
	bounds:            Grid_Aabb,
	occluded:          bool,
	perspective_ratio: f32,
	stands_at:         Item_Stands_At,
}

// `ground` is nil where no terrain draws. Borrows its arguments; not ok where
// the item can't show.
@(private = "file", require_results)
evaluate_item_box :: proc(
	index: ^Collision_Index,
	view: ^View,
	ground: ^Terrain_Elevation,
	tile: ^Placed_Tile,
	params: ^Dynamic_Placement_Params,
	item: ^Dynamic_Collision_Item,
) -> (
	box: Evaluated_Box,
	ok: bool,
) {
	projector := Tile_Projector {
		view    = view,
		tile_id = tile.id,
		data    = tile.projection,
	}
	translate := render_tile_tile_unit_translation(tile.id, params.translate_px, params.translate_anchor, view)
	raw_anchor := item.anchor
	anchor := raw_anchor + translate
	ground_height: f32
	if ground != nil {
		tile_ground := Tile_Ground {
			ground = ground,
			tile   = tile.id,
		}
		ground_height = tile_ground_height(&tile_ground, raw_anchor)
	}
	elevation := ground_height + item.elevation

	projected := project_anchor(index, &projector, anchor, elevation)
	behind_camera := projected.signed_distance_from_camera <= 0.0
	past_horizon := tile_projector_is_past_mercator_horizon(&projector, f64(projected.signed_distance_from_camera))
	if (behind_camera || past_horizon) && !params.pitch_with_map {
		return
	}

	scale := support.max_num(params.box_scale, 0.0)
	// `exp2f`: `math.pow` can differ in the last bits.
	tile_zoom_scale := libc.exp2f(f32(view_zoom(view)) - f32(tile.overscaled_id.canonical.z))
	px_to_tile := f32(mln_style.EXTENT) / (512.0 * tile_zoom_scale)
	projected_box := project_point_box(
		index,
		&projector,
		&projected,
		&Point_Box_Params {
			anchor = anchor,
			box_edges = item.base_box_px,
			elevation = elevation,
			pitch_with_map = params.pitch_with_map,
			rotate_with_map = params.rotate_with_map,
			viewport_scale = scale,
			map_tile_scale = f64(scale * px_to_tile),
			apply_perspective_scale = true,
		},
	)

	edges := projected_box.boundaries
	bounds := Grid_Aabb {
		min = edges.xy,
		max = edges.zw,
	}
	box = {
		shape = bounds,
		bounds = bounds,
		occluded = projected_box.all_points_occluded,
		perspective_ratio = projected.perspective_ratio,
		stands_at = {point = ([2]f64)(anchor), height = f64(elevation)},
	}
	return box, true
}

// Stack-built.
@(private = "file")
Item_Ref :: struct {
	item_index: int,
	sort_index: int,
	item:       ^Dynamic_Collision_Item, // Borrowed: valid until the frame's buckets change.
}

@(private = "file")
try_place_item :: proc(
	cx: ^Place_Cx,
	run: ^Placement_Run,
	placed_bucket: ^Placed_Dynamic_Bucket,
	group: Collision_Group,
	item_ref: Item_Ref,
	evaluated: Maybe(Evaluated_Box),
) {
	item := item_ref.item
	wrap := placed_bucket.data.tile.id.wrap
	// Of an item with a cross-tile key.
	cross_id := Cross_Tile_Id {
		layer_hash     = placed_bucket.layer_hash,
		wrap           = wrap,
		cross_tile_key = item.cross_tile_key,
	}
	key := item_key(
		placed_bucket.layer_hash,
		wrap,
		placed_bucket.instance_id,
		item_ref.item_index,
		item.cross_tile_key,
	)
	params := &placed_bucket.params

	// Cross-tile dedup: if another tile or earlier item in the same layer and world copy already placed this key, skip.
	if item.cross_tile_key != 0 && cross_id in run.cross_tile_winners {
		placement_run_keep_unplaced(run, key)
		return
	}

	ev, ok := evaluated.?
	if !ok {
		placement_run_keep_unplaced(run, key)
		return
	}

	can_place :=
		!ev.occluded &&
		ev.perspective_ratio >= PERSPECTIVE_RATIO_CUTOFF &&
		collision_index_is_inside_grid(cx.index, &ev.bounds) &&
		!collision_index_collides(cx.index, &ev.shape, params.overlap, group)

	if cx.tested != nil {
		append(cx.tested, Tested_Shape{shape = collision_index_to_viewport(cx.index, ev.shape), placed = can_place})
	}

	if !can_place {
		placement_run_keep_unplaced(run, key)
		return
	}
	record := placed_bucket.instance_id
	if !collision_index_retains(cx.index, record) {
		collision_index_retain(
			cx.index,
			record,
			{
				bucket_instance_id = record,
				feature_index = support.arc_clone(placed_bucket.data.feature_index),
				tile_id = placed_bucket.data.tile.overscaled_id,
				source = placed_bucket.data.bucket.source,
			},
		)
	}
	indexed := Indexed_Subfeature {
		index = int(item.feature_index),
		source_layer_name = support.arc_clone(placed_bucket.data.source_layer),
		bucket_leader_id = support.arc_clone(placed_bucket.data.leader_id),
		sort_index = item_ref.sort_index,
		bucket_instance_id = record,
		overlap_mode = params.overlap,
		stands_at = Indexed_Subfeature_Stands_At{point = ev.stands_at.point, height = ev.stands_at.height},
	}
	defer indexed_subfeature_destroy(&indexed)
	insert_item := Item {
		feature          = &indexed,
		record           = record,
		overlap          = params.overlap,
		ignore_placement = params.ignore_placement,
		stands_at        = ev.stands_at,
	}
	collision_index_insert(cx.index, {ev.shape}, &insert_item, group)
	if item.cross_tile_key != 0 {
		run.cross_tile_winners[cross_id] = {
			bucket_instance_id = placed_bucket.instance_id,
			item_index         = item_ref.item_index,
		}
	}
	run.next[key] = {
		placed    = true,
		offscreen = collision_index_is_offscreen(cx.index, &ev.bounds),
	}
}

// The indexes of `items` in the order they place: by their sort keys, NaN last,
// then by index. Returns memory from `allocator`.
@(private = "file", require_results)
sorted_item_indexes :: proc(items: []Dynamic_Collision_Item, allocator := context.allocator) -> []int {
	order := make([]int, len(items), allocator)
	for &index, i in order {
		index = i
	}
	items := items
	slice.sort_by_cmp_with_data(order, proc(a, b: int, env: rawptr) -> slice.Ordering {
			items := (^[]Dynamic_Collision_Item)(env)^
			ka := items[a].sort_key
			kb := items[b].sort_key
			nan_a := math.is_nan(ka)
			nan_b := math.is_nan(kb)
			switch {
			case nan_a && nan_b:
				return slice.cmp(a, b)
			case nan_a:
				return .Greater
			case nan_b:
				return .Less
			}
			ordering := support.total_cmp(ka, kb)
			return ordering if ordering != .Equal else slice.cmp(a, b)
		}, &items)
	return order
}

@(private = "file", rodata)
dynamic_placement_vtable := Erased_Placement_VTable {
	layer_type       = dynamic_placement_layer_type,
	begin_frame      = dynamic_placement_begin_frame,
	collect          = dynamic_placement_collect,
	prepare          = dynamic_placement_prepare,
	begin            = dynamic_placement_begin,
	place_crossing   = dynamic_placement_place_crossing,
	place            = dynamic_placement_place,
	commit           = dynamic_placement_commit,
	update           = dynamic_placement_update,
	forget_buckets   = dynamic_placement_forget_buckets,
	forget_placement = dynamic_placement_forget_placement,
	handle_wrap_jump = dynamic_placement_handle_wrap_jump,
	as_any           = dynamic_placement_as_any,
	destroy          = dynamic_placement_free,
}

@(private = "file")
dynamic_placement_layer_type :: proc(self: ^Erased_Placement) -> string {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	return self.layer_type
}

@(private = "file")
dynamic_placement_begin_frame :: proc(self: ^Erased_Placement) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	self.active = 0
}

@(private = "file")
dynamic_placement_collect :: proc(
	self: ^Erased_Placement,
	key: int,
	layer: ^Render_Layer,
	tiles: Maybe(Frame_Source_Tiles),
	source: Maybe(Source_Key),
) -> bool {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	base := render_layer_base(layer)
	params := base.evaluation.placement.? or_return
	source_key := source.? or_return
	source_tiles := tiles.? or_return
	style_base := mln_style.erased_layer_style_base(base.style)
	layer_id := style_base.id
	source_layer := support.shared_string_create(style_base.source_layer, self.allocator)
	defer support.arc_release(source_layer)

	entry := dynamic_placement_next_layer(self, key, base.style, params)
	for found in frame_source_tiles_found(source_tiles, base.found) {
		view := found.view.? or_continue
		laid_index := view.(int) or_continue
		render_tile := frame_source_tiles_tile(source_tiles, found.tile)
		if render_tile == nil {
			continue
		}
		content := frame_source_tiles_content(source_tiles, found.tile).? or_continue
		contents := content.(^Contents) or_continue
		geom := contents.(^Geometry_Contents) or_continue
		laid := layout_buckets_laid(&geom.result.layer_render_data, laid_index) or_continue
		bucket := erased_bucket_downcast_ref(Dynamic_Bucket, laid.bucket)
		if bucket == nil || len(bucket.collision_items) == 0 {
			continue
		}
		if bucket.bucket_leader_id != "" && bucket.bucket_leader_id != layer_id {
			continue
		}
		leader_id := support.shared_string_create(
			layer_id if bucket.bucket_leader_id == "" else bucket.bucket_leader_id,
			self.allocator,
		)
		bucket_key := Bucket_Key {
			source = source_key,
			tile   = render_tile_data_id(render_tile),
			slot   = render_tile.slot,
			bucket = laid.bucket_index,
		}
		append(
			&entry.buckets,
			Bucket_Placement_Data {
				bucket = bucket_key,
				tile = placed_tile_make(render_tile),
				feature_index = support.arc_clone(geom.result.feature_index),
				source_layer = support.arc_clone(source_layer),
				leader_id = leader_id,
			},
		)
	}
	return len(entry.buckets) != 0
}

@(private = "file")
dynamic_placement_prepare :: proc(
	self: ^Erased_Placement,
	layers: []Placing_Layer,
	cx: ^Placement_Prepare_Cx,
) -> Prepared {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	for &layer in self.layers[self.active:] {
		dynamic_layer_frame_clear_buckets(&layer)
	}
	placed_dynamic_buckets_clear(&self.buckets)
	clear(&self.active_bucket_states)
	#reverse for placing in layers {
		layer := dynamic_placement_active_layer(self, placing.key)
		if layer == nil {
			continue
		}
		for &data in layer.buckets {
			bucket_id := laid_buckets_id(cx.buckets, &data.bucket) or_continue
			if laid_buckets_get(cx.buckets, Dynamic_Bucket, &data.bucket) == nil {
				continue
			}
			self.active_bucket_states[{bucket = bucket_id, wrap = data.tile.id.wrap}] = {}
		}
	}
	// On the globe, a canonical tile occupies one wrap at a time; when
	// blending into or out of Mercator moves it to another wrap, migrate
	// its departing state so its instance id and cross-tile fade survive.
	departing := extract_departing_states(
		&self.bucket_states,
		&self.active_bucket_states,
		view_is_globe(cx.view),
		placed_dynamic_bucket_state_destroy,
		context.temp_allocator,
	)

	added := false
	#reverse for placing in layers {
		layer := dynamic_placement_active_layer(self, placing.key)
		if layer == nil {
			continue
		}
		for &data in layer.buckets {
			bucket_id := laid_buckets_id(cx.buckets, &data.bucket) or_continue
			if laid_buckets_get(cx.buckets, Dynamic_Bucket, &data.bucket) == nil {
				continue
			}
			wrap := data.tile.id.wrap
			state_key := Changed_Buckets_Wrapped {
				bucket = bucket_id,
				wrap   = wrap,
			}
			instance_id: u32
			if state, has_state := self.bucket_states[state_key]; has_state {
				instance_id = state.instance_id
			} else if departed, has_departed := departing[bucket_id]; has_departed {
				delete_key(&departing, bucket_id)
				instance_id = departed.state.instance_id
				dynamic_placement_migrate_winners(self, instance_id, departed.wrap, wrap)
				self.bucket_states[state_key] = departed.state
			} else {
				added = true
				instance_id = next_bucket_instance_id()
				self.next_version += 1
				self.bucket_states[state_key] = {
					instance_id = instance_id,
					version     = self.next_version,
					states      = make([dynamic]Dynamic_Placement_State, self.allocator),
				}
			}
			append(
				&self.buckets,
				Placed_Dynamic_Bucket {
					layer = placing.position,
					layer_hash = layer.layer_hash,
					params = layer.params,
					bucket_id = bucket_id,
					instance_id = instance_id,
					data = bucket_placement_data_clone(&data),
				},
			)
		}
	}
	// No bucket took these over.
	for _, &departed in departing {
		placed_dynamic_bucket_state_destroy(&departed.state)
	}
	return {added = added, changed = !dynamic_placement_placed_equals_buckets(self)}
}

@(private = "file")
dynamic_placement_begin :: proc(self: ^Erased_Placement, cx: ^Place_Cx) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	current := self.current
	self.current = make(map[Item_Key]Opacity_State, self.allocator)
	if prev, ok := self.run.prev.?; ok {
		delete(prev)
	}
	if cx.mode == .Continuous {
		self.run.prev = current
	} else {
		delete(current)
		self.run.prev = nil
	}
	clear(&self.run.next)
	clear(&self.run.cross_tile_winners)
	clear(&self.run.crossing_handled)
}

@(private = "file")
dynamic_placement_place_crossing :: proc(self: ^Erased_Placement, layers: []Placing_Layer, cx: ^Place_Cx) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	if cx.mode != .Tile {
		return
	}
	Crossing :: struct {
		min_section_length: i32,
		bucket_index:       int,
		item_index:         int,
		sort_index:         int,
		evaluated:          Evaluated_Box,
	}
	for placing in layers {
		start, end := dynamic_placement_layer_buckets(self, placing.position)
		crossing := make([dynamic]Crossing, context.temp_allocator)
		for &placed_bucket, b_offset in self.buckets[start:end] {
			if placed_bucket.data.tile.hold_for_fade {
				continue
			}
			bucket := laid_buckets_get(cx.buckets, Dynamic_Bucket, &placed_bucket.data.bucket)
			if bucket == nil {
				continue
			}
			tile_edges := project_tile_boundaries(cx.index, &placed_bucket.data.tile.matrix_)
			order := sorted_item_indexes(bucket.collision_items[:], context.temp_allocator)
			for item_index, sort_index in order {
				ev := evaluate_item_box(
					cx.index,
					cx.view,
					cx.ground,
					&placed_bucket.data.tile,
					&placed_bucket.params,
					&bucket.collision_items[item_index],
				) or_continue
				b := Collision_Boundaries{ev.bounds.min.x, ev.bounds.min.y, ev.bounds.max.x, ev.bounds.max.y}
				hit := intersect_tile_edges(&b, &tile_edges)
				if intersect_status_intersects(hit) {
					append(
						&crossing,
						Crossing {
							min_section_length = hit.min_section_length,
							bucket_index = start + b_offset,
							item_index = item_index,
							sort_index = sort_index,
							evaluated = ev,
						},
					)
				}
			}
		}
		mln_style.sort_by(crossing[:], proc(a, b: ^Crossing) -> slice.Ordering {
			ordering := slice.cmp(a.min_section_length, b.min_section_length)
			if ordering == .Equal {
				ordering = slice.cmp(a.bucket_index, b.bucket_index)
			}
			if ordering == .Equal {
				ordering = slice.cmp(a.sort_index, b.sort_index)
			}
			return ordering
		})
		for hit in crossing {
			placed_bucket := &self.buckets[hit.bucket_index]
			bucket := laid_buckets_get(cx.buckets, Dynamic_Bucket, &placed_bucket.data.bucket)
			if bucket == nil {
				continue
			}
			self.run.crossing_handled[{bucket_instance_id = placed_bucket.instance_id, item_index = hit.item_index}] =
				{}
			try_place_item(
				cx,
				&self.run,
				placed_bucket,
				placing.group,
				{
					item_index = hit.item_index,
					sort_index = hit.sort_index,
					item = &bucket.collision_items[hit.item_index],
				},
				hit.evaluated,
			)
		}
	}
}

@(private = "file")
dynamic_placement_place :: proc(self: ^Erased_Placement, layer: ^Placing_Layer, cx: ^Place_Cx) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	start, end := dynamic_placement_layer_buckets(self, layer.position)
	for &placed_bucket in self.buckets[start:end] {
		bucket := laid_buckets_get(cx.buckets, Dynamic_Bucket, &placed_bucket.data.bucket)
		if bucket == nil {
			continue
		}
		if placed_bucket.data.tile.hold_for_fade {
			// Tiles held for fade-out must not insert collision shapes or
			// claim cross-tile keys ahead of their replacement tiles.
			wrap := placed_bucket.data.tile.id.wrap
			for &item, item_index in bucket.collision_items {
				key := item_key(
					placed_bucket.layer_hash,
					wrap,
					placed_bucket.instance_id,
					item_index,
					item.cross_tile_key,
				)
				placement_run_keep_unplaced(&self.run, key)
			}
			continue
		}
		order := sorted_item_indexes(bucket.collision_items[:], context.temp_allocator)
		for item_index, sort_index in order {
			handled := Dynamic_Placement_Cross_Tile_Winner {
				bucket_instance_id = placed_bucket.instance_id,
				item_index         = item_index,
			}
			if handled in self.run.crossing_handled {
				continue
			}
			item := &bucket.collision_items[item_index]
			ev, ok := evaluate_item_box(
				cx.index,
				cx.view,
				cx.ground,
				&placed_bucket.data.tile,
				&placed_bucket.params,
				item,
			)
			try_place_item(
				cx,
				&self.run,
				&placed_bucket,
				layer.group,
				{item_index = item_index, sort_index = sort_index, item = item},
				ev if ok else nil,
			)
		}
	}
}

@(private = "file")
dynamic_placement_commit :: proc(self: ^Erased_Placement, cx: ^Commit_Cx) -> Placed {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	// The zero map reads as empty.
	prev_map := self.run.prev.? or_else nil
	self.run.prev = nil
	defer delete(prev_map)
	next_run := self.run.next
	self.run.next = make(map[Item_Key]Run_Placement, self.allocator)
	defer delete(next_run)
	continuous := cx.mode == .Continuous
	next_current := make(map[Item_Key]Opacity_State, self.allocator)
	reserve(&next_current, map_slots(len(next_run)))

	changed := false
	settled := true

	for key, res in next_run {
		state: Opacity_State
		if !continuous {
			state = opacity_state_make(res.placed, true)
		} else if prev, has_prev := prev_map[key]; has_prev {
			state = opacity_state_from_prev(prev, cx.fade, res.placed)
			if prev.placed != state.placed {
				changed = true
			}
		} else {
			skip_fade := res.offscreen
			state = opacity_state_make(res.placed, skip_fade)
			if state.placed && !skip_fade {
				changed = true
			}
		}
		if continuous {
			settled &= opacity_state_is_settled(state)
		}
		next_current[key] = state
	}

	if continuous {
		for key, prev in prev_map {
			if key in next_current {
				continue
			}
			next := opacity_state_from_prev(prev, cx.fade, false)
			if prev.placed {
				changed = true
			}
			if next.opacity > 0.0 {
				settled = false
				next_current[key] = next
			}
		}
	}

	prev_winners := self.cross_tile_winners
	defer delete(prev_winners)
	next_winners := self.run.cross_tile_winners
	self.run.cross_tile_winners = make(map[Cross_Tile_Id]Dynamic_Placement_Cross_Tile_Winner, self.allocator)
	if continuous {
		for cross_key, prev_owner in prev_winners {
			if cross_key in next_winners {
				continue
			}
			still_visible := next_current[cross_key].opacity > 0.0
			if still_visible && dynamic_placement_has_instance(self, prev_owner.bucket_instance_id) {
				next_winners[cross_key] = prev_owner
			}
		}
	}
	delete(self.current)
	self.current = next_current
	self.cross_tile_winners = next_winners
	placed := make([dynamic]Placed_Dynamic_Bucket, 0, len(self.buckets), self.allocator)
	for &bucket in self.buckets {
		append(&placed, placed_dynamic_bucket_clone(&bucket))
	}
	dynamic_placement_set_placed(self, placed)
	return {changed = changed, settled = settled}
}

@(private = "file")
dynamic_placement_update :: proc(self: ^Erased_Placement, cx: ^Placement_Update_Cx) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	for &placed_bucket in self.buckets {
		bucket := laid_buckets_get(cx.buckets, Dynamic_Bucket, &placed_bucket.data.bucket)
		if bucket == nil {
			continue
		}
		wrap := placed_bucket.data.tile.id.wrap
		state_key := Changed_Buckets_Wrapped {
			bucket = placed_bucket.bucket_id,
			wrap   = wrap,
		}
		if state_key not_in self.bucket_states {
			self.next_version += 1
			self.bucket_states[state_key] = {
				instance_id = placed_bucket.instance_id,
				version     = self.next_version,
				states      = make([dynamic]Dynamic_Placement_State, self.allocator),
			}
		}
		bucket_state := &self.bucket_states[state_key]
		len_ := len(bucket.collision_items)
		needs_init := len(bucket_state.states) != len_
		if !cx.placed && !needs_init {
			continue
		}
		changed := needs_init
		if needs_init {
			resize(&bucket_state.states, len_)
		}
		for &item, idx in bucket.collision_items {
			won_cross_tile := true
			if item.cross_tile_key != 0 {
				winner, ok :=
					self.cross_tile_winners[{layer_hash = placed_bucket.layer_hash, wrap = wrap, cross_tile_key = item.cross_tile_key}]
				won_cross_tile =
					ok &&
					winner ==
						Dynamic_Placement_Cross_Tile_Winner {
								bucket_instance_id = placed_bucket.instance_id,
								item_index = idx,
							}
			}
			state: Dynamic_Placement_State
			if won_cross_tile {
				key := item_key(placed_bucket.layer_hash, wrap, placed_bucket.instance_id, idx, item.cross_tile_key)
				current := self.current[key]
				state = {
					opacity = current.opacity,
					placed  = current.placed,
				}
			}
			slot := &bucket_state.states[idx]
			if slot^ != state {
				slot^ = state
				changed = true
			}
		}
		if changed {
			self.next_version += 1
			bucket_state.version = self.next_version
			changed_buckets_mark_wrap(cx.changed, placed_bucket.bucket_id, wrap, {opacity = true})
		}
	}
}

@(private = "file")
dynamic_placement_forget_buckets :: proc(self: ^Erased_Placement) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	dynamic_placement_set_placed(self, nil)
}

@(private = "file")
dynamic_placement_forget_placement :: proc(self: ^Erased_Placement) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	clear(&self.current)
	clear(&self.cross_tile_winners)
	for _, &state in self.bucket_states {
		placed_dynamic_bucket_state_destroy(&state)
	}
	clear(&self.bucket_states)
	dynamic_placement_set_placed(self, nil)
}

@(private = "file")
dynamic_placement_handle_wrap_jump :: proc(self: ^Erased_Placement, wrap_delta: i16) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	prev_states := self.bucket_states
	defer delete(prev_states)
	self.bucket_states = make(map[Changed_Buckets_Wrapped]Placed_Dynamic_Bucket_State, self.allocator)
	reserve(&self.bucket_states, map_slots(len(prev_states)))
	for key, state in prev_states {
		self.bucket_states[{bucket = key.bucket, wrap = key.wrap + wrap_delta}] = state
	}

	prev_winners := self.cross_tile_winners
	defer delete(prev_winners)
	self.cross_tile_winners = make(map[Cross_Tile_Id]Dynamic_Placement_Cross_Tile_Winner, self.allocator)
	reserve(&self.cross_tile_winners, map_slots(len(prev_winners)))
	for key, owner in prev_winners {
		self.cross_tile_winners[cross_tile_id_in_wrap(key, key.wrap + wrap_delta)] = owner
	}

	prev_current := self.current
	defer delete(prev_current)
	self.current = make(map[Item_Key]Opacity_State, self.allocator)
	reserve(&self.current, map_slots(len(prev_current)))
	for key, state in prev_current {
		shifted: Item_Key
		switch k in key {
		case Item_Key_Bucket_Item:
			shifted = k
		case Cross_Tile_Id:
			shifted = cross_tile_id_in_wrap(k, k.wrap + wrap_delta)
		}
		self.current[shifted] = state
	}
}

@(private = "file")
dynamic_placement_as_any :: proc(self: ^Erased_Placement) -> any {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	return {self, typeid_of(Dynamic_Placement)}
}

// Destroys the participant and frees its box.
@(private = "file")
dynamic_placement_free :: proc(self: ^Erased_Placement) {
	self := container_of(self, Dynamic_Placement, "erased_placement")
	allocator := self.allocator
	dynamic_placement_destroy(self)
	free(self, allocator)
}
