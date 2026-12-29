package mln_engine

// Tile workers in another instance, through bytes.
//
// The browser build runs one wasm instance per page or Web Worker, each
// with its own memory, so a tile on the map's instance reaches a worker on
// another instance only through bytes. A tile's job (`Job_Run`, worker_job.odin)
// and its reply cross as frames (worker_worker_codec_envelope.odin): a fixed
// header with the job's id, then the body, encoded with `mln_wire`. Three things
// make that work:
//
// - Large byte arrays (encoded tiles, decoded images and DEMs, vertex and
//   index arrays) travel beside a frame's bytes as payloads (`Encoded`,
//   `mln_wire.Payload`), both ways, which a host transfers to the other
//   instance rather than copies. (In the browser a raster tile's decoded
//   image travels as the `ImageBitmap` the browser decoded it into, which
//   the map side uploads as it is; there is none on macOS.)
// - What many jobs share crosses once per instance, then by key
//   (`mln_wire.Kind_Type`): source styles, layers, their evaluated
//   properties and their expressions, and sets of images. A
//   layout refers back to them (its buckets' binders hold the layers'
//   expressions, its render data the properties). Expressions cross as
//   their parsed node trees (style's wire.odin), and tile data as
//   what it is made from (`Tile_Tile_Data`); an instance keeps the tile
//   data of its jobs in a cache of its own, so a later job can name it.
// - Values behind a vtable cross as the types they can be
//   (worker_worker_codec_fields.odin): layers' style data and evaluated
//   properties, and compound expressions, as their layer type's or function's
//   name, which the reading side resolves against its own `Registry`; buckets as
//   their bucket type's.
//
// The payloads, the tables of shared values and the registry reach the
// values that need them through the context that each frame is written or
// read in (`mln_wire.Context`).
//
// Glyphs and images stay on the map side: a job gets where they are in the
// map's atlas (`Resolved`), never their pixels.
//
// `Map_Codec` (worker_worker_codec_map_side.odin) is the map side of one worker
// instance and `Worker_Codec` (worker_worker_codec_worker_side.odin) that
// instance's side. `Tile_Worker_Host` (worker_worker_codec_host.odin) runs an
// instance's jobs behind its `Worker_Codec`, and `Remote_Workers`
// (worker_worker_codec_transport.odin) is the map side of the instances, as
// `Tile_Workers`.
