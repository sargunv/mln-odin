# What Rust's `Style` makes of documents and edits

`script.txt` has one step on each line: `D <style document>` loads a style,
`F <fallback font faces>` parses fallback faces, and `E <edit>` (tab-separated)
applies an edit to the last style that loaded. `golden.txt` is what `mln_style`
prints for each step: the log events, the error or the style's parts, and which
parts an edit replaced. `port__style__golden_documents_and_edits` prints the
same from the Odin code.

The oracle, the Rust program that wrote these files, is not in this tree.
