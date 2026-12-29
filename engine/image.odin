package mln_engine

// Images: the codecs (`decode_image` for PNG, JPEG and WebP, and
// `encode_png`), which fail with an error that carries a message.
//
// `decode_source` (image_decoder.odin) is how the map's code decodes images:
// with `decode_image`, or later with a platform's own decoder.
//
// The style's images, as the renderer's layouts request them, are in
// image_image_store.odin, and the sprite parser in image_sprite.odin.
