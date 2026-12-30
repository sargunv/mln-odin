package mln_engine

@(require) import "base:runtime" // feature: !mlt
@(require) import "core:sync" // feature: !mlt
@(require) import mln_style "mln:style" // feature: !mlt
@(require) import "mln:support" // feature: !mlt
@(require) import mln_wire "mln:wire" // feature: !mlt

// MapLibre Tiles in a build without the `mlt` feature, which leaves out
// mlt_core. The types keep their names and the tile keeps its bytes, so code
// that makes or forwards MLT data builds either way; a tile reads as one
// without layers, and the first one logs that this build can't decode it.
//
// tile_mlt.odin declares the same names under `when FEATURE_MLT`.

when !FEATURE_MLT {
	// MapLibre Tile data, counted. Without the `mlt` feature it has no layers.
	// Lives only behind its refcount. Crosses threads.
	Mlt_Tile :: struct {
		using arc:  support.Arc,
		bytes:      ^mln_wire.Shared_Bytes, // Strong.
		promote_id: ^mln_style.Shared_Promote_Id, // Strong. May be nil.
	}

	// Releases the bytes and the promoted id, in that order.
	@(private = "file")
	mlt_tile_destroy :: proc(self: ^Mlt_Tile) {
		support.arc_release(self.bytes)
		support.arc_release(self.promote_id)
	}

	// Tile data that decodes `bytes_`. Takes ownership of the reference `bytes_`.
	// Returns memory from `allocator`; free it with `support.arc_release`.
	@(require_results)
	mlt_tile_create :: proc(bytes_: ^mln_wire.Shared_Bytes, allocator := context.allocator) -> ^Mlt_Tile {
		return mlt_tile_with_promote_id(bytes_, nil, allocator)
	}

	// Tile data whose features take their ids from the properties that
	// `promote_id` names, or, for nil, keep the tile's own. Takes ownership of
	// the references `bytes_` and `promote_id`. Returns memory from
	// `allocator`; free it with `support.arc_release`.
	@(require_results)
	mlt_tile_with_promote_id :: proc(
		bytes_: ^mln_wire.Shared_Bytes,
		promote_id: ^mln_style.Shared_Promote_Id,
		allocator := context.allocator,
	) -> ^Mlt_Tile {
		return support.arc_create(Mlt_Tile{bytes = bytes_, promote_id = promote_id}, mlt_tile_destroy, allocator)
	}

	// Logs once, on the first layer asked for, that this build has none.
	@(private = "file")
	unsupported_logged: sync.Once

	@(private, require_results)
	mlt_tile_has_layer :: proc(self: ^Mlt_Tile, name: string) -> bool {
		sync.once_do(&unsupported_logged, proc() {
			support.log_event(.Warn, LOG_TARGET_PARSE_TILE, "MLT tiles draw nothing: built without the mlt feature")
		})
		return false
	}

	@(private)
	mlt_tile_layer :: proc(self: ^Mlt_Tile, name: string) -> (layer: ^Mlt_Layer, ok: bool) {
		_ = mlt_tile_has_layer(self, name)
		return {}, false
	}

	// A layer of an `Mlt_Tile`. Without the `mlt` feature there are none:
	// nothing makes this empty struct, and its procs, which nothing calls,
	// return the zero value.
	Mlt_Layer :: struct {}

	@(private, require_results)
	mlt_layer_name :: proc(self: ^Mlt_Layer) -> string {
		return ""
	}

	@(private, require_results)
	mlt_layer_extent :: proc(self: ^Mlt_Layer) -> u32 {
		return 0
	}

	@(private, require_results)
	mlt_layer_len :: proc(self: ^Mlt_Layer) -> int {
		return 0
	}

	@(private, require_results)
	mlt_layer_height_mode :: proc(self: ^Mlt_Layer) -> Maybe(mln_style.Height_Mode) {
		return nil
	}

	@(private)
	mlt_layer_feature :: proc(self: ^Mlt_Layer, index: int) -> (feature: Mlt_Feature, err: Tile_Error) {
		return {}, nil
	}

	@(private, require_results)
	mlt_layer_group_features :: proc(
		self: ^Mlt_Layer,
		keys: []string,
		allocator := context.allocator,
	) -> (
		groups: Feature_Groups,
		ok: bool,
	) {
		return {}, false
	}

	// A feature of an `Mlt_Layer`. Without the `mlt` feature there are none.
	Mlt_Feature :: struct {}

	@(private, require_results)
	mlt_feature_feature_type :: proc(self: ^Mlt_Feature) -> mln_style.Feature_Type {
		return .Unknown
	}

	@(private, require_results)
	mlt_feature_id :: proc(self: ^Mlt_Feature) -> mln_style.Identifier {
		return mln_style.Identifier_Null{}
	}

	@(private)
	mlt_feature_value_ref :: proc(self: ^Mlt_Feature, key: string) -> (value: mln_style.Value_Ref, ok: bool) {
		return
	}

	@(private, require_results)
	mlt_feature_properties :: proc(self: ^Mlt_Feature, allocator := context.allocator) -> mln_style.Property_Map {
		return {}
	}

	@(private)
	mlt_feature_geometry :: proc(
		self: ^Mlt_Feature,
		allocator := context.allocator,
	) -> (
		geometry: mln_style.Tile_Feature_Geometry_Collection,
		err: Tile_Error,
	) {
		return {}, nil
	}
}
