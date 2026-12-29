package mln_third_party_read_fonts

// Limits applied when interpreting font data.
//
// Font files can describe structures that recurse, refer to themselves, or are
// simply enormous. Nothing here comes from the OpenType specification: these
// are the bounds this package places on how much work one operation will do
// before giving up, so that a malformed or hostile font cannot turn a parse
// into a hang.

// Maximum depth for structures that nest.
//
// Applies to composite glyph trees, nested variation data, layout lookup
// nesting, and colour graph traversal.
//
// Matches HarfBuzz's [`HB_MAX_NESTING_LEVEL`].
//
// [`HB_MAX_NESTING_LEVEL`]: https://github.com/harfbuzz/harfbuzz/blob/724ef405f3a0a0b2792c7a575d1f3341b41ca950/src/hb-limits.hh#L53
MAX_RECURSION_DEPTH :: int(64)

// Maximum number of points in a single assembled outline.
//
// A composite glyph accumulates the points of every component in its tree, so
// unlike the point count of one simple glyph this is not bounded by the
// format. A contour end point is a `u16`, so the last point an outline can
// name is `max(u16)`, and it holds one more than that.
MAX_OUTLINE_POINTS :: int(max(u16)) + 1

// Maximum number of references followed while assembling one composite
// glyph, whether a `glyf` component tree or a `VARC` graph.
//
// Bounds the total work for a graph that fans out at every level, which the
// depth limit alone does not.
MAX_COMPOSITE_EDGES :: int(2048)
