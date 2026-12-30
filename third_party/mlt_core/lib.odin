// Package mlt_core reads and writes MapLibre Tiles (MLT), after the mlt-core
// crate 0.29.0 (MIT OR Apache-2.0). It reads and writes the v1 format. The v2
// format is unstable: `FEATURE_UNSTABLE_V2` adds a reader for its layers, and
// without it they are kept as unknown ones.
//
// A tile is a sequence of layers, each a `(size, tag, data)` tuple: `size` is
// a varint counting the tag and the data, `tag` identifies the block type
// (`0x01` is a v1 feature table and `0x02` a v2 one; any other is kept as an
// `Unknown` layer) and `data` is the block itself.
//
// Read a tile with `parser_parse_layers`, which borrows the tile's bytes
// into raw `Layer`s; `layer_decode_all` (or `layer01_decode_all`) decodes
// every column of one into a `Parsed_Layer01`, charging a `Decoder`'s memory
// budget for every allocation.
//
// Write one from a `Tile_Layer`, whole rows (`tile_layer_encode`), or from a
// `Layer_Writer`, one feature at a time (`layer_writer_encode`). Both choose the
// shortest encodings that their `Encoder_Config` allows.
//
// The files `integer_encoding_*`, `hilbert_2d_*`, `union_find_*` and `zigzag_*`
// hold what this package needs of the crates integer-encoding 4.1.0 (MIT),
// hilbert_2d 1.1.0 (MIT OR Apache-2.0), union-find 0.4.4 (MIT OR Apache-2.0) and
// zigzag 0.1.0 (MIT).
package mln_third_party_mlt_core

// Read v2 layers (tag 0x02), whose format may still change. Without it the
// members that only a v2 layer has are in the types, and no tile yields them.
FEATURE_UNSTABLE_V2 :: #config(MLN_ENGINE_MLT_V2, false)
