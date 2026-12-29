# Clip plugin goldens

What the Rust clip plugin (`crates/plugins/clip`, with i_overlay 9.5.0 and
serde_json 1.0.154, as mln-rs's `Cargo.lock` pins them) computes for generated
features and for a list of JSON texts. The `port__*__golden` tests of
`geometry_test.odin` replay every row through this package and compare every
result exactly.

Written by a Rust program, which builds the plugin's own sources.

Lines starting with `#` name the fields, which tabs separate. Inside a field
integers are decimal and separated by single spaces; a ring list is `<m>`
followed by `m` rings `<n> <x0> <y0> ... <x(n-1)> <y(n-1)>`.

- `geometry.txt`: the clip mask of a ring list and its six ways to clip
  another one. A bounding box is `-` or `<min x> <min y> <max x> <max y>`; an
  outcome is `U` (unchanged), `D` (dropped) or the replacing ring list.
- `transform.txt`: `ClipTransform::transform`. The configuration is `<n>` and
  its bytes. A feature list is `<n>` followed by `n` features: the type (0
  unknown, 1 point, 2 line string, 3 polygon), the bounds (`0`, or `1` and the
  four numbers) and a ring list in which a ring of length `-1` is one the host
  does not return. Then come the indexes at which the host fails to load an
  auxiliary feature, to load a target feature and to take an edit (`-1`:
  none), and the edits, `D <index>;` and `R <index> <type> <ring list>;`,
  followed by `ok` or `err <error>`.
- `members.txt`: the member, its JSON text, and `layers` with the parsed IDs
  joined by `|`, `mode <mode>`, or `err <error>`.
