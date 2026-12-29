# skrifa goldens: glyf-engine-04 (the geometric TrueType instructions and the TrueType hinter)

What skrifa 0.50.0 (with read-fonts 0.47.0 and overflow checks off, as in
mln-rs's release builds) computes in `src/outline/glyf/hint/engine/graphics.rs`,
`src/outline/glyf/hint/engine/outline.rs` and `src/scaler/truetype.rs`. The
tests compare exactly. The lines of `engine.txt` that are not `MIRP`'s are
skrifa 0.49.0's (with read-fonts 0.46.0).

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `engine.txt` | Single instructions over 160 synthesized machine states. A `state` line gives everything an instruction reads; each line after it runs one instruction on a copy of that state. After the 160 come states made for one instruction: `SCANCTRL`'s conditions, `IUP` in backward compatibility mode, `MIAP` and `MIRP` around the control value cut-in. | `instructions_match_skrifa` in `../../outline_glyf_hint_engine_outline_test.odin` |
| `fonts/synth-programs.ttf` | A font whose `prep` leaves state that its glyph programs read: twilight points that moved and were touched, storage, CVT entries, a function and an instruction of its own. Written by the oracle's `make-synth-programs.py`. | |
| `draws.txt` | `TrueTypeHinter` over 22 fonts and eight sizes and options: what it holds after `reconfigure`, then what it draws of each sampled glyph. | `hinter_draws_the_corpus_as_skrifa` in `../../scaler_truetype_2_test.odin` |

### `engine.txt`

Lists are joined with `;`, `-` is an empty list, points are `x,y` in raw bits.

`state`: the projection, dual projection and freedom vectors; bits (backward
compatibility, IUP done in x, in y, pedantic, composite, auto flip, native
ClearType, rotated, stretched, scan control); the initial program; the zone
pointers; the reference points; the round state (mode, threshold, phase,
period); the control value cut-in, the minimum distance, the single width cut-in
and the single width; the scale, the size, the instruct control and the target
(0 mono, 1 smooth, 2 smooth with linear metrics); the CVT; the glyph zone's
unscaled, original and scaled points, flags and contours; the twilight zone's
original and scaled points and flags. One state in eight has coordinates of any
size, so the arithmetic wraps.

`<op> <opcode> <loop counter> <stack> = <result> st=<stack left>`, then the
fields the instruction changed: `v` vectors, `a` their axes and dot product, `z`
zone pointers, `rp` reference points, `l` loop counter, `b` backward
compatibility and IUP bits, `r` round state, `d` retained state, `p`/`o`/`f` the
glyph zone's points, originals and flags, `tp`/`to`/`tf` the twilight zone's. A
failing instruction's result is the error's Display text with `_` for spaces.

### `draws.txt`

`font`: `prefer_interpreter` and what `hint_tables` reads. `config`: the size
(`f32`s are IEEE bits), the target, bits (classic ClearType, symmetric
rendering, linear metrics, pedantic), the result, then the hinter's state.
`<glyph> <bytes needed> <drawn>` draws into scratch memory, and
`<glyph> in <bytes> <drawn>` into the caller's. `<drawn>` is the advance, the
bearing, the overlap flag, the dropout control, then the length and FNV-1a 64
of the path's text; or the `ScaleError`'s Display text in brackets.

The fonts are files of this tree, damaged copies of some of them, and three
macOS fonts, whose lines the test skips when the font is missing or its SHA-256
is not the recorded one. A macOS font has only the line
`font <name> sha256:<digest>`: the SHA-256 of its lines, each ended by a line
feed. They are listed in the test and in the oracle's
`src/main.rs`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
