package mln_third_party_pmtiles

// Identifies stored content that may be reused: a tile's XXH3-128 hash.
//
// The stream writer stores tiles with identical content once. It keeps one
// hash per distinct tile and does not compare the bytes: a collision is
// negligibly unlikely even for billions of tiles.
Content_Hash_Key :: u128
