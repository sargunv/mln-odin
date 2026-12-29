# Recorded calls

Each `<function>.jsonl` holds calls that Rust made of one function while its
render suite drew, with their results; `<function>.md` names the function and
the test that replays them. The Rust program that recorded them is not in this
tree. A result depends on the recorded input alone.

A line is one call as JSON:
`{"test":<the render test that first made it>,"in":<input>,"out":<result>}`,
with keys in the orders below and no whitespace.

## Values

- A float is a JSON number in its shortest form that reads back the same (`1.0`,
  `-0.0`, `1e-7`), or `"NaN"`, `"inf"` or `"-inf"`. An `f32` is widened to `f64`
  first: read every float as an `f64`, then narrow it where Rust has an `f32`.
- A `u64` that may exceed 2^53 is a decimal string. The words of a collision
  bitmap are 16 lowercase hexadecimal digits each.
- An enum is its Rust variant's name: `"Never"`, `"Static"`, `"Upwards"`.
- A tile is `[overscaled_z,wrap,z,x,y]`, and a canonical one `[z,x,y]`.
- A shape is `{"box":[min x,min y,max x,max y]}` or `{"circle":[x,y,radius]}`,
  in `f32`.
- A view is the `ViewParams` that it is made from, in radians, world units and
  meters: `{"size":[w,h],"padding":[top,left,bottom,right],
  "frustum_offset":[...],"north_orientation","center_clamped_to_ground":b,
  "camera_projection":"Perspective"|{"Oblique":[x,y]},"projection":{"from":name,
  "to":name,"transition":t},"pose":{"focus":[x,y],"center_point":[x,y],
  "center_altitude","scale","bearing","pitch","roll","fov"},
  "terrain_min_elevation":m|null,"min_content_elevation":m}`. The projections are
  named as in the registry of built-in ones.

## Functions

| Function | `in` | `out` |
| --- | --- | --- |
| `tile_cover` | `{"state":{"view":view,"zoom_tolerance":f64,"requested_zoom":f64\|null,"round_zoom":b,"max_content_elevation":f64,"content_overflows":b},"z":n,"zoom_range":[min,max],"overscaled_z":n\|null}` | `[tile,...]` |
| `terrain_tile_cover` | as `tile_cover`, and `"ranges"`, the fields of `ElevationRanges`: `{"made_of":[source key,data version]\|null,"dem_tiles":[[canonical,{"heights":[min,max]}\|{"missing":lowest_zoom\|null}],...],"bounds":[[canonical,min,max],...],"dem_zooms":[min,max],"max_overscale":n\|null,"exaggeration":f64}`, maps sorted by tile | `[tile,...]` |
| `covering_zoom_level` | `{"zoom":f64,"round_zoom":b,"size":n}` | a number |
| `collision_index` | a trace, below | the result of each operation |
| `drape_size` | `{"tile_size":n,"max_texture_size":n}` | `{"drape_size":n,"lit_drape_size":n}` |
| `held_bytes_with_lit` | `{"sizes":[n,...],"held_plain":[n,...],"held_lit":[n,...],"largest_lit":n}` | a `u64` |
| `cap_sizes_with_lit` | as `held_bytes_with_lit`, and `"cap"`, a `u64` | the sizes after the call |
| `drapes_order` | `{"tiles":[tile,...],"center":[x,y],"globe":b}`: the tiles in cover order and the view's center in the world | the tiles' indexes, nearest first |

## Traces of a collision index

A trace is one index from its creation to its end:
`{"index":{"view":view,"map_mode":"Static"|"Continuous"|"Tile",
"viewport_padding":f32,"size":[w,h]},"ops":[op,...],"truncated":b}`, where
`truncated` says that later operations were left out.

| `op` | Fields | Result |
| --- | --- | --- |
| `set_collisions` | `stride`, and `bits`, the words | `null` |
| `collides` | `shape`, `overlap`, `group` | a boolean |
| `insert` | `shapes` (each a shape or `null`), `record`, `feature` (its subfeature's index), `overlap`, `ignore_placement`, `group` | `null` |
| `query_rendered` | `geometry` (`[[x,y],...]`), and `shows`, the calls of the filter in order, each `[record,feature index,shown]` | `[[record,[feature index,...]],...]`, sorted by record |

Records are numbered from 0 in the order that the trace names them; add 1 to use
one as a `bucket_instance_id`, which is never 0.
