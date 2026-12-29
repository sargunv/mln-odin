package mln_engine

// Tiles' ids and data: unwrapped and overscaled tile ids around
// `mln_style.Canonical_Tile_ID`, and tile ranges (tile_tile_id.odin,
// tile_tile_range.odin); the layers and features of vector tiles, and the
// geometry procs that work on them; and DEM data (tile_dem_data.odin).
//
// - `Tile_Tile_Data`: a tile's data, which is an MVT tile read lazily with
//   fast_mvt, an MLT tile decoded with mlt_core, or features already in tile
//   coordinates (GeoJSON and custom geometry sources). Its layers
//   (`Tile_Layer`) and features (`Tile_Data_Feature`) are views that borrow
//   it.
// - tile_geometry_tile_data.odin: hole limits, polygon fixup on i_overlay,
//   feature conversion and corner rounding. The feature interface that the
//   tiles implement, ring classification and coordinate conversion are in
//   `mln_style` (feature.odin and its files).
