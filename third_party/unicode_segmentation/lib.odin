// Package unicode_segmentation splits text into its extended grapheme clusters,
// what a reader takes for characters, by the rules of Unicode Standard Annex #29
// (https://www.unicode.org/reports/tr29/) at Unicode 18, as the
// unicode-segmentation crate 1.14.0 (MIT or Apache-2.0) does. The crate's words,
// sentences and legacy clusters are left out.
//
//     it := graphemes("a\u0310e\u0301\r\n")
//     for cluster in graphemes_next(&it) {
//         // "a\u0310", "e\u0301", "\r\n"
//     }
package mln_third_party_unicode_segmentation
