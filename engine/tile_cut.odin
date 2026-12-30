package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Tiles deeper than their tileset's last zoom, cut from its tiles there.
//
// The tiles cut from one tile share its data as an `Ancestor`, which
// decodes each layer they read once, and keeps where each feature lies, so
// that a cut tile clips only the features that reach it (`Cut_Data`).

// How far a cut tile's geometry reaches past its edges, in its units, for
// a source layer of `extent` units across: 128 of these, and no less than 16
// pixels of a 512-pixel tile, so that the ends that clipping
// makes of lines stay off screen.
@(private, require_results)
buffer :: proc(extent: u32) -> i64 {
	extent := i64(max(extent, 1))
	units := max((extent + 16) / 32, 128)
	return units * i64(mln_style.EXTENT) / extent
}

// How many tiles across a polygon has to be for a tile that holds a part of
// it not to hold the whole of it too
// (`mln_style.geometry_tile_feature_whole_polygons`). The whole of a smaller
// polygon that reaches into a tile's buffer, which is at most a tile wide, fits
// the tile's coordinates.
WHOLE_POLYGON_TILES :: u8(2)

// Where a tile lies in the tile of a shallower zoom it's cut from.
Cut :: struct {
	// How many zooms deeper the tile is.
	dz: u8,
	// The tile's column and row among the `2^dz` by `2^dz` tiles that the
	// source tile holds.
	x:  u32,
	y:  u32,
}

// Where `tile` lies in its ancestor at zoom `z`; not ok unless
// `tile` is deeper.
@(require_results)
cut_of :: proc(tile: mln_style.Canonical_Tile_ID, z: u8) -> (cut: Cut, ok: bool) {
	if tile.z <= z {
		return {}, false
	}
	dz := tile.z - z
	mask := (u64(1) << dz) - 1
	return {dz = dz, x = u32(u64(tile.x) & mask), y = u32(u64(tile.y) & mask)}, true
}

// The part of the source tile, in its units and widened to whole ones,
// that the cut tile and `buffer` around it cover.
@(private, require_results)
cut_reach :: proc(self: Cut, buffer: i64) -> Cut_Bounds {
	size := i64(1) << self.dz
	edge :: proc(at: u32, end: i64) -> i64 {
		return (i64(at) + end) * i64(mln_style.EXTENT)
	}
	min_ := [2]i64 {
		support.div_euclid(edge(self.x, 0) - buffer, size),
		support.div_euclid(edge(self.y, 0) - buffer, size),
	}
	ceil :: proc(at, size: i64) -> i64 {
		return support.div_euclid(at + size - 1, size)
	}
	max_ := [2]i64{ceil(edge(self.x, 1) + buffer, size), ceil(edge(self.y, 1) + buffer, size)}
	return {min = min_, max = max_}
}

// The rings of `polygon` of the source tile, which `bounds` bound, in
// the cut tile's units, where they reach past its buffer; not ok for a
// polygon `WHOLE_POLYGON_TILES` tiles across or more, and for one
// past the cut tile's coordinates. Returns memory from `allocator`.
@(private = "file", require_results)
cut_whole :: proc(
	self: Cut,
	polygon: ^mln_style.Tile_Feature_Geometry_Collection,
	bounds: ^Cut_Bounds,
	allocator := context.allocator,
) -> (
	rings: [dynamic]mln_style.Geometry_Coordinates,
	ok: bool,
) {
	scale := i64(1) << self.dz
	extent := i64(mln_style.EXTENT)
	limit := i64(WHOLE_POLYGON_TILES) * extent
	for axis in 0 ..< 2 {
		if (bounds.max[axis] - bounds.min[axis]) * scale >= limit {
			return {}, false
		}
	}
	in_tile :: proc(at: i16, tile: u32, scale, extent: i64) -> (value: i16, ok: bool) {
		return support.try_int_cast(i16, i64(at) * scale - i64(tile) * extent)
	}
	whole := make([dynamic]mln_style.Geometry_Coordinates, 0, len(polygon.rings), allocator)
	defer if !ok {
		for ring in whole {
			delete(ring)
		}
		delete(whole)
	}
	for ring, i in polygon.rings {
		append(&whole, make(mln_style.Geometry_Coordinates, 0, len(ring), allocator))
		for p in ring {
			x := in_tile(p.x, self.x, scale, extent) or_return
			y := in_tile(p.y, self.y, scale, extent) or_return
			append(&whole[i], [2]i16{x, y})
		}
	}
	return whole, true
}

// `geometry` of the source tile, as a feature of `kind` of a layer of
// `extent` units across, in the cut tile's units, clipped to the cut
// tile and its buffer: each point of a multipoint, each piece of a line
// that leaves and comes back, and each ring are geometries of their own,
// and a ring that leaves runs along the edge it left by. Empty if nothing
// is left. Returns memory from `allocator`; free it with
// `mln_style.tile_feature_geometry_collection_destroy`.
@(private, require_results)
cut_geometry :: proc(
	self: Cut,
	kind: mln_style.Feature_Type,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	extent: u32,
	allocator := context.allocator,
) -> mln_style.Tile_Feature_Geometry_Collection {
	if geometry.heights != nil {
		return cut_geometry_clip(self, kind, geometry, extent, 3, allocator)
	}
	return cut_geometry_clip(self, kind, geometry, extent, 2, allocator)
}

// `cut_geometry` with points of `N` coordinates: x and y, and with 3 the height.
// Clips in floating point before rounding the positions into tile coordinates.
@(private = "file", require_results)
cut_geometry_clip :: proc(
	self: Cut,
	kind: mln_style.Feature_Type,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	extent: u32,
	$N: int,
	allocator: runtime.Allocator,
) -> mln_style.Tile_Feature_Geometry_Collection {
	scale := f64(u64(1) << self.dz)
	offset := [2]f64{f64(self.x), f64(self.y)} * f64(mln_style.EXTENT)
	rings := make([dynamic][dynamic][N]f64, 0, len(geometry.rings), allocator)
	when N == 3 {
		rest := geometry.heights.meters[:]
	}
	for ring in geometry.rings {
		points := make([dynamic][N]f64, 0, len(ring), allocator)
		for p in ring {
			at := ([2]f64)(p) * scale - offset
			when N == 3 {
				meters: f32
				if len(rest) > 0 {
					meters, rest = rest[0], rest[1:]
				}
				append(&points, [3]f64{at.x, at.y, f64(meters)})
			} else {
				append(&points, at)
			}
		}
		append(&rings, points)
	}
	buffer_ := buffer(extent)
	start, end := f64(-buffer_), f64(i64(mln_style.EXTENT) + buffer_)
	clipped := clip_on_axis(clip_on_axis(rings, kind, start, end, 0, allocator), kind, start, end, 1, allocator)
	defer clip_rings_destroy(clipped)
	cut := mln_style.Tile_Feature_Geometry_Collection {
		rings = make([dynamic]mln_style.Geometry_Coordinates, 0, len(clipped), allocator),
	}
	when N == 3 {
		heights := mln_style.Heights {
			mode   = geometry.heights.mode,
			meters = make([dynamic]f32, allocator),
		}
	}
	for ring in clipped {
		points := make(mln_style.Geometry_Coordinates, 0, len(ring), allocator)
		for p in ring {
			// Every coordinate is within the buffer, so an `i16`.
			append(
				&points,
				[2]i16 {
					support.saturating_cast(i16, support.round(p[0])),
					support.saturating_cast(i16, support.round(p[1])),
				},
			)
			when N == 3 {
				append(&heights.meters, f32(p[2]))
			}
		}
		append(&cut.rings, points)
	}
	when N == 3 {
		cut.heights = new_clone(heights, allocator)
	}
	return cut
}

@(private = "file")
clip_rings_destroy :: proc(rings: [dynamic][dynamic][$N]f64) {
	for ring in rings {
		delete(ring)
	}
	delete(rings)
}

// Clips `rings` to `start..=end` on `axis` (0 for `x`). Takes ownership of
// `rings`. Returns memory from `allocator`.
@(private, require_results)
clip_on_axis :: proc(
	rings: [dynamic][dynamic][$N]f64,
	kind: mln_style.Feature_Type,
	start: f64,
	end: f64,
	axis: int,
	allocator := context.allocator,
) -> [dynamic][dynamic][N]f64 {
	defer clip_rings_destroy(rings)
	clipped := make([dynamic][dynamic][N]f64, allocator)
	switch kind {
	case .Point:
		for ring in rings {
			for p in ring {
				if start <= p[axis] && p[axis] <= end {
					append(&clipped, slice.clone_to_dynamic([][N]f64{p}, allocator))
				}
			}
		}
	case .Line_String, .Polygon:
		for line in rings {
			parts := clip_line(line[:], start, end, axis, kind == .Polygon, allocator)
			append(&clipped, ..parts[:])
			delete(parts)
		}
	case .Unknown:
	}
	return clipped
}

// Clips a closed ring to the box `bounds` (left, top, right, bottom), keeping
// the edges where it crosses the box. The returned ring is closed, or empty.
// Returns memory from `allocator`.
@(require_results)
clip_ring :: proc(ring: [][2]f64, bounds: [4]f64, allocator := context.allocator) -> [][2]f64 {
	left, top, right, bottom := bounds[0], bounds[1], bounds[2], bounds[3]
	// The one part, if any, that `clip_line` makes of a polygon's ring.
	only_part :: proc(parts: [dynamic][dynamic][2]f64) -> [][2]f64 {
		defer delete(parts)
		return parts[0][:] if len(parts) > 0 else nil
	}
	slice_ := only_part(clip_line(ring, left, right, 0, true, allocator))
	defer delete(slice_, allocator)
	return only_part(clip_line(slice_, top, bottom, 1, true, allocator))
}

// The parts of `line` within `start..=end` on `axis`; for a `polygon`'s
// ring, the one ring that runs along the bounds where it left them. Returns
// memory from `allocator`.
@(private, require_results)
clip_line :: proc(
	line: [][$N]f64,
	start: f64,
	end: f64,
	axis: int,
	polygon: bool,
	allocator := context.allocator,
) -> [dynamic][dynamic][N]f64 {
	parts := make([dynamic][dynamic][N]f64, allocator)
	if len(line) == 0 {
		return parts
	}
	last := line[len(line) - 1]
	slice_ := make([dynamic][N]f64, allocator)
	for i in 0 ..< len(line) - 1 {
		p1, p2 := line[i], line[i + 1]
		a, b := p1[axis], p2[axis]
		exited := false
		if a < start {
			if b >= start {
				append(&slice_, intersection(p1, p2, start, axis))
			}
		} else if a > end {
			if b <= end {
				append(&slice_, intersection(p1, p2, end, axis))
			}
		} else {
			append(&slice_, p1)
		}
		if b < start && a >= start {
			append(&slice_, intersection(p1, p2, start, axis))
			exited = true
		}
		if b > end && a <= end {
			append(&slice_, intersection(p1, p2, end, axis))
			exited = true
		}
		if !polygon && exited {
			append(&parts, slice_)
			slice_ = make([dynamic][N]f64, allocator)
		}
	}
	if start <= last[axis] && last[axis] <= end {
		append(&slice_, last)
	}
	if polygon && len(slice_) > 0 {
		if first, closing := slice_[0], slice_[len(slice_) - 1]; first != closing {
			append(&slice_, first)
		}
	}
	if len(slice_) > 0 {
		append(&parts, slice_)
	} else {
		delete(slice_)
	}
	return parts
}

// The point of `p1`–`p2` whose `axis` coordinate is `at`.
@(private = "file", require_results)
intersection :: proc(p1, p2: [$N]f64, at: f64, axis: int) -> [N]f64 {
	t := (at - p1[axis]) / (p2[axis] - p1[axis])
	p := p1 + (p2 - p1) * t
	p[axis] = at
	return p
}

// A box in a tile's units, its edges included.
@(private)
Cut_Bounds :: struct {
	min: [2]i64 `debug:"min"`,
	max: [2]i64 `debug:"max"`,
}

// The bounds of `geometry`'s points; not ok if it has none.
@(private = "file", require_results)
cut_bounds_of :: proc(geometry: ^mln_style.Tile_Feature_Geometry_Collection) -> (bounds: Cut_Bounds, ok: bool) {
	for ring in geometry.rings {
		for p in ring {
			at := ([2]i64)(p)
			if !ok {
				bounds, ok = {at, at}, true
				continue
			}
			for axis in 0 ..< 2 {
				bounds.min[axis] = min(bounds.min[axis], at[axis])
				bounds.max[axis] = max(bounds.max[axis], at[axis])
			}
		}
	}
	return
}

@(private = "file", require_results)
cut_bounds_overlaps :: proc(self, other: ^Cut_Bounds) -> bool {
	for axis in 0 ..< 2 {
		if self.min[axis] > other.max[axis] || other.min[axis] > self.max[axis] {
			return false
		}
	}
	return true
}

// A tile's data at its tileset's last zoom, which the deeper tiles cut from
// it share, and each of its layers that they have read, decoded once for
// all of them and kept while any of them is.
//
// Made by `support.arc_create(ancestor_make(data), ancestor_destroy)`. Crosses
// threads.
Ancestor :: struct {
	using arc:          support.Arc,
	data:               Tile_Tile_Data, // Owned.
	mutex:              sync.Mutex,
	// By layer name; nil for a layer the data lacks.
	layers:             map[string]^Ancestor_Layer, // Owned, its keys too; each value Strong; guarded by mutex.
	contents_allocator: runtime.Allocator,
}

// An ancestor's layer, decoded once for all the tiles cut from it. Lives only
// behind its refcount. Crosses threads.
@(private)
Ancestor_Layer :: struct {
	using arc:          support.Arc,
	name:               string, // Owned.
	// The units across the tile of the layer as encoded.
	extent:             u32,
	features:           [dynamic]Ancestor_Feature, // Owned.
	contents_allocator: runtime.Allocator,
}

// Frees the name and the features, in that order.
@(private = "file")
ancestor_layer_destroy :: proc(self: ^Ancestor_Layer) {
	delete(self.name, self.contents_allocator)
	support.destroy_list(&self.features, ancestor_feature_destroy, self.contents_allocator)
}

// The properties of an ancestor's feature, which the features cut from it
// share. Lives only behind its refcount. Crosses threads.
@(private)
Cut_Properties :: struct {
	using arc:          support.Arc,
	properties:         union #no_nil {
		Mvt_Tags, // Owned.
		mln_style.Property_Map, // Owned.
	},
	contents_allocator: runtime.Allocator,
}

@(private = "file")
cut_properties_destroy :: proc(self: ^Cut_Properties) {
	switch &properties in self.properties {
	case Mvt_Tags:
		mvt_tags_destroy(&properties, self.contents_allocator)
	case mln_style.Property_Map:
		mln_style.sorted_map_destroy(&properties)
	}
}

// The value of `key`; not ok for none or a null value. Borrowed: valid while
// the properties live.
@(private = "file")
cut_properties_value_ref :: proc(self: ^Cut_Properties, key: string) -> (value: mln_style.Value_Ref, ok: bool) {
	property: ^mln_style.Feature_Value
	switch &properties in self.properties {
	case Mvt_Tags:
		property = mvt_tags_get(&properties, key)
	case mln_style.Property_Map:
		property = mln_style.sorted_map_get(&properties, key) or_else nil
	}
	if property == nil {
		return {}, false
	}
	if _, is_null := property.(mln_style.Feature_Value_Null); is_null {
		return {}, false
	}
	return mln_style.value_ref_from_value(property), true
}

// Every property: borrowed, valid while `self` lives, or in temp memory.
@(private = "file", require_results)
cut_properties_all :: proc(self: ^Cut_Properties) -> ^mln_style.Property_Map {
	switch &properties in self.properties {
	case Mvt_Tags:
		return new_clone(mvt_tags_properties(&properties, context.temp_allocator), context.temp_allocator)
	case mln_style.Property_Map:
		return &properties
	}
	return nil
}

// Every property. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
cut_properties_own_all :: proc(self: ^Cut_Properties, allocator: runtime.Allocator) -> mln_style.Property_Map {
	switch &properties in self.properties {
	case Mvt_Tags:
		return mvt_tags_properties(&properties, allocator)
	case mln_style.Property_Map:
		return mln_style.value_object_clone(&properties, allocator)
	}
	return {}
}

// A feature of an ancestor's layer, and where it lies. Read it as a
// `mln_style.Geometry_Tile_Feature`: `&feature.geometry_tile_feature`.
Ancestor_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	kind:                  mln_style.Feature_Type,
	id:                    mln_style.Identifier, // Owned.
	properties:            ^Cut_Properties, // Strong.
	geometry:              mln_style.Tile_Feature_Geometry_Collection, // Owned.
	// nil for a feature without points.
	bounds:                Maybe(Cut_Bounds),
}

// Frees the id (from `allocator`), releases the properties and frees the
// geometry, in that order.
@(private = "file")
ancestor_feature_destroy :: proc(self: ^Ancestor_Feature, allocator := context.allocator) {
	mln_style.identifier_destroy(&self.id, allocator)
	support.arc_release(self.properties)
	mln_style.tile_feature_geometry_collection_destroy(&self.geometry)
	self^ = {}
}

// Takes ownership of `data`. The layers it decodes come from `allocator`; free
// it with `ancestor_destroy`.
@(require_results)
ancestor_make :: proc(data: Tile_Tile_Data, allocator := context.allocator) -> Ancestor {
	return {data = data, layers = make(map[string]^Ancestor_Layer, allocator), contents_allocator = allocator}
}

// Destroys the data and releases the layers, in that order.
ancestor_destroy :: proc(self: ^Ancestor) {
	tile_tile_data_destroy(&self.data)
	for name, layer in self.layers {
		delete(name, self.contents_allocator)
		support.arc_release(layer)
	}
	delete(self.layers)
}

// Layer `name`, decoded: a new strong reference, to release with
// `support.arc_release`; nil if the data has none. The error lives in temp
// memory.
@(private)
ancestor_layer :: proc(self: ^Ancestor, name: string) -> (layer: ^Ancestor_Layer, err: Tile_Error) {
	{
		sync.guard(&self.mutex)
		if known, found := self.layers[name]; found {
			return support.arc_clone(known), nil
		}
	}
	// Decoded unlocked: a cut tile reading another layer needn't wait.
	allocator := self.contents_allocator
	made: ^Ancestor_Layer
	data_layer, ok := tile_tile_data_layer(&self.data, name, allocator) or_return
	defer tile_layer_destroy(&data_layer)
	if ok {
		decoded := ancestor_layer_decode(&data_layer, allocator) or_return
		made = support.arc_create(decoded, ancestor_layer_destroy, allocator)
	}
	// What another thread put in first stands; ours is then released unlocked.
	unused: ^Ancestor_Layer
	{
		sync.guard(&self.mutex)
		if known, found := self.layers[name]; found {
			layer, unused = support.arc_clone(known), made
		} else {
			self.layers[strings.clone(name, allocator)] = made
			layer = support.arc_clone(made)
		}
	}
	support.arc_release(unused)
	return layer, nil
}

// Returns memory from `allocator`; free it with `ancestor_layer_destroy`.
@(private = "file")
ancestor_layer_decode :: proc(
	layer: ^Tile_Layer,
	allocator := context.allocator,
) -> (
	decoded: Ancestor_Layer,
	err: Tile_Error,
) {
	decode_feature :: proc(
		layer: ^Tile_Layer,
		index: int,
		dictionary: ^^Mvt_Dictionary,
		allocator: runtime.Allocator,
	) -> (
		decoded: Ancestor_Feature,
		err: Tile_Error,
	) {
		feature := tile_layer_feature(layer, index, allocator) or_return
		defer tile_data_feature_destroy(&feature)
		borrowed := tile_data_feature_geometry(&feature) or_return
		geometry := mln_style.tile_feature_geometry_collection_clone(borrowed, allocator)
		view := &feature.geometry_tile_feature
		bounds, has_points := cut_bounds_of(&geometry)
		properties := Cut_Properties {
			contents_allocator = allocator,
		}
		if mvt, is_mvt := &feature.variant.(Tile_Data_Feature_Mvt); is_mvt {
			properties.properties = mvt_feature_owned_tags(&mvt.feature, dictionary, allocator)
		} else {
			properties.properties = mln_style.geometry_tile_feature_own_properties(view, allocator)
		}
		return Ancestor_Feature {
				geometry_tile_feature = {vtable = &ancestor_feature_vtable},
				kind = mln_style.geometry_tile_feature_feature_type(view),
				id = mln_style.geometry_tile_feature_id(view, allocator),
				properties = support.arc_create(properties, cut_properties_destroy, allocator),
				bounds = bounds if has_points else nil,
				geometry = geometry,
			},
			nil
	}
	dictionary: ^Mvt_Dictionary // Strong. nil until an MVT feature needs it.
	defer support.arc_release(dictionary)
	count := tile_layer_len(layer)
	features := make([dynamic]Ancestor_Feature, 0, count, allocator)
	for index in 0 ..< count {
		// A feature decodes into temp memory: given back after each, but for
		// an error, which lives there.
		temp: runtime.Arena_Temp
		if allocator != context.temp_allocator {
			temp = runtime.default_temp_allocator_temp_begin()
		}
		feature, feature_err := decode_feature(layer, index, &dictionary, allocator)
		if feature_err != nil {
			if temp.arena != nil {
				runtime.arena_temp_ignore(temp)
			}
			support.destroy_list(&features, ancestor_feature_destroy, allocator)
			return {}, feature_err
		}
		runtime.default_temp_allocator_temp_end(temp)
		append(&features, feature)
	}
	return Ancestor_Layer {
			name = strings.clone(tile_layer_name(layer), allocator),
			extent = tile_layer_extent(layer),
			features = features,
			contents_allocator = allocator,
		},
		nil
}

// The `mln_wire` shared kind of ancestors, which cross to a worker once for all
// the tiles cut from them: the marker of `shared_ancestor_type`, whose values
// are `Ancestor`s.
@(private)
Shared_Ancestor :: struct {}

// The procs that write and read a `Shared_Ancestor`.
@(private, rodata)
shared_ancestor_type := mln_wire.Kind_Type(Shared_Ancestor, Ancestor) {
	write = shared_ancestor_write,
	read  = shared_ancestor_read,
}

@(private = "file")
shared_ancestor_write :: proc(ancestor: ^Ancestor, w: ^mln_wire.Writer) {
	tile_tile_data_write(&ancestor.data, w)
}

// A new strong reference, from `context.allocator`.
@(private = "file")
shared_ancestor_read :: proc(r: ^mln_wire.Reader) -> (value: ^Ancestor, ok: bool) {
	data := tile_tile_data_read(Tile_Tile_Data, r) or_return
	return support.arc_create(ancestor_make(data), ancestor_destroy), true
}

@(private = "file", rodata)
ancestor_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type   = ancestor_feature_feature_type,
	value_ref      = ancestor_feature_value_ref,
	properties     = ancestor_feature_properties,
	own_properties = ancestor_feature_own_properties,
	id             = ancestor_feature_id,
	geometries     = ancestor_feature_geometries,
}

@(private = "file")
ancestor_feature_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	return container_of(f, Ancestor_Feature, "geometry_tile_feature").kind
}

@(private = "file")
ancestor_feature_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	return cut_properties_value_ref(container_of(f, Ancestor_Feature, "geometry_tile_feature").properties, key)
}

@(private = "file")
ancestor_feature_properties :: proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
	return cut_properties_all(container_of(f, Ancestor_Feature, "geometry_tile_feature").properties)
}

@(private = "file")
ancestor_feature_own_properties :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	allocator: runtime.Allocator,
) -> mln_style.Property_Map {
	return cut_properties_own_all(container_of(f, Ancestor_Feature, "geometry_tile_feature").properties, allocator)
}

@(private = "file")
ancestor_feature_id :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	allocator: runtime.Allocator,
) -> mln_style.Identifier {
	return mln_style.identifier_clone(&container_of(f, Ancestor_Feature, "geometry_tile_feature").id, allocator)
}

// The feature's whole geometry, in its ancestor's units.
@(private = "file")
ancestor_feature_geometries :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> (
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	err: mln_style.Error,
) {
	return &container_of(f, Ancestor_Feature, "geometry_tile_feature").geometry, nil
}

// A tile's data cut from its ancestor's, and each layer's cut once read.
//
// Made by `support.arc_create(cut_data_make(ancestor, cut), cut_data_destroy)`.
// Crosses threads.
Cut_Data :: struct {
	using arc:          support.Arc,
	ancestor:           ^Ancestor, // Strong.
	cut:                Cut,
	mutex:              sync.Mutex,
	// By layer name; nil for a layer the ancestor lacks.
	layers:             map[string]^Cut_Layer, // Owned, its keys too; each value Strong; guarded by mutex.
	contents_allocator: runtime.Allocator,
}

// The features of an ancestor's layer that reach a cut tile. They keep what
// they are read for, so that reading them needn't decode the ancestor's
// layer again. Lives only behind its refcount. Crosses threads.
Cut_Layer :: struct {
	using arc:          support.Arc,
	name:               string, // Owned.
	features:           [dynamic]Cut_Feature, // Owned.
	ancestor:           ^Ancestor_Layer, // Strong.
	cut:                Cut,
	contents_allocator: runtime.Allocator,
}

// Frees the name and the features and releases the ancestor's layer, in that
// order. The last `support.arc_release` of a layer runs it.
cut_layer_destroy :: proc(self: ^Cut_Layer) {
	delete(self.name, self.contents_allocator)
	support.destroy_list(&self.features, cut_feature_destroy, self.contents_allocator)
	support.arc_release(self.ancestor)
}

// The geometry of `feature`, one of the layer's polygon features, in
// the cut tile's units, with each polygon whole that reaches the tile's
// buffer and is under `WHOLE_POLYGON_TILES` tiles across; a larger
// one is clipped to the buffer, as the feature's own geometry is.
// Not ok for a feature of another type. Returns memory from `allocator`; free it
// with `mln_style.tile_feature_geometry_collection_destroy`.
@(private, require_results)
cut_layer_whole_polygons :: proc(
	self: ^Cut_Layer,
	feature: ^Cut_Feature,
	allocator := context.allocator,
) -> (
	whole_polygons: mln_style.Tile_Feature_Geometry_Collection,
	ok: bool,
) {
	if feature.kind != .Polygon {
		return {}, false
	}
	if feature.ancestor_index < 0 || feature.ancestor_index >= len(self.ancestor.features) {
		return {}, false
	}
	whole := &self.ancestor.features[feature.ancestor_index]
	extent := self.ancestor.extent
	reach := cut_reach(self.cut, buffer(extent))
	rings := make([dynamic]mln_style.Geometry_Coordinates, allocator)
	polygons := mln_style.classify_rings(&whole.geometry, allocator)
	defer delete(polygons, allocator)
	for &polygon in polygons {
		defer mln_style.tile_feature_geometry_collection_destroy(&polygon)
		bounds := cut_bounds_of(&polygon) or_continue
		if !cut_bounds_overlaps(&bounds, &reach) {
			continue
		}
		if whole_rings, fits := cut_whole(self.cut, &polygon, &bounds, allocator); fits {
			append(&rings, ..whole_rings[:])
			delete(whole_rings)
		} else {
			clipped := cut_geometry(self.cut, .Polygon, &polygon, extent, allocator)
			append(&rings, ..clipped.rings[:])
			// The rings live on in `rings`.
			clear(&clipped.rings)
			mln_style.tile_feature_geometry_collection_destroy(&clipped)
		}
	}
	return {rings = rings}, true
}

// A cut layer's view of its ancestor's layer: each feature's whole
// geometry, in the ancestor's units, and the features near the cut tile
// that don't reach it. A layout that lays a label out along a whole line
// reads it here, so that where the tile was cut doesn't show. Goes by value.
Uncut :: struct {
	layer: ^Cut_Layer, // Borrowed: valid while the tile's layer lives.
}

// The cut tile's units in one of the ancestor's: `2^dz`.
@(require_results)
uncut_scale :: proc(self: Uncut) -> f64 {
	return f64(u64(1) << self.layer.cut.dz)
}

// `point`, in the ancestor's units, in the cut tile's.
@(require_results)
uncut_to_cut :: proc(self: Uncut, point: [2]f64) -> [2]f64 {
	cut := self.layer.cut
	return point * uncut_scale(self) - [2]f64{f64(cut.x), f64(cut.y)} * f64(mln_style.EXTENT)
}

// The whole geometry of the cut layer's feature `index`, in the
// ancestor's units; nil past the end. Borrowed: valid while the layer lives.
@(require_results)
uncut_geometry :: proc(self: Uncut, index: int) -> ^mln_style.Tile_Feature_Geometry_Collection {
	if index < 0 || index >= len(self.layer.features) {
		return nil
	}
	// The cut layer's features index the ancestor's they are cut from.
	return &self.layer.ancestor.features[self.layer.features[index].ancestor_index].geometry
}

// The cursor of `uncut_nearby_next`.
Uncut_Nearby_Iter :: struct {
	layer: ^Cut_Layer, // Borrowed: valid while the layer lives.
	reach: Cut_Bounds,
	index: int,
}

// The ancestor's features that aren't in the cut layer but come within
// `distance` of the cut tile, in its units, in the ancestor's order: `it :=
// uncut_nearby(uncut, distance); for feature in uncut_nearby_next(&it)`.
@(require_results)
uncut_nearby :: proc(self: Uncut, distance: i64) -> Uncut_Nearby_Iter {
	return {layer = self.layer, reach = cut_reach(self.layer.cut, distance), index = 0}
}

// The next feature. Borrowed: valid while the layer lives.
uncut_nearby_next :: proc(it: ^Uncut_Nearby_Iter) -> (feature: ^Ancestor_Feature, ok: bool) {
	for it.index < len(it.layer.ancestor.features) {
		index := it.index
		it.index += 1
		candidate := &it.layer.ancestor.features[index]
		bounds := candidate.bounds.? or_continue
		if !cut_bounds_overlaps(&bounds, &it.reach) {
			continue
		}
		// The cut layer's features are in the ancestor's order.
		_, is_cut := support.binary_search_by_key(it.layer.features[:], index, proc(item: Cut_Feature) -> int {
			return item.ancestor_index
		})
		if !is_cut {
			return candidate, true
		}
	}
	return nil, false
}

// A feature of a `Cut_Layer`, with its geometry in the cut tile. Read it as a
// `mln_style.Geometry_Tile_Feature`: `&feature.geometry_tile_feature`.
Cut_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	kind:                  mln_style.Feature_Type,
	id:                    mln_style.Identifier, // Owned.
	// Shared with the ancestor's feature.
	properties:            ^Cut_Properties, // Strong.
	geometry:              mln_style.Tile_Feature_Geometry_Collection, // Owned.
	// The feature's index in its ancestor's layer.
	ancestor_index:        int,
}

// Frees the id (from `allocator`), releases the properties and frees the
// geometry, in that order.
@(private = "file")
cut_feature_destroy :: proc(self: ^Cut_Feature, allocator := context.allocator) {
	mln_style.identifier_destroy(&self.id, allocator)
	support.arc_release(self.properties)
	mln_style.tile_feature_geometry_collection_destroy(&self.geometry)
	self^ = {}
}

@(private = "file", rodata)
cut_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type   = cut_feature_feature_type,
	value_ref      = cut_feature_value_ref,
	properties     = cut_feature_properties,
	own_properties = cut_feature_own_properties,
	id             = cut_feature_id,
	geometries     = cut_feature_geometries,
}

@(private = "file")
cut_feature_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	return container_of(f, Cut_Feature, "geometry_tile_feature").kind
}

@(private = "file")
cut_feature_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	return cut_properties_value_ref(container_of(f, Cut_Feature, "geometry_tile_feature").properties, key)
}

@(private = "file")
cut_feature_properties :: proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
	return cut_properties_all(container_of(f, Cut_Feature, "geometry_tile_feature").properties)
}

@(private = "file")
cut_feature_own_properties :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	allocator: runtime.Allocator,
) -> mln_style.Property_Map {
	return cut_properties_own_all(container_of(f, Cut_Feature, "geometry_tile_feature").properties, allocator)
}

@(private = "file")
cut_feature_id :: proc(f: ^mln_style.Geometry_Tile_Feature, allocator: runtime.Allocator) -> mln_style.Identifier {
	return mln_style.identifier_clone(&container_of(f, Cut_Feature, "geometry_tile_feature").id, allocator)
}

@(private = "file")
cut_feature_geometries :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> (
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	err: mln_style.Error,
) {
	return &container_of(f, Cut_Feature, "geometry_tile_feature").geometry, nil
}

// Takes ownership of the reference `ancestor`. The layers it cuts come from
// `allocator`; free it with `cut_data_destroy`.
@(require_results)
cut_data_make :: proc(ancestor: ^Ancestor, cut: Cut, allocator := context.allocator) -> Cut_Data {
	return {
		ancestor = ancestor,
		cut = cut,
		layers = make(map[string]^Cut_Layer, allocator),
		contents_allocator = allocator,
	}
}

// Releases the ancestor and the layers, in that order. Leaves the zero value
// but for `arc`.
cut_data_destroy :: proc(self: ^Cut_Data) {
	support.arc_release(self.ancestor)
	for name, layer in self.layers {
		delete(name, self.contents_allocator)
		support.arc_release(layer)
	}
	delete(self.layers)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Layer `name`, cut to the tile: a new strong reference, to release with
// `support.arc_release`; nil if the ancestor has none. The error lives in temp
// memory.
@(private)
cut_data_layer :: proc(self: ^Cut_Data, name: string) -> (layer: ^Cut_Layer, err: Tile_Error) {
	{
		sync.guard(&self.mutex)
		if known, found := self.layers[name]; found {
			return support.arc_clone(known), nil
		}
	}
	allocator := self.contents_allocator
	made: ^Cut_Layer
	whole := ancestor_layer(self.ancestor, name) or_return
	defer support.arc_release(whole)
	if whole != nil {
		made = support.arc_create(cut_data_cut_layer(self, whole), cut_layer_destroy, allocator)
	}
	// What another thread put in first stands; ours is then released unlocked.
	unused: ^Cut_Layer
	{
		sync.guard(&self.mutex)
		if known, found := self.layers[name]; found {
			layer, unused = support.arc_clone(known), made
		} else {
			self.layers[strings.clone(name, allocator)] = made
			layer = support.arc_clone(made)
		}
	}
	support.arc_release(unused)
	return layer, nil
}

// The features of the ancestor's `layer` that reach the cut tile. Returns
// memory from the data's allocator; free it with `cut_layer_destroy`.
@(private = "file", require_results)
cut_data_cut_layer :: proc(self: ^Cut_Data, layer: ^Ancestor_Layer) -> Cut_Layer {
	allocator := self.contents_allocator
	reach := cut_reach(self.cut, buffer(layer.extent))
	features := make([dynamic]Cut_Feature, allocator)
	for &feature, ancestor_index in layer.features {
		bounds := feature.bounds.? or_continue
		if !cut_bounds_overlaps(&bounds, &reach) {
			continue
		}
		geometry := cut_geometry(self.cut, feature.kind, &feature.geometry, layer.extent, allocator)
		if len(geometry.rings) == 0 {
			mln_style.tile_feature_geometry_collection_destroy(&geometry)
			continue
		}
		append(
			&features,
			Cut_Feature {
				geometry_tile_feature = {vtable = &cut_feature_vtable},
				kind = feature.kind,
				id = mln_style.identifier_clone(&feature.id, allocator),
				properties = support.arc_clone(feature.properties),
				geometry = geometry,
				ancestor_index = ancestor_index,
			},
		)
	}
	return {
		name = strings.clone(layer.name, allocator),
		features = features,
		ancestor = support.arc_clone(layer),
		cut = self.cut,
		contents_allocator = allocator,
	}
}

@(private)
cut_data_has_layer :: proc(self: ^Cut_Data, name: string) -> (has: bool, err: Tile_Error) {
	return tile_tile_data_has_layer(&self.ancestor.data, name)
}

@(private)
cut_data_write :: proc(self: ^Cut_Data, w: ^mln_wire.Writer) {
	mln_wire.write(&shared_ancestor_type, self.ancestor, w)
	mln_wire.writer_push(w, self.cut.dz)
	mln_wire.u32_write(&self.cut.x, w)
	mln_wire.u32_write(&self.cut.y, w)
}

// What the data owns comes from `context.allocator`; free it with
// `cut_data_destroy`.
@(private)
cut_data_read :: proc(r: ^mln_wire.Reader) -> (value: Cut_Data, ok: bool) {
	// What `cut_of` gives: a tile at most 32 zooms deeper, inside its
	// ancestor.
	read_cut :: proc(r: ^mln_wire.Reader) -> (cut: Cut, ok: bool) {
		cut.dz = mln_wire.reader_byte(r) or_return
		cut.x = mln_wire.u32_read(u32, r) or_return
		cut.y = mln_wire.u32_read(u32, r) or_return
		if cut.dz < 1 || cut.dz > 32 {
			return {}, false
		}
		side := u64(1) << cut.dz
		return cut, u64(cut.x) < side && u64(cut.y) < side
	}
	ancestor := mln_wire.read(&shared_ancestor_type, r) or_return
	defer if !ok {
		support.arc_release(ancestor)
	}
	return cut_data_make(ancestor, read_cut(r) or_return), true
}
