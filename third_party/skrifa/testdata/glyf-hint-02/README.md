# skrifa goldens: glyf-hint-02 (the TrueType interpreter's machine state)

What skrifa 0.49.0's `src/outline/glyf/hint/` (with read-fonts 0.46.0 and
overflow checks off, as in mln-rs's release builds) computes, for the tests of
`../../outline_glyf_hint_test.odin`. Every input is written out, so the test
only parses a line and compares its result exactly.

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `math.txt` | `<op> <args> = <result>` for each proc of `math.rs`, over pairs of edge values and seeded random ones, and products halfway between two results; `round_state <mode> <threshold> <phase> <period> <distance>` for each `RoundMode` (its Rust index). | `math_matches_skrifa` |
| `state.txt` | `project` (projection, dual and freedom vectors, two points = `fdotp`, the three axes, the three projections); `iup` (axis, unscaled, original and scaled points, flags, contours = result, scaled points), also over damaged zones; `move_point`, `move_original`, `move_zp2_point` and `point_displacement` (projection and freedom vectors, backward compatibility and IUP bits, point index, distances, touch, opcode, the zone = result, the zone); `stack` (pedantic, capacity, operations = their results, the final values); `definitions` (capacity, operations = the entry's index or the error). | `state_matches_skrifa` |
| `instance.txt` | `HintInstance` after `reconfigure` ran `fpgm` and `prep`: for each font, location, size, target and ClearType mode, the result, the definitions, the CVT, the storage area, the twilight zone, the retained graphics state and what the instance derives from it. One instance per font is reconfigured throughout. | `instances_match_skrifa` |

Points are `x,y` in raw bits, lists are joined with `;`, `-` is an empty list,
and errors are read-fonts' Display text (with `_` for spaces in `state.txt`).
The fonts of `instance.txt` are listed in the test and in the oracle's `FONTS`;
two are damaged copies: `fpgm` of one fails, and `prep` of the other calls
functions with an empty stack. `cvar.ttf`, which the crate's `scaled_cvar_cvt`
reads as `CVAR`, is `../fonts/cvar.ttf`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
