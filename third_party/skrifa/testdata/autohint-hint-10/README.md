# Goldens of the automatic hinter's hinting pass

What skrifa 0.49.0 (with read-fonts 0.46.0, as mln-rs's `Cargo.lock` builds
them), built with overflow checks off as in mln-rs's release builds, computes
in `src/outline/autohint/hint/` and `src/outline/autohint/instance.rs`. The
tests of `../../outline_autohint_hint_corpus_test.odin` read each row's
input, make the same call and compare the rest of the row exactly.

## Files

| File | What it holds |
| --- | --- |
| `draws.tsv` | `Instance::draw` over `LocatedState::of_outlines`: per font, instance (`default` or `wght=700`), hinting target, ppem (or `unscaled`), path style (`ft`, `hb`) and glyph, the advance, the overlap flag and the path, or the `DrawError`'s Display text. The fonts are mln-rs's own fixtures, the fonts skrifa's autohinter tests read, and a `CFF`, a `CFF2`, a Type 1 and a `VARC` font. |
| `plans.tsv` | `hint_outline_with_recorder` over the same fonts, as `HintPlan::new` calls it: the hinted metrics (x scale, then left original, left, right original and right positions), each axis (dimension, major direction, then its edges), the recorded actions and the hinted points. |
| `stems.tsv` | `stem_width` for the widths its header lists, and `hint_normal_stem_cjk` for pairs of edges, over scale flags, standard widths and edge flags. |
| `passes.tsv` | `hint_edges` over made-up edges, and `align_edge_points`, `align_strong_points` and `align_weak_points` over made-up outlines, which reach the branches no font of the corpus does. |

A header line names each file's columns. Advances and path coordinates are in
64ths of a pixel, as integers; a value that is not a multiple of 1/64 would be
`0x` and its IEEE bits. An edge of `plans.tsv` is its font unit position,
original position, position, flags, direction, blue width
(`scaled/fitted`), blue provenance (`index/is_shoot`), link, serif, scale and
first and last segment; `-` is `None`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
