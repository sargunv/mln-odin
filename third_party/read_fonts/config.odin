package mln_third_party_read_fonts

// Loads Type 1 fonts, ordinary and CID-keyed ones.
// `-define:MLN_READ_FONTS_TYPE1=true` turns it on, and a test build does too. Off,
// `type1_font_make` and `font_make` reject them.
FEATURE_TYPE1 :: #config(MLN_READ_FONTS_TYPE1, ODIN_TEST)
