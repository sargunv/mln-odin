package mln_engine

// The layer contract: what a package implements to add a layer type that the
// renderer draws.
//
// A layer type has two halves, which `registry_builder_add_layer_type`
// registers together under the style half's name:
//
// - **The style half**, a marker type with a `mln_style.Style_Layer_Type_Type`
//   table: the type's name, its kind of source and its properties.
// - **The render half**, a struct with a `Layer_Type` table, one value per
//   style layer of the type, which names its style half (the table's
//   `style`).
//
// # What a layer type writes
//
// 1. What it draws from, the input marker of its `Layer_Type`: a geometry
//    source's tiles, whose features a layout (`Layout_Type`) lays out into a
//    bucket (`Bucket_Type`) per tile on a tile worker (`Features`); a raster or
//    image source's tiles, each tile's image (`Raster_Tiles`, `Raster_Tile`); a
//    raster-dem source's tiles, each tile's elevations (`Dem_Tiles`,
//    `Dem_Contents`); or nothing, for a layer without a source (`No_Tiles`).
//    The registration refuses an input of another kind of source than the style
//    half names.
// 2. Its tile values. `Layer_Type.tile` makes what the layer keeps of a frame
//    tile that has data for it, typically the meshes it draws the tile with.
//    The engine keeps the value with the tile until the tile shows the layer
//    something else, leaves the frame, or the layer's draws drop for a restyle
//    or a switch between Mercator and the globe; it then hands the next `tile`
//    of the tile the previous value, so that a layer carries over what it made
//    of contents that are still the tile's, such as a texture of its image.
// 3. Its draws. `Layer_Type.prepare` pushes the frame's draws of the layer's
//    meshes into `Draws`, with the values of their programs' blocks: the engine
//    writes, orders, uploads and draws them in the frame's passes, at the
//    layer's place in the layers' order and depth, so a layer never sees a
//    pass, a stencil or a uniform buffer. A layer may draw into targets of its
//    own first (`draws_target`), or ask for the backend's own commands
//    (`draws_lend`, `Layer_Type.lend`), and free what it makes with them once
//    the GPU is done with it (`After_Gpu`).
//
// `Layer_Type.evaluate` says whether and how the layer draws with its freshly
// evaluated values (`Evaluation`); `Layer_Type.update` brings up to date what
// the layer keeps for all its tiles in the frame's update.
//
// # Terrain
//
// A type says how its layers meet terrain (`Layer_Type.TERRAIN`,
// `On_Terrain`). One that drapes draws flat into the textures of the terrain's
// tiles rather than onto the frame: the engine prepares the layer again for
// each drape it draws, with the drape's frame (`Layer_Frame`) and the tiles
// that overlap the drape, which draw the same tile values as the map's frame,
// so a tile's value holds nothing of the frame or the world copy it is first
// drawn in. The engine draws a drape again only when what it shows changed. One
// that stands on terrain draws the terrain variant of its programs, whose
// points read the ground's height, and one that hides behind the ground reads
// its depth (draw_ground.odin).
//
// # Shared targets
//
// The experimental style members in `mln_style`'s targets.odin declare shared
// targets and choose each layer's destination. A layer reads a target in its
// `prepare` for the map's frame (`render_layer_prepare_cx_read_target`). The
// engine draws each target's pass before the frame's, after the passes of the
// targets its layers read, and refuses the routes that don't fit, whose layers
// draw on the map.
//
// # Queries
//
// A rendered-feature query finds a tile's features near its geometry in the
// tile's feature index, padded by the layer's `query_radius`, and keeps those
// the layer `hit`s. A layer that draws other than its tiles' features, such as
// one without a source, answers from the last frame (`Layer_Type.hit_frame`,
// `Frame_Query`): its hits come with the tiled layers', in the layers' order,
// and the query's filter places them, for `within`, in a tile that holds their
// geometry.
//
// # Buckets
//
// A bucket keeps its vertices and indexes in `Geometry_List`s and its
// data-driven paint values in binders (layer_paint_property_binder.odin; a
// type's are declared with derive_gen's `derive(PaintPropertyBinders(..))`
// marker), which it names in its `Bucket_Type.upload`: the engine moves them
// into the context's stores, where a layer's tile value reads them
// (`bucket_vertices`, `bucket_indexes`, `paint_vertices`), and rewrites the
// binders' values where feature state changes.
//
// The layer and every hook but the layout's run on the renderer's thread; the
// layout and the bucket cross threads, and a bucket crosses to a tile worker
// with memory of its own through the worker codec, which writes and reads it
// through its table: `// derive(Wire)` writes its fields in order.
