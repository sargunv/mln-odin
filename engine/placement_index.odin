package mln_engine

// The collision index of a placement: the shapes placed so far, which each
// shape placed after them may not collide with, and the features they stand
// for, which rendered-feature queries of the placement find.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The next id of `next_bucket_instance_id`.
@(private = "file")
next_instance_id: u32 = 1 // atomic

// Allocates a globally unique non-zero `bucket_instance_id` shared across all
// placement participants (`Symbol_Placement` and `Dynamic_Placement`) so their
// `Retained_Query_Data` entries never collide in `Collision_Index`.
@(require_results)
next_bucket_instance_id :: proc() -> u32 {
	for {
		id := sync.atomic_add_explicit(&next_instance_id, 1, .Relaxed)
		if id != 0 {
			return id
		}
	}
}

// How far the grid reaches past each edge of the viewport, in pixels.
// Shapes that cross into the viewport change what shows near its edge, so
// the padding moves most of those changes offscreen; more padding steadies
// what shows, and costs more.
@(private = "file")
VIEWPORT_PADDING_DEFAULT :: f32(100.0)
// The padding of a still image of a tile, which must be much larger so
// that what crosses the tile's borders isn't cut off.
@(private = "file")
VIEWPORT_PADDING_FOR_STATIC_TILES :: f32(1024.0)
// The width of a grid cell, in pixels.
@(private = "file")
CELL_SIZE :: f32(25.0)

@(private = "file")
find_viewport_padding :: proc(view: ^View, map_mode: Map_Mode) -> f32 {
	if map_mode == .Tile {
		return VIEWPORT_PADDING_FOR_STATIC_TILES
	}
	return VIEWPORT_PADDING_DEFAULT if view_pitch(view) == 0.0 else VIEWPORT_PADDING_DEFAULT * 2.0
}

// How a shape may overlap the shapes placed before it. The default is
// `.Never`, the zero value.
Overlap :: enum {
	// Collides with every shape.
	Never,
	// Collides with none.
	Always,
	// Collides only with the shapes placed with `.Never`.
	Cooperative,
}

// The collision groups a layer is in (`collision_groups` of its
// `mln_style.Style_Layer_Type_Type`), as a placement knows them: its layers
// that are in the same groups have the same one, and its `Collision_Index`
// holds which of them collide.
Collision_Group :: distinct u16

// The groups of every layer of a placement whose layers all collide,
// as in an index outside the engine's placements (`collision_index_make`).
COLLISION_GROUP_ALL :: Collision_Group(0)

// Which of a placement's `Collision_Group`s collide.
//
// Free it with `collisions_destroy`.
@(private)
Collisions :: struct {
	// How many words a row of `bits` takes.
	stride: int,
	// A row per group, with a bit for each group it collides with. Empty
	// where every group collides with every group.
	bits:   [dynamic]u64, // Owned.
}

// Every group collides with every group. Its list is in memory from
// `allocator`; free it with `collisions_destroy`.
@(private, require_results)
collisions_default :: proc(allocator := context.allocator) -> Collisions {
	return Collisions{bits = make([dynamic]u64, allocator)}
}

@(private)
collisions_destroy :: proc(self: ^Collisions) {
	delete(self.bits)
	self^ = {}
}

@(private, require_results)
collisions_equal :: proc(a, b: ^Collisions) -> bool {
	return a.stride == b.stride && slice.equal(a.bits[:], b.bits[:])
}

// The groups `group` collides with, a bit each: nil for every
// group, as for a group that isn't one of the placement's. Borrows `self`.
@(private = "file")
collisions_row :: proc(self: ^Collisions, group: Collision_Group) -> []u64 {
	if self.stride == 0 {
		return nil
	}
	start := int(group) * self.stride
	if start + self.stride > len(self.bits) {
		return nil
	}
	return self.bits[start:start + self.stride]
}

// Whether `row` has the bit of the group `id`.
@(private = "file")
collides_with :: proc(row: []u64, id: u16) -> bool {
	word := int(id / 64)
	return word < len(row) && row[word] >> (id % 64) & 1 != 0
}

// The collision group name for layers that omit `symbol-collision-groups`
// or include `"default"`.
@(private = "file")
DEFAULT_COLLISION_GROUP :: "default"

// A collision group among those of a placement's layers. Borrows its name.
@(private)
Group_Name :: union #no_nil {
	Group_Name_Default,
	Group_Name_Default_On,
	Group_Name_Named,
}

// The default group (`"default"`, or unset), with the map's
// cross-source collisions.
@(private)
Group_Name_Default :: struct {}

// The default group on a source, without cross-source collisions.
@(private)
Group_Name_Default_On :: distinct string // Borrowed: valid until the `Collision_Groups` is freed.

// A named group other than `"default"`.
@(private)
Group_Name_Named :: distinct string // Borrowed: valid until the `Collision_Groups` is freed.

// The collision groups of a placement's layers. Stack-built: it borrows the
// sources and the names that `collision_groups_get` is given. Free it with
// `collision_groups_destroy`.
@(private)
Collision_Groups :: struct {
	cross_source_collisions: bool,
	names:                   [dynamic]Group_Name, // Owned; the names Borrowed.
	// The layers' distinct sets of groups, each a `Collision_Group`: the
	// groups by their indexes in `names`, in order.
	sets:                    [dynamic][dynamic]int, // Owned.
	allocator:               runtime.Allocator,
}

// Returns memory from `allocator`; free it with `collision_groups_destroy`.
@(private, require_results)
collision_groups_make :: proc(cross_source_collisions: bool, allocator := context.allocator) -> Collision_Groups {
	return Collision_Groups {
		cross_source_collisions = cross_source_collisions,
		names = make([dynamic]Group_Name, allocator),
		sets = make([dynamic][dynamic]int, allocator),
		allocator = allocator,
	}
}

@(private)
collision_groups_destroy :: proc(self: ^Collision_Groups) {
	delete(self.names)
	for set in self.sets {
		delete(set)
	}
	delete(self.sets)
	self^ = {}
}

// The groups of a layer on `source` whose resolved collision groups are
// `named`, or the default group when nil: an empty list is a layer in no group.
// Borrows `source` and the strings of `named`, but not the list, until `self`
// is freed: names a caller evaluated are in temp memory.
@(private)
collision_groups_get :: proc(self: ^Collision_Groups, source: string, named: Maybe([]string)) -> Collision_Group {
	set := make([dynamic]int, self.allocator)
	if names, ok := named.?; ok {
		for name in names {
			append(&set, collision_groups_named(self, source, name))
		}
	} else {
		append(&set, collision_groups_name(self, collision_groups_default_name(self, source)))
	}
	support.sort_unstable(set[:])
	resize(&set, len(slice.unique(set[:])))
	for held, index in self.sets {
		if slice.equal(held[:], set[:]) {
			delete(set)
			return Collision_Group(index)
		}
	}
	append(&self.sets, set)
	return Collision_Group(len(self.sets) - 1)
}

@(private = "file")
collision_groups_default_name :: proc(self: ^Collision_Groups, source: string) -> Group_Name {
	if self.cross_source_collisions {
		return Group_Name_Default{}
	}
	return Group_Name_Default_On(source)
}

@(private = "file")
collision_groups_named :: proc(self: ^Collision_Groups, source: string, name: string) -> int {
	group: Group_Name = Group_Name_Named(name)
	if name == DEFAULT_COLLISION_GROUP {
		group = collision_groups_default_name(self, source)
	}
	return collision_groups_name(self, group)
}

@(private = "file")
collision_groups_name :: proc(self: ^Collision_Groups, name: Group_Name) -> int {
	if index, found := slice.linear_search(self.names[:], name); found {
		return index
	}
	append(&self.names, name)
	return len(self.names) - 1
}

// Writes which of the layers' groups collide to `collisions`: those
// that share a group.
@(private)
collision_groups_collisions :: proc(self: ^Collision_Groups, collisions: ^Collisions) {
	stride := support.div_ceil(len(self.sets), 64)
	clear(&collisions.bits)
	resize(&collisions.bits, len(self.sets) * stride)
	all := true
	for a, row in self.sets {
		for b, column in self.sets {
			shared := false
			for name in a {
				if slice.contains(b[:], name) {
					shared = true
					break
				}
			}
			all &= shared
			if shared {
				collisions.bits[row * stride + column / 64] |= 1 << uint(column % 64)
			}
		}
	}
	if all {
		clear(&collisions.bits)
	}
	collisions.stride = 0 if all else stride
}

// What a shape inserted in a `Collision_Index` stands for. Stack-built.
Item :: struct {
	// The feature, as queries return it.
	feature:          ^Indexed_Subfeature, // Borrowed: valid until `collision_index_insert` returns.
	// The record of the feature's bucket (`collision_index_retain`),
	// which queries look the feature up in.
	record:           u32,
	// How the shape was placed, which a later shape placed with
	// `Overlap.Cooperative` reads.
	overlap:          Overlap,
	// Whether the shape stays out of the way of the shapes placed after
	// it: they don't collide with it, and queries still find it.
	ignore_placement: bool,
	// Where the shape's symbol stands, if it hides behind the ground as
	// the shaders draw it: the point of its tile it draws at, in tile units
	// (translated), and its height, in meters. Queries don't find a shape
	// that the ground in front of that point hides.
	stands_at:        Maybe(Item_Stands_At),
}

// A point of a tile, in tile units, and a height, in meters.
Item_Stands_At :: struct {
	point:  [2]f64,
	height: f64,
}

// What queries of a placement read of a bucket whose shapes it placed. Free
// it with `retained_query_data_destroy`.
Retained_Query_Data :: struct {
	bucket_instance_id: u32,
	feature_index:      ^Query_Feature_Index, // Strong. Nil for none.
	tile_id:            Overscaled_Tile_ID,
	// The tile's source, whose feature state queries return.
	source:             Source_Key,
	// The order of the bucket's features as the bucket last sorted them,
	// for a bucket whose features sort by their position.
	feature_sort_order: ^support.Shared_Slice(int), // Strong. Nil for none.
}

retained_query_data_destroy :: proc(self: ^Retained_Query_Data) {
	support.arc_release(self.feature_index)
	support.arc_release(self.feature_sort_order)
	self^ = {}
}

// Hot per-shape collision metadata stored inline in `collision_grid`.
// Cold query fields live once per inserted item in `Collision_Index.features`,
// avoiding cloning `Indexed_Subfeature` (and its shared strings) for every
// collision circle along a line label.
@(private = "file")
Placed_Shape :: struct {
	feature:            u32,
	collision_group_id: u16,
	overlap_mode:       Overlap,
}

// The shapes a placement places, in viewport pixels plus
// `viewport_padding` on each side: one grid that
// later shapes collide with, and one of the shapes placed with
// `Item.ignore_placement`, which they don't. It keeps the query data of
// the buckets whose shapes it holds. Free it with `collision_index_destroy`.
Collision_Index :: struct {
	view:                   View, // Owned.
	// The viewport's size, in pixels.
	size:                   [2]f64,
	viewport_padding:       f32,
	// Which of the groups of the placement's layers collide.
	collisions:             Collisions, // Owned.
	collision_grid:         Grid(Placed_Shape), // Owned.
	ignored_grid:           Grid(u32), // Owned.
	// One entry per `collision_index_insert` call with at least one shape,
	// referenced by index from `collision_grid` and `ignored_grid`.
	features:               [dynamic]Indexed_Subfeature, // Owned.
	screen_right_boundary:  f32,
	screen_bottom_boundary: f32,
	grid_right_boundary:    f32,
	grid_bottom_boundary:   f32,
	retained_query_data:    map[u32]Retained_Query_Data, // Owned.
	allocator:              runtime.Allocator,
}

// An empty collision index of `view`, which it shares, in `map_mode`. Returns
// memory from `allocator`; free it with `collision_index_destroy`.
@(require_results)
collision_index_make :: proc(view: ^View, map_mode: Map_Mode, allocator := context.allocator) -> Collision_Index {
	return collision_index_reusing(view, map_mode, nil, allocator)
}

// An empty collision index, as `collision_index_make` makes, that reuses
// the grids of `previous`, an index placement no longer reads.
// Placement makes one for every placement, and the grids keep their
// allocations across resets.
//
// Takes ownership of `previous`, whose memory stays from its own allocator.
@(private, require_results)
collision_index_reusing :: proc(
	view: ^View,
	map_mode: Map_Mode,
	previous: Maybe(Collision_Index),
	allocator := context.allocator,
) -> Collision_Index {
	viewport_padding := find_viewport_padding(view, map_mode)
	size := view_size(view)
	// The grid covers the viewport and its padding on each side.
	width := f32(size.width)
	height := f32(size.height)
	grid_width := width + 2.0 * viewport_padding
	grid_height := height + 2.0 * viewport_padding
	grid_size := [2]f32{grid_width, grid_height}
	index: Collision_Index
	if reused, ok := previous.?; ok {
		grid_reset(&reused.collision_grid, grid_size, CELL_SIZE)
		grid_reset(&reused.ignored_grid, grid_size, CELL_SIZE)
		support.destroy_all(reused.features[:], indexed_subfeature_destroy)
		clear(&reused.features)
		for _, &data in reused.retained_query_data {
			retained_query_data_destroy(&data)
		}
		clear(&reused.retained_query_data)
		view_destroy(&reused.view)
		collisions_destroy(&reused.collisions)
		index = reused
	} else {
		index.collision_grid = grid_make(Placed_Shape, grid_size, CELL_SIZE, nil, allocator)
		index.ignored_grid = grid_make(u32, grid_size, CELL_SIZE, nil, allocator)
		index.features = make([dynamic]Indexed_Subfeature, allocator)
		index.retained_query_data = make(map[u32]Retained_Query_Data, allocator)
		index.allocator = allocator
	}
	index.view = view_clone(view)
	index.size = {f64(size.width), f64(size.height)}
	index.viewport_padding = viewport_padding
	index.collisions = collisions_default(index.allocator)
	index.screen_right_boundary = width + viewport_padding
	index.screen_bottom_boundary = height + viewport_padding
	index.grid_right_boundary = grid_width
	index.grid_bottom_boundary = grid_height
	return index
}

collision_index_destroy :: proc(self: ^Collision_Index) {
	view_destroy(&self.view)
	collisions_destroy(&self.collisions)
	grid_destroy(&self.collision_grid)
	grid_destroy(&self.ignored_grid)
	support.destroy_list(&self.features, indexed_subfeature_destroy)
	for _, &data in self.retained_query_data {
		retained_query_data_destroy(&data)
	}
	delete(self.retained_query_data)
	self^ = {}
}

// Has the groups of the placement's layers collide as `collisions`, which it
// copies, says, before the layers place.
@(private)
collision_index_set_collisions :: proc(self: ^Collision_Index, collisions: ^Collisions) {
	self.collisions.stride = collisions.stride
	clear(&self.collisions.bits)
	append(&self.collisions.bits, ..collisions.bits[:])
}

// Where `x` and `y`, a point in normalized device coordinates (y up),
// are in the grid (y down).
@(require_results)
collision_index_to_grid :: #force_inline proc(self: ^Collision_Index, x, y: f64) -> [2]f32 {
	viewport_padding := f64(self.viewport_padding)
	return {
		f32(support.midpoint(x, 1.0) * self.size.x + viewport_padding),
		f32(support.midpoint(-y, 1.0) * self.size.y + viewport_padding),
	}
}

// `shape`, in the grid, in pixels from the viewport's top-left corner.
@(require_results)
collision_index_to_viewport :: proc(self: ^Collision_Index, shape: Shape) -> Shape {
	padding: [2]f32 = self.viewport_padding
	switch s in shape {
	case Grid_Aabb:
		return Grid_Aabb{min = s.min - padding, max = s.max - padding}
	case Shape_Circle:
		return Shape_Circle{center = s.center - padding, radius = s.radius}
	}
	return {}
}

// Whether `bounds` are wholly outside the viewport, in its padding or
// past it.
@(require_results)
collision_index_is_offscreen :: #force_inline proc(self: ^Collision_Index, bounds: ^Grid_Aabb) -> bool {
	return(
		bounds.max.x < self.viewport_padding ||
		bounds.min.x >= self.screen_right_boundary ||
		bounds.max.y < self.viewport_padding ||
		bounds.min.y >= self.screen_bottom_boundary \
	)
}

// Whether `bounds` reach into the grid. A shape outside it can't place,
// though `collision_index_collides` doesn't say so.
@(require_results)
collision_index_is_inside_grid :: #force_inline proc(self: ^Collision_Index, bounds: ^Grid_Aabb) -> bool {
	return(
		bounds.max.x >= 0.0 &&
		bounds.min.x < self.grid_right_boundary &&
		bounds.max.y >= 0.0 &&
		bounds.min.y < self.grid_bottom_boundary \
	)
}

// Whether a shape collides with `placed`: `row` is that of its group.
@(private = "file")
placed_shape_collides :: proc(placed: ^Placed_Shape, row: []u64) -> bool {
	return row == nil || collides_with(row, placed.collision_group_id)
}

// `placed_shape_collides` of a shape placed with `Overlap.Cooperative`.
@(private = "file")
placed_shape_collides_cooperative :: proc(placed: ^Placed_Shape, row: []u64) -> bool {
	return placed.overlap_mode == .Never && placed_shape_collides(placed, row)
}

// Whether `shape`, of a layer in `group` and placed with `overlap`,
// collides with a shape placed before it, of a layer whose group
// collides with `group`.
@(require_results)
collision_index_collides :: proc(
	self: ^Collision_Index,
	shape: ^Shape,
	overlap: Overlap,
	group: Collision_Group,
) -> bool {
	row := collisions_row(&self.collisions, group)
	switch overlap {
	case .Never:
		return grid_any(&self.collision_grid, shape, placed_shape_collides, row)
	case .Always:
		return false
	case .Cooperative:
		return grid_any(&self.collision_grid, shape, placed_shape_collides_cooperative, row)
	}
	return false
}

// Inserts `shapes`, which stand for `item`, in `group`. Copies them, and
// shares the names of the item's feature.
collision_index_insert :: proc(self: ^Collision_Index, shapes: []Maybe(Shape), item: ^Item, group: Collision_Group) {
	first := 0
	for first < len(shapes) && shapes[first] == nil {
		first += 1
	}
	if first == len(shapes) {
		return
	}
	feature_idx, ok := support.try_int_cast(u32, len(self.features))
	if !ok {
		return
	}
	feature := indexed_subfeature_clone(item.feature)
	feature.bucket_instance_id = item.record
	feature.collision_group_id = u16(group)
	feature.overlap_mode = item.overlap
	feature.stands_at = nil
	if stands_at, stands := item.stands_at.?; stands {
		feature.stands_at = Indexed_Subfeature_Stands_At{stands_at.point, stands_at.height}
	}
	append(&self.features, feature)
	if item.ignore_placement {
		for maybe_shape in shapes[first:] {
			shape := maybe_shape.? or_continue
			grid_insert(&self.ignored_grid, feature_idx, shape)
		}
	} else {
		placed := Placed_Shape {
			feature            = feature_idx,
			collision_group_id = u16(group),
			overlap_mode       = item.overlap,
		}
		for maybe_shape in shapes[first:] {
			shape := maybe_shape.? or_continue
			grid_insert(&self.collision_grid, placed, shape)
		}
	}
}

// Whether the index keeps the query data of the bucket of `record`.
@(require_results)
collision_index_retains :: proc(self: ^Collision_Index, record: u32) -> bool {
	return record in self.retained_query_data
}

// Keeps `data` for queries of the features of the bucket of `record`, whose
// data the index doesn't keep yet (`collision_index_retains`). Takes ownership
// of `data`.
collision_index_retain :: proc(self: ^Collision_Index, record: u32, data: Retained_Query_Data) {
	assert(record not_in self.retained_query_data, "query data retained already")
	self.retained_query_data[record] = data
}

// Has queries return the features of the bucket of `record` in `order`, if the
// index keeps its query data. Borrows `order` (nil for none) and takes a
// reference of its own.
collision_index_set_query_order :: proc(self: ^Collision_Index, record: u32, order: ^support.Shared_Slice(int)) {
	if retained, ok := &self.retained_query_data[record]; ok {
		previous := retained.feature_sort_order
		retained.feature_sort_order = support.arc_clone(order)
		support.arc_release(previous)
	}
}

// The query data of a bucket instance; an error, in temp memory, if there is
// none. Borrowed: valid until the index changes.
@(private, require_results)
collision_index_query_data :: proc(
	self: ^Collision_Index,
	record: u32,
) -> (
	data: ^Retained_Query_Data,
	err: Maybe(string),
) {
	found, ok := &self.retained_query_data[record]
	if !ok {
		return nil, fmt.tprintf("no query data of the bucket instance %d", record)
	}
	return found, nil
}

// The features whose shapes `query_geometry`, in viewport pixels,
// touches and `shows` takes, by their record. The caller owns the map, its
// lists, all from `allocator`, and their features
// (`indexed_subfeature_destroy`).
@(private)
collision_index_query_rendered :: proc {
	collision_index_query_rendered_plain,
	collision_index_query_rendered_data,
}

@(private, require_results)
collision_index_query_rendered_plain :: proc(
	self: ^Collision_Index,
	query_geometry: []Screen_Coordinate,
	shows: proc(feature: ^Indexed_Subfeature) -> bool,
	allocator := context.allocator,
) -> map[u32][dynamic]Indexed_Subfeature {
	call :: proc(feature: ^Indexed_Subfeature, shows: proc(feature: ^Indexed_Subfeature) -> bool) -> bool {
		return shows(feature)
	}
	return collision_index_query_rendered_data(self, query_geometry, call, shows, allocator)
}

@(private, require_results)
collision_index_query_rendered_data :: proc(
	self: ^Collision_Index,
	query_geometry: []Screen_Coordinate,
	shows: proc(feature: ^Indexed_Subfeature, data: $D) -> bool,
	data: D,
	allocator := context.allocator,
) -> map[u32][dynamic]Indexed_Subfeature {
	result := make(map[u32][dynamic]Indexed_Subfeature, allocator)
	if len(query_geometry) == 0 || (grid_is_empty(&self.collision_grid) && grid_is_empty(&self.ignored_grid)) {
		return result
	}

	// The query in the grid, as integers for the intersection tests, and
	// its bounding box.
	integer_query := make([dynamic]mln_style.Geometry_Coordinate, 0, len(query_geometry), context.temp_allocator)
	bounds := Grid_Aabb {
		min = math.INF_F32,
		max = math.NEG_INF_F32,
	}
	for coordinate in query_geometry {
		point := ([2]f32)(coordinate) + self.viewport_padding
		append(
			&integer_query,
			mln_style.Geometry_Coordinate {
				support.saturating_cast(i16, point.x),
				support.saturating_cast(i16, point.y),
			},
		)
		bounds.min = glam.vec2_min(bounds.min, point)
		bounds.max = glam.vec2_max(bounds.max, point)
	}
	envelope: Shape = bounds

	Found :: struct {
		feature: ^Indexed_Subfeature,
		shape:   ^Shape,
	}
	features := make([dynamic]Found, context.temp_allocator)
	collision_shapes := grid_query(&self.collision_grid, &envelope)
	for placed, shape in grid_query_next(&collision_shapes) {
		append(&features, Found{&self.features[placed.feature], shape})
	}
	ignored_shapes := grid_query(&self.ignored_grid, &envelope)
	for idx, shape in grid_query_next(&ignored_shapes) {
		append(&features, Found{&self.features[idx^], shape})
	}
	seen_buckets := make(map[u32]map[int]struct{}, context.temp_allocator)
	for found in features {
		feature := found.feature
		// Skip already seen features.
		if feature.bucket_instance_id not_in seen_buckets {
			seen_buckets[feature.bucket_instance_id] = make(map[int]struct{}, context.temp_allocator)
		}
		seen_features := &seen_buckets[feature.bucket_instance_id]
		if feature.index in seen_features {
			continue
		}

		shape_box := shape_bounds(found.shape)
		if !polygon_intersects_box(integer_query[:], &shape_box) || !shows(feature, data) {
			continue
		}

		seen_features[feature.index] = {}
		if feature.bucket_instance_id not_in result {
			result[feature.bucket_instance_id] = make([dynamic]Indexed_Subfeature, allocator)
		}
		append(&result[feature.bucket_instance_id], indexed_subfeature_clone(feature))
	}

	return result
}

// Whether `polygon`, in integer grid pixels, touches `bbox`, whose corners
// truncate to integers as the polygon's points did: the test is accurate to a
// pixel.
@(private = "file")
polygon_intersects_box :: proc(polygon: []mln_style.Geometry_Coordinate, bbox: ^Grid_Aabb) -> bool {
	min_x, min_y := support.saturating_cast(i16, bbox.min.x), support.saturating_cast(i16, bbox.min.y)
	max_x, max_y := support.saturating_cast(i16, bbox.max.x), support.saturating_cast(i16, bbox.max.y)
	corners := [4]mln_style.Geometry_Coordinate{{min_x, min_y}, {max_x, min_y}, {max_x, max_y}, {min_x, max_y}}
	return polygon_intersects_polygon(polygon, corners[:])
}
