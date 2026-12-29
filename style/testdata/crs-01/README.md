# Coordinate reference systems, as mln-rs maps them

`hashes.txt` is what `port__crs__mappings_convert_as_rust` (in
`crs_world_test.odin`) expects: the FNV-1a hash of what each kind of call
returns, by the bits of its numbers, for each mapping over seeded inputs. The
mappings are
Mercator (section 1) and thirteen registered projections; section 0 is the tile
grids, the angles and the validation of a `Crs`.

A Rust program writes it.
