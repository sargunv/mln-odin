package mln_engine

import mln_style "mln:style"
import "mln:support"

// Free it with `bucket_parameters_destroy`.
@(private)
Bucket_Parameters :: struct {
	tile_id:                 Overscaled_Tile_ID,
	mode:                    Map_Mode,
	pixel_ratio:             f32,
	// The style's global state, used by "global-state" expressions.
	global_state:            ^mln_style.Shared_Global_State_Map, // Strong. May be nil.
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	// The mapping of the map's world square, which the tile divides and
	// `within` and `distance` take its features to lng/lat through.
	world:                   mln_style.World_Mapping, // Owned.
}

@(private)
bucket_parameters_destroy :: proc(self: ^Bucket_Parameters) {
	support.arc_release(self.global_state)
	mln_style.world_mapping_destroy(&self.world)
	self^ = {}
}
