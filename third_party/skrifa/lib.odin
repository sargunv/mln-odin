// Package skrifa scales and hints glyph outlines and reads advance widths. It
// has the code of the skrifa crate 0.50.0 (MIT or Apache-2.0) that a map's text
// needs.
//
// A read_fonts `Font` is a font at a location in its variation space. A
// `Scaler_Font` draws the font's glyph outlines at a size in pixels per em,
// hinted or not. read_fonts' model holds everything else about a font: its
// character map, names, variation axes and instances, and color and bitmap
// glyphs.
//
// `scaler_font_outline` returns a glyph's outline as a `Scaler_Outline`, which
// draws into any read_fonts `Path_Sink`. Drawing needs working memory. By
// default it uses short-lived scratch memory, and a caller drawing many glyphs
// can supply a reusable buffer instead. A scaler draws from the first outline
// table the font contains, in read_fonts' default glyph source order: `VARC`
// composites over `glyf`, `CFF2`, `CFF` or Type 1 charstrings. The scaler
// reports the tables it draws from.
//
// Hinting fits an outline to the pixel grid at the scaler's size.
// `Hint_Options` configures it:
//
// - Engine: run the font's own hints, either TrueType instructions or
//   PostScript hints; run the automatic hinter, which derives hints from the
//   outline; or pick based on the font, using its own hints where they are
//   worth running. A TrueType font that needs its instructions to draw correct
//   contours always runs them. The scaler reports the engine that runs.
// - Target: monochrome, grayscale, light grayscale, or horizontal or vertical
//   subpixel rendering. Each target hints to suit the way its pixels are drawn.
// - Linear metrics: hint only vertically, keeping the unhinted horizontal shape
//   and spacing.
// - ClearType compatibility: choose between the current ClearType behavior of
//   the TrueType interpreter, which follows the font's `gasp` table, and the
//   classic behavior, which grid fits every glyph.
// - Strictness: fail a draw when a glyph's instructions fail, instead of
//   keeping the outline as they left it.
//
// A scaler returns the advance of each glyph, scaled linearly to its size.
// Hinting can change a glyph's advance, so hinted glyph metrics come from
// drawing the outline.
package mln_third_party_skrifa
