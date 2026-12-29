# Goldens of the wavefront engine

`cases.tsv` holds what geo-straight-skeleton 0.1.1 computes for random
polygons that reach the rare branches of its `engine.rs`: surgeries widened to
their largest radius, chains and sectors that do not fit, unmatched rays,
separating passes paired by the middles of their gaps, inverted slivers, zipped
cycles, splits that find no piece, and propagations that end in
`EngineError::Runaway` and `EngineError::Unfinished` (`Numerical`). The format
is that of `../cases.tsv` (`../README.md`), and
`port__engine__rare_branch_cases_match_the_crate` in `lib_test.odin` compares
every case bit for bit.

The polygons are base shapes (rectilinear, regular, star, comb, strips, squares
with square holes) that are turned, squashed, moved and jittered by 1e-3 down to
1e-14. A copy of the crate with a mark in each branch tells which case reaches
which branch; the three shortest cases of each are kept. No case of 500 000
reaches two branches: a widened plan that changes nothing, and an event popped
before the current time.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

With `all` instead of `picked` it writes every case, for a longer comparison;
`input` and `touch` do so for the generators behind `../kept.tsv`. The files
need making again when mln-rs moves to another geo-straight-skeleton version.
