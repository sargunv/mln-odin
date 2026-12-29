package mln_engine

// Text shaping and glyphs.
//
// Font faces shape with HarfRust and draw their glyphs from skrifa's
// hinted outlines (text_shaper.odin). Arabic text drawn with glyph PBFs takes
// presentation forms instead (text_arabic.odin).
//
// Glyph requests (text_glyph_store.odin), the font-face engine
// (text_font_face_engine.odin) and the device's fonts
// (text_system_fonts.odin, with the `system-fonts` feature) are the engine's
// own.
