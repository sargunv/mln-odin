package mln_style

// Features and what expressions read of them.
//
// - `Feature_Value`, `Identifier` and `Feature`, whose geometry is
//   `geo_types`', and `feature_geojson.odin`, which converts the `geojson`
//   package's features to these. Deliberately not `serde_json.Value`:
//   `Feature_Value` keeps the `u64`/`i64`/`f64` distinction that the
//   expression and conversion code relies on.
// - The `Geometry_Tile_Feature` interface that expressions read, a
//   feature's geometry in tile coordinates, its state, the tile it's in,
//   and the conversions of its geometry to and from longitude/latitude.

// A feature's state, as `feature-state` expressions read it.
Feature_State :: Value_Object
