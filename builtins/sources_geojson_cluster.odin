package mln_builtins

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import geo_index "mln:third_party/geo_index"
import geo_types "mln:third_party/geo_types"

// Point clustering, for GeoJSON sources with `cluster: true`.
//
// `Clusters` groups points into clusters for each zoom up to a maximum.
// At each zoom, from the maximum down, it visits the points and clusters of
// the zoom above in order; one that no cluster took yet, together with the
// others within the radius that no cluster took, becomes a cluster at their
// weighted center, if they hold at least the minimum number of points. A
// cluster's children are therefore the points and clusters it took at the
// zoom above.

// How points cluster.
Cluster_Options :: struct {
	// The highest zoom with clusters. Past it, every point stands alone.
	// At most `CLUSTER_MAX_ZOOM`; a higher one counts as `CLUSTER_MAX_ZOOM`.
	max_zoom:    u8,
	// How close points must be to cluster, in tile units.
	radius:      f64,
	// The size of a tile, in tile units.
	extent:      u16,
	// The fewest points that make a cluster.
	min_points:  int,
	// Whether the points' ids are their indices, as a GeoJSON source's
	// `generateId` gives them: the clusters' feature ids then start past
	// the last point's, as supercluster's do. Their `cluster_id`s don't.
	generate_id: bool,
}

// The highest `Cluster_Options.max_zoom`: a cluster ID holds the zoom of its
// children in five bits.
CLUSTER_MAX_ZOOM :: u8(30)

// The most points that can be clustered: a cluster ID holds the index of a
// point at a zoom in the bits its zoom leaves.
MAX_POINTS :: 1 << 27

// Computes a cluster's properties from its points' properties, as a GeoJSON
// source's `clusterProperties` do.
//
// An interface embedded in its implementation, borrowed while points cluster;
// nil without properties to aggregate.
Aggregate :: struct {
	vtable: ^Aggregate_VTable,
}

Aggregate_VTable :: struct {
	map_:   proc(
		self: ^Aggregate,
		properties: ^mln_style.Property_Map,
		allocator: runtime.Allocator,
	) -> mln_style.Property_Map `debug:"map"`,
	reduce: proc(self: ^Aggregate, accumulated: ^mln_style.Property_Map, other: ^mln_style.Property_Map),
}

// The properties that a point with `properties` contributes. Returns memory
// from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(require_results)
aggregate_map :: proc(
	self: ^Aggregate,
	properties: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> mln_style.Property_Map {
	return self.vtable.map_(self, properties, allocator)
}

// Folds `other`, the contribution of a point or of a cluster, into
// `accumulated`, whose keys and values come from its own allocator.
aggregate_reduce :: proc(self: ^Aggregate, accumulated: ^mln_style.Property_Map, other: ^mln_style.Property_Map) {
	self.vtable.reduce(self, accumulated, other)
}

// Why points can't be clustered, or a cluster can't be found; nil is success.
// Compare two with `==`.
Cluster_Error :: union {
	// The index of the feature.
	Cluster_Error_Not_A_Point,
	Cluster_Error_Too_Many_Points,
	Cluster_Error_No_Such_Cluster,
}

Cluster_Error_Not_A_Point :: distinct int

Cluster_Error_Too_Many_Points :: struct {}

Cluster_Error_No_Such_Cluster :: struct {}

cluster_error_format :: proc(b: ^strings.Builder, err: Cluster_Error) {
	switch e in err {
	case Cluster_Error_Not_A_Point:
		fmt.sbprintf(b, "feature %d is not a point", int(e))
	case Cluster_Error_Too_Many_Points:
		fmt.sbprintf(b, "more than %d points to cluster", MAX_POINTS)
	case Cluster_Error_No_Such_Cluster:
		strings.write_string(b, "no cluster with the specified id")
	}
}

// A cluster's ID: the zoom of its children, and the index there of the
// child it started from.
@(private = "file")
Cluster_Id :: distinct u32

// The ID of a cluster at `zoom` that started from the point or cluster
// at `origin` in the zoom above.
@(private = "file", require_results)
cluster_id_make :: proc(origin: int, zoom: u8) -> Cluster_Id {
	assert(origin < MAX_POINTS && zoom <= CLUSTER_MAX_ZOOM)
	return Cluster_Id((u32(origin) << 5) | u32(zoom + 1))
}

@(private = "file", require_results)
cluster_id_origin :: proc(self: Cluster_Id) -> int {
	return int(self >> 5)
}

@(private = "file", require_results)
cluster_id_child_zoom :: proc(self: Cluster_Id) -> int {
	return int(self & 0b11111)
}

// A point or a cluster at one zoom.
//
// Free it with `node_destroy`.
@(private = "file")
Node :: struct {
	// The position, in the world square.
	pos:        [2]f64,
	kind:       Kind,
	// The cluster that took this node at the zoom below, if one did.
	parent:     Maybe(Cluster_Id),
	// What the node contributes to its cluster's properties; nil without an
	// `Aggregate`.
	properties: ^mln_style.Shared_Property_Map, // Strong.
}

@(private = "file")
Kind :: union #no_nil {
	// The point of the feature at this index.
	u32,
	Kind_Cluster,
}

@(private = "file")
Kind_Cluster :: struct {
	id:         Cluster_Id,
	num_points: u32,
}

// Shares the properties. Free it with `node_destroy`.
@(private = "file", require_results)
node_clone :: proc(self: ^Node) -> Node {
	return {pos = self.pos, kind = self.kind, parent = self.parent, properties = support.arc_clone(self.properties)}
}

@(private = "file")
node_destroy :: proc(self: ^Node) {
	support.arc_release(self.properties)
	self^ = {}
}

@(private = "file", require_results)
node_num_points :: proc(self: ^Node) -> u32 {
	switch kind in self.kind {
	case u32:
		return 1
	case Kind_Cluster:
		return kind.num_points
	}
	return 0
}

// What `node` contributes to its cluster's properties, or nil.
@(private = "file", require_results)
node_aggregated :: proc(node: ^Node) -> ^mln_style.Property_Map {
	return &node.properties.property_map if node.properties != nil else nil
}

// The nodes of one zoom, and their index. Free it with `level_destroy`.
@(private = "file")
Level :: struct {
	nodes: [dynamic]Node, // Owned.
	// Indexes `nodes` by position; nil when there are none.
	tree:  Maybe(geo_index.KD_Tree(f64)), // Owned.
}

@(private = "file")
level_destroy :: proc(self: ^Level) {
	support.destroy_list(&self.nodes, node_destroy)
	if tree, ok := &self.tree.?; ok {
		geo_index.kd_tree_destroy(tree)
	}
	self^ = {}
}

// Takes ownership of `nodes`. Returns memory from `allocator`; free it with
// `level_destroy`.
@(private = "file", require_results)
level_make :: proc(nodes: [dynamic]Node, allocator := context.allocator) -> Level {
	level := Level {
		nodes = nodes,
	}
	if len(nodes) > 0 {
		// `nodes` has at most MAX_POINTS nodes.
		builder := geo_index.kd_tree_builder_make(f64, u32(len(nodes)), allocator)
		for node in nodes {
			geo_index.kd_tree_builder_add(&builder, node.pos.x, node.pos.y)
		}
		tree, err := geo_index.kd_tree_builder_finish(builder)
		assert(err == nil) // The builder got as many nodes as it was made for.
		level.tree = tree
	}
	return level
}

// The indices of the nodes within `r` of `pos`, in the tree's order. Returns
// memory from `allocator`.
@(private = "file", require_results)
level_within :: proc(self: ^Level, pos: [2]f64, r: f64, allocator := context.allocator) -> []u32 {
	if tree, ok := &self.tree.?; ok {
		return geo_index.kd_tree_within(tree, pos.x, pos.y, r, allocator)
	}
	return nil
}

// The indices of the nodes in the box from `min_` to `max_`, in the tree's
// order. Returns memory from `allocator`.
@(private = "file", require_results)
level_range :: proc(self: ^Level, min_, max_: [2]f64, allocator := context.allocator) -> []u32 {
	if tree, ok := &self.tree.?; ok {
		return geo_index.kd_tree_range(tree, min_.x, min_.y, max_.x, max_.y, allocator)[:]
	}
	return nil
}

// Points, clustered for each zoom in the world square that a mapping puts
// them in.
//
// Free it with `clusters_destroy`. Crosses threads: nothing changes it.
Clusters :: struct {
	features:  [dynamic]mln_style.Feature(f64, ^mln_style.Shared_Property_Map), // Owned.
	options:   Cluster_Options,
	// How the points' lng/lat maps to the world square they cluster in.
	world:     mln_style.World_Mapping, // Owned.
	// The nodes of each zoom from 0 to `max_zoom + 1`, where every point
	// stands alone.
	levels:    [dynamic]Level, // Owned.
	allocator: runtime.Allocator,
}

clusters_destroy :: proc(self: ^Clusters) {
	for &feature in self.features {
		mln_style.feature_destroy(&feature, self.allocator)
	}
	delete(self.features)
	mln_style.world_mapping_destroy(&self.world)
	support.destroy_list(&self.levels, level_destroy)
	self^ = {}
}

// Clusters `features`, which must all be points in lng/lat, at their
// places in the world square of `world`, with cluster properties from
// `aggregate`. A point that `world` has no place for is left out, as
// is one outside the square of a world that doesn't wrap; one past the
// sides of a world that wraps is where its copy in the square is.
//
// Takes ownership of `features`, whose memory came from `allocator`, on every
// path; borrows `world`, which it clones, and `aggregate`, which may be nil.
// Returns memory from `allocator`; free it with `clusters_destroy`.
clusters_make :: proc(
	features: Features,
	world: ^mln_style.World_Mapping,
	options: Cluster_Options,
	aggregate: ^Aggregate,
	allocator := context.allocator,
) -> (
	clusters: Clusters,
	err: Cluster_Error,
) {
	features := features
	if len(features) > MAX_POINTS {
		features_destroy(&features)
		return {}, Cluster_Error_Too_Many_Points{}
	}
	options := options
	options.max_zoom = min(options.max_zoom, CLUSTER_MAX_ZOOM)
	clusters.options = options
	clusters.allocator = allocator
	clusters.features = make(
		[dynamic]mln_style.Feature(f64, ^mln_style.Shared_Property_Map),
		0,
		len(features),
		allocator,
	)
	for f in features {
		append(
			&clusters.features,
			mln_style.Feature(f64, ^mln_style.Shared_Property_Map) {
				geometry = f.geometry,
				properties = mln_style.shared_property_map_create(f.properties, allocator),
				id = f.id,
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	delete(features) // Its features moved.

	coords := make([]mln_style.Crs_Lat_Lng, len(clusters.features), allocator)
	defer delete(coords, allocator)
	for &f, i in clusters.features {
		point: geo_types.Point(f64)
		is_point := false
		if geometry, ok := &f.geometry.?; ok {
			point, is_point = geometry.(geo_types.Point(f64))
		}
		if !is_point {
			clusters_destroy(&clusters)
			return {}, Cluster_Error_Not_A_Point(i)
		}
		coords[i] = {point.coord.y, point.coord.x}
	}
	places := make([][2]f64, len(coords), allocator)
	defer delete(places, allocator)
	mln_style.world_mapping_world_from_lat_lngs(world, coords, places)
	valid := mln_style.world_mapping_valid_world_box(world)
	wraps := mln_style.world_mapping_wraps(world)
	points := make([dynamic]Node, 0, len(places), allocator)
	for place, i in places {
		// The tiles are of the square, where a world that wraps has
		// a copy of a point past its sides.
		pos := [2]f64{support.rem_euclid(place.x, 1.0) if wraps else place.x, place.y}
		placed :=
			support.is_finite(pos) &&
			(wraps || (valid.min.x <= pos.x && pos.x <= valid.max.x)) &&
			(valid.min.y <= pos.y && pos.y <= valid.max.y)
		if !placed {
			continue
		}
		properties: ^mln_style.Shared_Property_Map
		if aggregate != nil {
			mapped := aggregate_map(aggregate, &clusters.features[i].properties.property_map, allocator)
			properties = mln_style.shared_property_map_create(mapped, allocator)
		}
		append(&points, Node{pos = pos, kind = u32(i), properties = properties})
	}

	clusters.levels = make([dynamic]Level, 0, int(options.max_zoom) + 2, allocator)
	above := level_make(points, allocator)
	for zoom := int(options.max_zoom); zoom >= 0; zoom -= 1 {
		r := options.radius / (f64(options.extent) * support.powi(f64(2.0), i32(zoom)))
		level := cluster(&above, u8(zoom), r, options.min_points, aggregate, allocator)
		append(&clusters.levels, above)
		above = level
	}
	append(&clusters.levels, above)
	slice.reverse(clusters.levels[:])
	clusters.world = mln_style.world_mapping_clone(world)
	return clusters, nil
}

// The points and clusters of tile `x`, `y` at zoom `z`, with those
// within the radius of its edges. In a world that wraps, a tile at the
// antimeridian also has those across it; in one that doesn't, a tile
// outside the world square is empty.
//
// Returns memory from `allocator`; free it with `tile_features_destroy`.
@(require_results)
clusters_tile :: proc(self: ^Clusters, z: u8, x, y: u32, allocator := context.allocator) -> Tile_Features {
	level := &self.levels[min(z, self.options.max_zoom + 1)]
	z2 := support.powi(f64(2.0), i32(z))
	extent := f64(self.options.extent)
	r := self.options.radius / extent
	x, y := f64(x), f64(y)
	wrap := mln_style.world_mapping_wraps(&self.world)
	features := make(Tile_Features, allocator)
	if !wrap && (x >= z2 || y >= z2) {
		return features
	}
	top, bottom := (y - r) / z2, (y + 1.0 + r) / z2

	// What `add` reads and adds to.
	Add :: struct {
		self:     ^Clusters,
		level:    ^Level,
		z2:       f64,
		y:        f64,
		features: ^Tile_Features,
	}
	// Adds the nodes in the box from `min_` to `max_` of tile column `tile_x`.
	add :: proc(env: ^Add, min_, max_: [2]f64, tile_x: f64) {
		allocator := env.features.allocator
		extent := f64(env.self.options.extent)
		ids := level_range(env.level, min_, max_, allocator)
		defer delete(ids, allocator)
		for id in ids {
			node := &env.level.nodes[id]
			point := geo_types.point_make(
				support.saturating_cast(i16, math.round(extent * (node.pos.x * env.z2 - tile_x))),
				support.saturating_cast(i16, math.round(extent * (node.pos.y * env.z2 - env.y))),
			)
			append(env.features, clusters_tile_feature(env.self, node, point, allocator))
		}
	}
	env := Add{self, level, z2, y, &features}

	add(&env, {(x - r) / z2, top}, {(x + 1.0 + r) / z2, bottom}, x)
	if wrap && x == 0.0 {
		add(&env, {1.0 - r / z2, top}, {1.0, bottom}, z2)
	}
	if wrap && x == z2 - 1.0 {
		add(&env, {0.0, top}, {r / z2, bottom}, -1.0)
	}
	return features
}

// The points and clusters that cluster `cluster_id` took at the zoom
// above its own. Returns memory from `allocator`; free it with
// `features_destroy`.
clusters_children :: proc(
	self: ^Clusters,
	cluster_id: u32,
	allocator := context.allocator,
) -> (
	children: Features,
	err: Cluster_Error,
) {
	nodes := clusters_child_nodes(self, Cluster_Id(cluster_id), allocator) or_return
	defer delete(nodes)
	children = make(Features, 0, len(nodes), allocator)
	for node in nodes {
		append(&children, clusters_geojson(self, node, allocator))
	}
	return children, nil
}

// The points in cluster `cluster_id` on `page`. Returns memory from
// `allocator`; free it with `features_destroy`.
clusters_leaves :: proc(
	self: ^Clusters,
	cluster_id: u32,
	page: Page,
	allocator := context.allocator,
) -> (
	leaves: Features,
	err: Cluster_Error,
) {
	leaves = make(Features, allocator)
	skip := int(page.offset)
	if err = clusters_append_leaves(self, Cluster_Id(cluster_id), int(page.limit), &skip, &leaves); err != nil {
		features_destroy(&leaves)
		return nil, err
	}
	return leaves, nil
}

// The zoom at which cluster `cluster_id` splits into more than one
// point or cluster.
clusters_expansion_zoom :: proc(self: ^Clusters, cluster_id: u32) -> (zoom: u8, err: Cluster_Error) {
	id := Cluster_Id(cluster_id)
	for {
		children := clusters_child_nodes(self, id) or_return
		defer delete(children)
		zoom_ := cluster_id_child_zoom(id)
		if len(children) == 1 && zoom_ <= int(self.options.max_zoom) {
			if child, ok := children[0].kind.(Kind_Cluster); ok {
				id = child.id
				continue
			}
		}
		// At most CLUSTER_MAX_ZOOM + 1.
		return u8(zoom_), nil
	}
}

// The nodes whose parent is cluster `id`, never empty without an `err`. The
// list is memory from `allocator`; the nodes are borrowed: valid while the
// clusters live.
@(private = "file")
clusters_child_nodes :: proc(
	self: ^Clusters,
	id: Cluster_Id,
	allocator := context.allocator,
) -> (
	children: [dynamic]^Node,
	err: Cluster_Error,
) {
	zoom := cluster_id_child_zoom(id)
	if zoom == 0 || zoom >= len(self.levels) {
		return nil, Cluster_Error_No_Such_Cluster{}
	}
	level := &self.levels[zoom]
	if cluster_id_origin(id) >= len(level.nodes) {
		return nil, Cluster_Error_No_Such_Cluster{}
	}
	origin := &level.nodes[cluster_id_origin(id)]
	r := self.options.radius / (f64(self.options.extent) * support.powi(f64(2.0), i32(zoom) - 1))
	within := level_within(level, origin.pos, r, allocator)
	defer delete(within, allocator)
	children = make([dynamic]^Node, allocator)
	for i in within {
		node := &level.nodes[i]
		if parent, ok := node.parent.?; ok && parent == id {
			append(&children, node)
		}
	}
	if len(children) == 0 {
		delete(children)
		return nil, Cluster_Error_No_Such_Cluster{}
	}
	return children, nil
}

// Appends the points of cluster `id` to `leaves` until it holds
// `limit`, skipping the first `skip` of them. The features come from the
// allocator of `leaves`.
@(private = "file")
clusters_append_leaves :: proc(
	self: ^Clusters,
	id: Cluster_Id,
	limit: int,
	skip: ^int,
	leaves: ^Features,
) -> Cluster_Error {
	children := clusters_child_nodes(self, id, leaves.allocator) or_return
	defer delete(children)
	for child in children {
		if len(leaves) >= limit {
			break
		}
		switch kind in child.kind {
		case Kind_Cluster:
			if skip^ >= int(kind.num_points) {
				skip^ -= int(kind.num_points)
			} else {
				clusters_append_leaves(self, kind.id, limit, skip, leaves) or_return
			}
		case u32:
			if skip^ > 0 {
				skip^ -= 1
			} else {
				append(leaves, clusters_geojson(self, child, leaves.allocator))
			}
		}
	}
	return nil
}

// The feature id of cluster `id`.
@(private = "file", require_results)
clusters_feature_id :: proc(self: ^Clusters, id: Cluster_Id) -> mln_style.Identifier {
	points := u64(len(self.features)) if self.options.generate_id else 0
	return u64(id) + points
}

// A node as a tile's feature at `point`. Returns memory from `allocator`; free
// it with `mln_style.feature_destroy`.
@(private = "file", require_results)
clusters_tile_feature :: proc(
	self: ^Clusters,
	node: ^Node,
	point: geo_types.Point(i16),
	allocator := context.allocator,
) -> mln_style.Feature(i16, ^mln_style.Shared_Property_Map) {
	feature := mln_style.Feature(i16, ^mln_style.Shared_Property_Map) {
		geometry  = geo_types.Geometry(i16)(point),
		destroy_p = mln_style.shared_property_map_release,
	}
	switch kind in node.kind {
	case u32:
		source := &self.features[kind]
		feature.properties = support.arc_clone(source.properties)
		feature.id = mln_style.identifier_clone(&source.id, allocator)
	case Kind_Cluster:
		properties := cluster_properties(kind.id, kind.num_points, node_aggregated(node), allocator)
		feature.properties = mln_style.shared_property_map_create(properties, allocator)
		feature.id = clusters_feature_id(self, kind.id)
	}
	return feature
}

// The lng/lat of a place in the world square.
@(private = "file", require_results)
clusters_lng_lat :: proc(self: ^Clusters, pos: [2]f64) -> [2]f64 {
	coords := [1]mln_style.Crs_Lat_Lng{mln_style.CRS_LAT_LNG_INVALID}
	mln_style.world_mapping_lat_lngs_from_world(&self.world, {pos}, coords[:])
	return {coords[0].longitude, coords[0].latitude}
}

// A node as a GeoJSON feature: a point's input feature, or a cluster's
// center, in lng/lat, and properties. Returns memory from `allocator`; free it
// with `mln_style.feature_destroy`.
@(private = "file", require_results)
clusters_geojson :: proc(
	self: ^Clusters,
	node: ^Node,
	allocator := context.allocator,
) -> mln_style.Feature(f64, mln_style.Property_Map) {
	feature := mln_style.Feature(f64, mln_style.Property_Map) {
		destroy_p = property_map_destroy,
	}
	switch kind in node.kind {
	case u32:
		f := &self.features[kind]
		if geometry, ok := &f.geometry.?; ok {
			feature.geometry = geo_types.geometry_clone(geometry, allocator)
		}
		feature.properties = property_map_clone(&f.properties.property_map, allocator)
		feature.id = mln_style.identifier_clone(&f.id, allocator)
	case Kind_Cluster:
		center := geo_types.Point(f64){clusters_lng_lat(self, node.pos)}
		feature.geometry = geo_types.Geometry(f64)(center)
		feature.properties = cluster_properties(kind.id, kind.num_points, node_aggregated(node), allocator)
		feature.id = clusters_feature_id(self, kind.id)
	}
	return feature
}

// Clusters the nodes of the zoom above `zoom`, setting their parents.
// `aggregate` may be nil. Returns memory from `allocator`; free it with
// `level_destroy`.
@(private = "file", require_results)
cluster :: proc(
	above: ^Level,
	zoom: u8,
	r: f64,
	min_points: int,
	aggregate: ^Aggregate,
	allocator := context.allocator,
) -> Level {
	taken := make([]bool, len(above.nodes), allocator)
	defer delete(taken, allocator)
	nodes := make([dynamic]Node, allocator)
	for i in 0 ..< len(above.nodes) {
		if taken[i] {
			continue
		}
		taken[i] = true
		origin := &above.nodes[i]
		found := level_within(above, origin.pos, r, allocator)
		defer delete(found, allocator)
		free_count := 0
		num_points := node_num_points(origin)
		for n in found {
			if taken[n] {
				continue
			}
			found[free_count] = n
			free_count += 1
			num_points += node_num_points(&above.nodes[n])
		}
		neighbors := found[:free_count]

		if len(neighbors) == 0 || int(num_points) < min_points {
			// Nothing to merge, or too few points: they stay as they are.
			alone := node_clone(origin)
			alone.parent = nil
			append(&nodes, alone)
			for n in neighbors {
				taken[n] = true
				alone = node_clone(&above.nodes[n])
				alone.parent = nil
				append(&nodes, alone)
			}
			continue
		}

		id := cluster_id_make(i, zoom)
		weighted := origin.pos * f64(node_num_points(origin))
		properties: mln_style.Property_Map
		if aggregate != nil {
			if origin.properties != nil {
				properties = property_map_clone(&origin.properties.property_map, allocator)
			} else {
				properties = mln_style.value_object_make(allocator)
			}
		}
		origin.parent = id
		for n in neighbors {
			taken[n] = true
			node := &above.nodes[n]
			node.parent = id
			weighted += node.pos * f64(node_num_points(node))
			if aggregate != nil && node.properties != nil {
				aggregate_reduce(aggregate, &properties, &node.properties.property_map)
			}
		}
		node := Node {
			pos = weighted / f64(num_points),
			kind = Kind_Cluster{id = id, num_points = num_points},
		}
		if aggregate != nil {
			node.properties = mln_style.shared_property_map_create(properties, allocator)
		}
		append(&nodes, node)
	}
	return level_make(nodes, allocator)
}

// A cluster's properties: `cluster`, `cluster_id`, `point_count` and
// `point_count_abbreviated`, and those it aggregated, which it copies;
// `aggregated` may be nil. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
cluster_properties :: proc(
	id: Cluster_Id,
	num_points: u32,
	aggregated: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> mln_style.Property_Map {
	properties := mln_style.value_object_make(allocator)
	insert :: proc(properties: ^mln_style.Property_Map, key: string, value: mln_style.Feature_Value) {
		mln_style.sorted_map_insert(properties, strings.clone(key, properties.allocator), value)
	}
	insert(&properties, "cluster", true)
	insert(&properties, "cluster_id", u64(id))
	insert(&properties, "point_count", u64(num_points))
	insert(&properties, "point_count_abbreviated", abbreviate(num_points, allocator))
	if aggregated != nil {
		it := mln_style.sorted_map_iter(aggregated)
		for key, value in mln_style.sorted_map_iter_next(&it) {
			if !mln_style.sorted_map_contains_key(&properties, key) {
				insert(&properties, key, mln_style.feature_value_clone(value, allocator))
			}
		}
	}
	return properties
}

// `count` for a label, `point_count_abbreviated`: the number below 1,000, then
// text such as "1.2k" and, from 10,000 on, "12k". Returns memory from
// `allocator`; free it with `mln_style.feature_value_destroy`.
@(private, require_results)
abbreviate :: proc(count: u32, allocator := context.allocator) -> mln_style.Feature_Value {
	thousands := f64(count) / 1000.0
	if count < 1000 {
		return u64(count)
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	if count >= 10_000 {
		support.write_rust_display_f64(&b, math.round(thousands))
	} else {
		support.write_rust_display_f64(&b, math.round(thousands * 10.0) / 10.0)
	}
	strings.write_byte(&b, 'k')
	return strings.clone(strings.to_string(b), allocator)
}
