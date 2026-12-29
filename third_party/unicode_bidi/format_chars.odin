package mln_third_party_unicode_bidi

// Directional Formatting Characters
//
// <http://www.unicode.org/reports/tr9/#Directional_Formatting_Characters>

// == Explicit Isolates ==
// LEFT‑TO‑RIGHT ISOLATE
@(private)
LRI :: '\u2066'
// RIGHT‑TO‑LEFT ISOLATE
@(private)
RLI :: '\u2067'
// FIRST STRONG ISOLATE
@(private)
FSI :: '\u2068'
// POP DIRECTIONAL ISOLATE
@(private)
PDI :: '\u2069'

// == Explicit Embeddings and Overrides ==
// LEFT-TO-RIGHT EMBEDDING
@(private)
LRE :: '\u202A'
// RIGHT-TO-LEFT EMBEDDING
@(private)
RLE :: '\u202B'
// POP DIRECTIONAL FORMATTING
@(private)
PDF :: '\u202C'
// LEFT-TO-RIGHT OVERRIDE
@(private)
LRO :: '\u202D'
// RIGHT-TO-LEFT OVERRIDE
@(private)
RLO :: '\u202E'
