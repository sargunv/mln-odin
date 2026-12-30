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
- An enum is its Rust variant's name: `"Miter"`, `"Butt"`, `"Never"`.
- A point is `[x,y]`, a ring or line a list of points, a polygon a list of rings
  with the outer one first, and `canonical` a tile, `[z,x,y]`.
- A mesh is `{"vertices":[[x,y],...],"triangles":[[a,b,c],...],"lines":[[a,b],...]}`.
- A quad is `{"tl","tr","bl","br":[x,y],"tex":[x,y,w,h],"pixel_offset_tl",
  "pixel_offset_br","glyph_offset":[x,y],"glyph_center_x":f,"is_sdf":b,
  "section_index":n,"min_font_scale":[x,y]}`, all `f32`; an icon's has no
  `glyph_center_x`.
- An image is `{"padded_rect":[x,y,w,h],"pixel_ratio":f,"sdf":b,"stretch_x",
  "stretch_y":[[a,b],...],"content":[left,top,right,bottom]|null,
  "text_fit_width","text_fit_height":"StretchOrShrink"|"StretchOnly"|
  "Proportional"|null}`.

## Functions

| Function | `in` | `out` |
| --- | --- | --- |
| `tessellator_triangulate` | `{"type":"i16"\|"f64","polygon":polygon}` | `[[a,b,c],...]` |
| `subdivide_polygon` | `{"polygon":polygon,"canonical":tile,"granularity":n,"outline":b}` | mesh |
| `subdivide_polygon_grid` | `{"polygon":polygon,"granularity":n,"outline":b}` | mesh |
| `subdivide_triangles` | `{"points":[[x,y],...],"triangles":[[a,b,c],...],"canonical":tile,"granularity":n}` | `{"mesh":mesh,"sources":[n,...]}` |
| `add_tile_border_strips` | `{"mesh":mesh,"canonical":tile,"width":n}` | the mesh after the call |
| `subdivide_vertex_line` | `{"line":line,"granularity":n,"is_ring":b}` | `[[x,y],...]` |
| `line_add_line` | `{"line":line,"options":{"closed":b,"join","cap","miter_limit":f32,"round_limit":f32,"overscaling":n,"clip":null\|{"start":f64,"end":f64,"row":n,"distances":[start,end,offset]}}}` | `{"vertices":[[a1,a2],...],"progress":[[f32,f32],...],"path":[[f32,f32,f32],...],"indexes":[n,...],"segments":[[vertex_offset,index_offset,vertex_length,index_length,base_instance,instance_count,sort_key],...]}` |
| `symbol_icon_quads` | `{"icon":{"image":image,"bounds":[l,t,r,b],"collision_padding":[t,r,b,l]},"icon_size":f32,"icon_rotate":f32,"has_icon_text_fit":b}` | `[quad,...]` |
| `symbol_glyph_quads` | `{"shaping":{"lines":[{"line_offset":f32,"glyphs":[{"content":{"glyph":code}\|{"image":id},"x","y","vertical","scale","rect":[x,y,w,h],"metrics":{"width","height","left","top","advance","is_double_resolution"},"section_index"}]}],"verticalizable":b},"text_offset":[x,y],"text_rotate":f32,"text_rotation_alignment","placement","icons":{id:image},"allow_vertical_placement":b}` | `[quad,...]` |
| `roof_build` | `{"polygon":polygon,"shape","direction":"Along"\|"Across"\|{"Facing":[x,y]}}` | `null`, or `{"outline":[ring,...],"rises":[f32,...],"vertices":[{"at":[x,y],"fraction":f32,"gradient":[x,y]}],"triangles":[[a,b,c],...],"run":f64}`, and for a roof that overhangs its walls `"downward":[b,...],"flat_cap":[[a,b,c],...]` after `run` |

`line_add_line` meshes each line into empty buffers. The `a1` and `a2`
of its vertices are those of `LineLayoutVertex`: two `i16` and four `i8`. A clip
has `distances`, three `f64`, only where the line's source measured them.
