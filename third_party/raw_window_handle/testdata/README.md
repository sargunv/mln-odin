# raw_window_handle goldens

What raw-window-handle 0.6.2, the version mln-rs's `Cargo.lock` pins, prints
for its handles. The test `port__golden__handles_print_as_raw_window_handle`
in `golden_test.odin` builds the same values and compares this package's text
with it exactly.

| File | What it holds |
| --- | --- |
| `debug.txt` | One case per line, `<case name>\t<text>`, in the oracle's order: `{:?}` of every `RawWindowHandle` and `RawDisplayHandle` variant (optional fields set and unset, integer limits, the lowest and highest addresses), of the borrowed `WindowHandle` / `DisplayHandle` wrappers and of each `DisplayHandle` constructor (`DisplayHandle::appkit()`, ...), and `HandleError`'s `Display` and `{:?}` text. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another raw-window-handle
version. The test's `window_cases` and `display_cases` must build the oracle's
values, in its order.
