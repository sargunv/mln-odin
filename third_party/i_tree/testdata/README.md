# i_tree goldens

What i_tree 0.20.0, the version mln-rs's `Cargo.lock` pins (through
i_overlay), returns for scripts of calls on the collections mln-rs reaches,
built as mln-rs builds it (release, no debug assertions). `golden_test.odin`
replays every script with this package and compares every result exactly:
`port__key__list__matches_i_tree` (`key_list.txt`, `KeyExpList`),
`port__key__tree__matches_i_tree` (`key_tree.txt`, `KeyExpTree`) and
`port__seg__tree__matches_i_tree` (`seg_tree.txt`, `SegExpTree`).

Lines are tab-separated, integers in decimal; lines starting with `#` are
comments. A script starts with a `script` line that makes the collection, and
the lines after it run on that collection in order.

## key_list.txt, key_tree.txt

The same scripts, run on `KeyExpList<Key, i32, i32>` and
`KeyExpTree<Key, i32, i32>`, where `Key { key: i32, exp: i32 }` is ordered by
`key` alone and expires at `exp` (`tests/tree_tests.rs`'s key). Values are
`i32`s that name the insert.

| Line | Call |
| --- | --- |
| `script <name> <capacity>` | `KeyExpList::new(capacity)` / `KeyExpTree::new(capacity)` |
| `insert <key> <exp> <val> <time>` | `insert(Key { key, exp }, val, time)` |
| `reserve <capacity>` | `reserve_capacity(capacity)` |
| `first_less <time> <default> <key> <result>` | `first_less(time, default, Key { key, exp: 0 })` |
| `fle <time> <default> <lo> <hi> <result>` | `first_less_or_equal_by(time, default, f)`, `f(k)` Less below `lo`, Greater above `hi`, Equal in between |
| `clear` | `clear()` |

| Scripts named | What they hold |
| --- | --- |
| `doc/run_queries` | `tests/tree_tests.rs`'s queries. |
| `edge/*` | Empty collections, `i32::MIN`/`MAX` keys and times, keys that expire at their insert time. |
| `edge/expire_all/<n>` | Rounds of `n` inserts that all expire together, so every delete path of the tree runs (black leaves through the nil node). |
| `random/<shape>/<seed>` | xorshift64 workloads: time moving forward, unique keys (`dups*`: keys from 8 or 40 values, repeated), queries with ranges that cover several keys (which node a query meets first decides the result), occasional `clear` and `reserve`. |
| `sweep/<n>` | A sweep like i_overlay's: `n` segments sorted by start, each querying below its point and then inserted. |

## seg_tree.txt

Scripts on `SegExpTree<i32, i32, Seg>`, `Seg { id: i32, exp: i32 }` expiring
at `exp`.

| Line | Call |
| --- | --- |
| `script <name> <min> <max> <ok\|none>` | `SegExpTree::new(SegRange { min, max })`; a `none` script has no other line |
| `insert <min> <max> <id> <exp>` | `insert_by_range(SegRange { min, max }, Seg { id, exp })` |
| `iter <min> <max> <time> <ids>` | `iter_by_range(SegRange { min, max }, time)` run to its end; the ids in order, comma-separated, or `-` |
| `clear` | `clear()` |

| Scripts named | What they hold |
| --- | --- |
| `test/*` | The values of `src/seg/tree.rs`'s tests. |
| `edge/layout/*` | Ranges at and past every limit of `Layout::new` (spans 0, 30, 31, 63, 64, reversed, the whole `i32` range), each with inserts and iterations at its ends. |
| `sweep/<shape>/<seed>` | A split sweep like i_overlay's: segments sorted by start, each iterating the live segments its range meets and then inserted, over tile, tall, point, whole-range, narrow and dense layouts, with an occasional `clear`. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another i_tree version.
