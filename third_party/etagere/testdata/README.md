# etagere goldens

What etagere 0.3.0 (with euclid 0.22.14), the versions mln-rs's `Cargo.lock`
pins, returns for scripts of `AtlasAllocator` calls, built as mln-rs builds it
(no `checks` feature) with release arithmetic. `allocator_test.odin`
(`port__allocator__scripts_match_etagere`) replays every script with this
package and compares every result exactly.

`scripts.tsv` has tab-separated fields; lines starting with `#` are comments.
A script starts with a `script` line that makes the atlas, and the `alloc`
and `free` lines after it run on that atlas in order:

| Line | Call | Fields |
| --- | --- | --- |
| `script <name> new <w> <h> <result>` | `AtlasAllocator::new(size2(w, h))` | `ok`, or `panic:` and the panic message; a script whose atlas panics has no other line |
| `script <name> options <w> <h> <align w> <align h> <vertical> <num_columns> <result>` | `AtlasAllocator::with_options`, `vertical` 0 or 1 | as above |
| `alloc <w> <h> <result> <allocated_space>` | `allocate(size2(w, h))` | `none`, `<id>,<min x>,<min y>,<max x>,<max y>` (the id as `AllocId::serialize` gives it), or `panic:` and the message |
| `free <id> <result> <allocated_space>` | `deallocate` of that id | `ok`, or `panic:` and the message |

`<allocated_space>` is `allocated_space()` after the call. Messages escape `\`
as `\\`, a newline as `\n` and a tab as `\t`. Where etagere panics, the Odin code
returns an `Error` carrying the same message, except for `allocate` on an atlas
whose options left it no shelf (a negative `num_columns`), where etagere
panics on an index out of bounds and the Odin code returns no allocation.

| Scripts named | What they hold |
| --- | --- |
| `edge/new/*`, `edge/options/*` | Atlas sizes and options at and past every limit and panic of the constructor (sides of 0, negative, `i32::MIN`, 65535 and 65536, areas past `i32::MAX`, zero and negative alignments and column counts, columns narrower than the alignment), each followed by a few allocations when it succeeds. |
| `edge/tall-shelves/*` | Two-column atlases 65000 high (and their vertical mirror) whose shelves are taller than 43690, where the bad-fit threshold `height + height / 2` saturates at `u16::MAX` rather than wrapping. |
| `edge/sizes`, `edge/ids` | Empty, negative, huge and exactly-fitting sizes; ids out of range, freed twice or of another generation. |
| `doc/example` | The crate-level doc example of `lib.rs`. |
| `dummy` | The 1x1 dummy page of mln-rs's dynamic texture atlas. |
| `sprite/<side>/<path>` | The icons of every sprite sheet index in mln-rs (any `*.json` whose path names a sprite, a puck or particles, outside `target/` and hidden directories, including the fetched style-spec render-test sprites), padded by 4 pixels as mln-rs's `padded_size` pads them, in file order on a 512 and a 1024 page; then every other one freed and placed again, then all freed. |
| `random/*` | xorshift64 workloads of allocations (sizes 1 to 512, a third square) and deallocations over atlases from 64x64 to 32768x32768, the narrow 65535x64 and 64x65535, and option sets (alignment, vertical shelves, columns), with about 1% empty or oversized sizes and 1% stale or random ids; then everything freed and the whole atlas allocated. |
| `fill/*` | Three rounds each of filling an atlas until 24 allocations in a row fail, freeing everything in random order and allocating the whole atlas. |
| `fragment/*` | Patterns that split and merge items and shelves: a grid with every other cell freed, full-width shelves freed from the middle out, items of mixed widths, bad fits, and the generations of items reused over and over. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. The
sprite scripts include the style-spec render-test sprites
(`tools/render-test/testdata/style-spec/`, git-ignored) only when they are
present.

The files need making again when mln-rs moves to another etagere version.
