package mln_engine

import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// What a layer type draws from: its input, a kind of tile and what such a
// tile holds for a layer of the type, its data. The kinds are the engine's:
// `Features` of a geometry source, which a layout turns into a bucket per
// tile, the images of `Raster_Tiles` (a raster source's tiles, or the one
// image of an image source), the elevations of `Dem_Tiles`, and `No_Tiles` for
// a layer without a source. The registry checks that a type's input is of the
// kind of source its style half names.
//
// An input is a marker struct, never instantiated, whose fields' types say what
// the input is:
//
// - `data`: what a frame's tile holds for a layer of the type, which is
//   `intrinsics.type_field_type(I, "data")` for the layer type's input `I`.
//   Borrowed: valid until the frame ends.
// - `layout`: the table of the layout of a tile's features, for the input that
//   lays out; `struct {}` for the others. The layer type's table holds it.
//
// What the engine does with an input is the `input_find_*` group of procs over
// the marker:
//
// - `input_find_kind(I)`: the kind of source whose tiles hold the input.
// - `input_find_needs_resources(I, layout, group)`: `needs_resources` of the
//   layout of `group`, for an input that lays out; false otherwise.
// - `input_find_create_layout(I, layout, group, parameters, allocator)`: the
//   layout of `group`, layers of the same layout on a layer of the tile, with
//   the dependencies it records in `parameters`; nil for an input that doesn't
//   lay out. Fails for a layer of another type. The layout is a box
//   from `allocator` (`erased_layout_destroy`); the error lives in temp memory.
// - `input_find_read_bucket(I, layout, r)`: reads a bucket of the input's
//   layout: a box from `context.allocator` (`erased_bucket_destroy`).
// - `input_find_laid(I, contents, layer_id)`: what `contents`, a tile's layout,
//   holds for the layer `layer_id`, for an input that lays out.
// - `input_find_find(I, content, layer_id)`: what `content` holds for the layer
//   `layer_id`, if anything, and where it is in it.
// - `input_find_at(I, content, place)`: what `content` holds at `place`, where
//   `input_find_find` found what it holds for a layer in the same content.
// - `input_find_made_from(I, data, mask)`: what a layer's value of a tile that
//   holds `data` is made from: `tile_content_stamp` of where the tile holds it.
// - `input_find_is_for(I, data, layer_id)`: whether `data` is what a tile holds
//   for the layer `layer_id`, rather than for another layer.
// - `input_find_passes(I, data)`: the passes that `data` was laid out to draw in,
//   which its layer draws in too; none for data that isn't laid out.

// The tiles of a geometry source, whose features the layout `L` turns into
// a bucket per tile. A tile's data is its `Layer_Bucket`.
//
// `L` is the layout's struct, `S` the marker of the layer type's style half,
// `B` the layout's bucket.
Features :: struct($L, $S, $B: typeid) {
	data:   Layer_Bucket(S, B),
	layout: ^Layout_Type(L, S, B), // Borrowed: a typed table lives as long as the process.
}

// No tiles, for a layer without a source, which picks what it draws itself. Its
// data never exists: no proc produces it.
No_Tiles :: struct {
	data:   struct{},
	layout: struct{},
}

// The tiles of a raster source, or of an image source, which draws its one
// image in the tiles it covers. A tile's data is its `Raster_Tile`.
Raster_Tiles :: struct {
	data:   Raster_Tile,
	layout: struct{},
}

// The tiles of a raster-dem source. A tile's data is its DEM.
Dem_Tiles :: struct {
	data:   ^Dem_Contents,
	layout: struct{},
}

// A bucket of a layer of the style half `S` in a tile's layout, of the bucket
// type `B`, with the layer's values it was laid out with and the rest of
// what the layout's contents hold for the tile's draws.
//
// A copyable view, passed by value.
Layer_Bucket :: struct($S, $B: typeid) {
	bucket:       ^B, // Borrowed: valid until the frame ends.
	// The bucket's identity, which tells apart what layers made of it.
	id:           Simple_Identity,
	// The index of the bucket among the layout's buckets, which its
	// `Bucket_Key` names.
	bucket_index: int,
	// The values of the layer that the bucket was laid out with.
	layer:        ^Evaluated_Layer(S), // Borrowed: valid until the frame ends.
	// The passes that the layer draws the bucket in.
	passes:       Passes,
	contents:     ^Geometry_Contents, // Borrowed: valid until the frame ends.
}

// The bucket of the layer at `index` among those `contents` laid out,
// if the layout laid it out as a layer of the style half `S` into a `B`.
@(private)
layer_bucket_laid :: proc(
	$S, $B: typeid,
	contents: ^Geometry_Contents,
	index: int,
) -> (
	bucket: Layer_Bucket(S, B),
	ok: bool,
) {
	laid := layout_buckets_laid(&contents.result.layer_render_data, index) or_return
	stored := as_bucket_stored(B, laid.bucket) or_return
	layer := as_evaluated_layer(S, laid.layer) or_return
	passes := layer.render_passes
	if stored.type.render_passes != nil {
		passes = stored.type.render_passes(&stored.bucket, laid.layer)
	}
	return {
			bucket = &stored.bucket,
			id = stored.id,
			bucket_index = laid.bucket_index,
			layer = layer,
			passes = passes,
			contents = contents,
		},
		true
}

// Where the pattern `pattern` is in the tile's icon atlas. Returns memory from
// `allocator`; free it with `image_position_destroy`.
@(require_results)
layer_bucket_pattern :: proc(
	self: Layer_Bucket($S, $B),
	pattern: string,
	allocator := context.allocator,
) -> (
	position: Image_Position,
	ok: bool,
) {
	positions := geometry_contents_pattern_positions(self.contents)
	if positions == nil {
		return
	}
	found := (&positions[pattern]) or_return
	return image_position_clone(found, allocator), true
}

// What a raster tile, or a tile that an image source's image draws in,
// holds for a layer: an image, and the parts of the tile it draws.
//
// A copyable view, passed by value. Borrowed: valid until the frame ends.
Raster_Tile :: union #no_nil {
	// A raster tile's image, drawn on the parts of the tile that its mask
	// keeps.
	^Raster_Contents,
	// An image source's image, drawn on its mesh, which the image's quad puts
	// in the tile.
	^Image_Tile,
}

// The identity of a raster or raster-dem tile's image, by which a layer
// keeps its texture: the same while the image is.
Image_Id :: distinct Simple_Identity

// The pixel or GPU texture backing a `Raster_Tile`. Free it with
// `raster_tile_content_destroy`.
Raster_Tile_Content :: union #no_nil {
	// A static or decoded image that a layer uploads to its own texture.
	Raster_Image, // Owned.
	// A shared GPU texture uploaded in place by a dynamic image source.
	^Texture, // Borrowed: valid until the frame ends.
}

// Releases the image; the texture stays its source's.
raster_tile_content_destroy :: proc(self: ^Raster_Tile_Content) {
	switch &content in self {
	case Raster_Image:
		raster_image_destroy(&content)
	case ^Texture:
	}
	self^ = {}
}

// The identity of the image, by which a layer keeps its texture.
@(require_results)
raster_tile_id :: proc(self: Raster_Tile) -> Image_Id {
	switch tile in self {
	case ^Raster_Contents:
		return Image_Id(tile.id)
	case ^Image_Tile:
		return Image_Id(tile.id)
	}
	return {}
}

// The tile's image or shared GPU texture, or `ok` is false before a dynamic
// image source has uploaded its first texture. Free it with
// `raster_tile_content_destroy`: it shares the image.
@(require_results)
raster_tile_content :: proc(self: Raster_Tile) -> (content: Raster_Tile_Content, ok: bool) {
	switch tile in self {
	case ^Raster_Contents:
		return raster_image_clone(&tile.image), true
	case ^Image_Tile:
		if texture := image_tile_dynamic_texture(tile); texture != nil {
			return texture, true
		}
		if tile.static_image != nil {
			return Raster_Image(support.arc_clone(tile.static_image)), true
		}
	}
	return {}, false
}

// The tile's texels, where they are in memory: nil for a raster tile in a browser's
// bitmap, unless its layers asked for the texels, and for a dynamic image source,
// which keeps them in its uploaded texture. Borrowed: valid until the frame
// ends.
@(require_results)
raster_tile_pixels :: proc(self: Raster_Tile) -> ^mln_style.Premultiplied_Image {
	switch tile in self {
	case ^Raster_Contents:
		return raster_image_pixels(&tile.image)
	case ^Image_Tile:
		return &tile.static_image.premultiplied_image if tile.static_image != nil else nil
	}
	return nil
}

// Where a draw puts the vertices of the tile's geometry: on the tile
// itself, or on an image source's quad. Every tile of a source draws on
// the same quad.
@(require_results)
raster_tile_quad :: proc(self: Raster_Tile) -> Image_Quad {
	switch tile in self {
	case ^Raster_Contents:
		return IMAGE_QUAD_TILE
	case ^Image_Tile:
		return tile.quad
	}
	return {}
}

// The `input_find_*` procs of `Features`.

// impl(InputFind, kind)
@(private)
features_kind :: proc($I: typeid/Features($L, $S, $B)) -> mln_style.Source_Kind {
	return .Geometry
}

// impl(InputFind, needs_resources)
@(private)
features_needs_resources :: proc(
	$I: typeid/Features($L, $S, $B),
	layout: ^Layout_Type(L, S, B),
	group: []^Erased_Evaluated_Layer,
) -> bool {
	return needs_resources(layout, group)
}

// impl(InputFind, create_layout)
@(private)
features_create_layout :: proc(
	$I: typeid/Features($L, $S, $B),
	layout: ^Layout_Type(L, S, B),
	group: []^Erased_Evaluated_Layer,
	parameters: Layout_Parameters,
	allocator := context.allocator,
) -> (
	erased_layout: ^Erased_Layout,
	err: mln_style.Error,
) {
	return create_layout(layout, group, parameters, allocator)
}

// impl(InputFind, read_bucket)
@(private)
features_read_bucket :: proc(
	$I: typeid/Features($L, $S, $B),
	layout: ^Layout_Type(L, S, B),
	r: ^mln_wire.Reader,
) -> (
	bucket: ^Erased_Bucket,
	ok: bool,
) {
	read := layout.bucket_type.read(r) or_return
	return erase(read, layout.bucket_type), true
}

// impl(InputFind, laid)
@(private)
features_laid :: proc(
	$I: typeid/Features($L, $S, $B),
	contents: ^Geometry_Contents,
	layer_id: string,
) -> (
	data: Layer_Bucket(S, B),
	ok: bool,
) {
	index := contents.result.layer_render_data.layers[layer_id] or_return
	return layer_bucket_laid(S, B, contents, index)
}

// impl(InputFind, find)
@(private)
features_find :: proc(
	$I: typeid/Features($L, $S, $B),
	content: Tile_Content,
	layer_id: string,
) -> (
	data: Layer_Bucket(S, B),
	place: View_Place,
	ok: bool,
) {
	tile_contents := content.(^Contents) or_return
	contents := contents_geometry(tile_contents)
	if contents == nil {
		return
	}
	index := contents.result.layer_render_data.layers[layer_id] or_return
	data = layer_bucket_laid(S, B, contents, index) or_return
	return data, index, true
}

// impl(InputFind, at)
@(private)
features_at :: proc(
	$I: typeid/Features($L, $S, $B),
	content: Tile_Content,
	place: View_Place,
) -> (
	data: Layer_Bucket(S, B),
	ok: bool,
) {
	index, laid := place.(int)
	assert(laid, "a tile's own contents' place for a laid-out layer")
	if !laid {
		return
	}
	tile_contents := content.(^Contents) or_return
	contents := contents_geometry(tile_contents)
	if contents == nil {
		return
	}
	return layer_bucket_laid(S, B, contents, index)
}

// impl(InputFind, made_from)
@(private)
features_made_from :: proc($I: typeid/Features($L, $S, $B), data: Layer_Bucket(S, B), mask: ^Tile_Mask) -> Made_From {
	return {data.id, {0, 0}}
}

// impl(InputFind, is_for)
@(private)
features_is_for :: proc($I: typeid/Features($L, $S, $B), data: Layer_Bucket(S, B), layer_id: string) -> bool {
	return data.layer.style.id == layer_id
}

// impl(InputFind, passes)
@(private)
features_passes :: proc($I: typeid/Features($L, $S, $B), data: Layer_Bucket(S, B)) -> Passes {
	return data.passes
}

// The `input_find_*` procs of `Raster_Tiles`.

// impl(InputFind, kind)
@(private)
raster_tiles_kind :: proc($I: typeid) -> mln_style.Source_Kind where I == Raster_Tiles {
	return .Raster
}

// impl(InputFind, find)
@(private)
raster_tiles_find :: proc(
	$I: typeid,
	content: Tile_Content,
	layer_id: string,
) -> (
	data: Raster_Tile,
	place: View_Place,
	ok: bool,
) where I ==
	Raster_Tiles {
	data = raster_tiles_at(I, content, View_Place_Own{}) or_return
	return data, View_Place_Own{}, true
}

// impl(InputFind, at)
@(private)
raster_tiles_at :: proc(
	$I: typeid,
	content: Tile_Content,
	place: View_Place,
) -> (
	data: Raster_Tile,
	ok: bool,
) where I ==
	Raster_Tiles {
	_, own := place.(View_Place_Own)
	assert(own, "a laid-out layer's place for a tile's own contents")
	switch shown in content {
	case ^Contents:
		raster := (&shown.(Raster_Contents)) or_return
		return raster, true
	case ^Image_Tile:
		return shown, true
	}
	return {}, false
}

// impl(InputFind, made_from)
@(private)
raster_tiles_made_from :: proc($I: typeid, data: Raster_Tile, mask: ^Tile_Mask) -> Made_From where I == Raster_Tiles {
	switch tile in data {
	case ^Raster_Contents:
		return raster_contents_stamp(tile, mask)
	case ^Image_Tile:
		return image_tile_stamp(tile)
	}
	return {}
}

// No layout asks for anything.
// impl(InputFind, needs_resources)
@(private)
raster_tiles_needs_resources :: proc(
	$I: typeid,
	layout: struct{},
	group: []^Erased_Evaluated_Layer,
) -> bool where I ==
	Raster_Tiles {
	return false
}

// The input doesn't lay out.
// impl(InputFind, create_layout)
@(private)
raster_tiles_create_layout :: proc(
	$I: typeid,
	layout: struct{},
	group: []^Erased_Evaluated_Layer,
	parameters: Layout_Parameters,
	allocator := context.allocator,
) -> (
	erased_layout: ^Erased_Layout,
	err: mln_style.Error,
) where I ==
	Raster_Tiles {
	return nil, nil
}

// Fails, as the input doesn't lay out.
// impl(InputFind, read_bucket)
@(private)
raster_tiles_read_bucket :: proc(
	$I: typeid,
	layout: struct{},
	r: ^mln_wire.Reader,
) -> (
	bucket: ^Erased_Bucket,
	ok: bool,
) where I ==
	Raster_Tiles {
	mln_wire.reader_fail(r, "a bucket of a layer type that doesn't lay out")
	return nil, false
}

// Finds nothing, as the input doesn't lay out.
// impl(InputFind, laid)
@(private)
raster_tiles_laid :: proc(
	$I: typeid,
	contents: ^Geometry_Contents,
	layer_id: string,
) -> (
	data: Raster_Tile,
	ok: bool,
) where I ==
	Raster_Tiles {
	return
}

// Every layer of the source draws the same data.
// impl(InputFind, is_for)
@(private)
raster_tiles_is_for :: proc($I: typeid, data: Raster_Tile, layer_id: string) -> bool where I == Raster_Tiles {
	return true
}

// No passes, as the data isn't laid out.
// impl(InputFind, passes)
@(private)
raster_tiles_passes :: proc($I: typeid, data: Raster_Tile) -> Passes where I == Raster_Tiles {
	return {}
}

// The `input_find_*` procs of `Dem_Tiles`.

// impl(InputFind, kind)
@(private)
dem_tiles_kind :: proc($I: typeid) -> mln_style.Source_Kind where I == Dem_Tiles {
	return .Raster_Dem
}

// impl(InputFind, find)
@(private)
dem_tiles_find :: proc(
	$I: typeid,
	content: Tile_Content,
	layer_id: string,
) -> (
	data: ^Dem_Contents,
	place: View_Place,
	ok: bool,
) where I ==
	Dem_Tiles {
	data = dem_tiles_at(I, content, View_Place_Own{}) or_return
	return data, View_Place_Own{}, true
}

// impl(InputFind, at)
@(private)
dem_tiles_at :: proc(
	$I: typeid,
	content: Tile_Content,
	place: View_Place,
) -> (
	data: ^Dem_Contents,
	ok: bool,
) where I ==
	Dem_Tiles {
	_, own := place.(View_Place_Own)
	assert(own, "a laid-out layer's place for a tile's own contents")
	contents := content.(^Contents) or_return
	dem := (&contents.(Dem_Contents)) or_return
	return dem, true
}

// impl(InputFind, made_from)
@(private)
dem_tiles_made_from :: proc($I: typeid, data: ^Dem_Contents, mask: ^Tile_Mask) -> Made_From where I == Dem_Tiles {
	return dem_contents_stamp(data, mask)
}

// No layout asks for anything.
// impl(InputFind, needs_resources)
@(private)
dem_tiles_needs_resources :: proc(
	$I: typeid,
	layout: struct{},
	group: []^Erased_Evaluated_Layer,
) -> bool where I ==
	Dem_Tiles {
	return false
}

// The input doesn't lay out.
// impl(InputFind, create_layout)
@(private)
dem_tiles_create_layout :: proc(
	$I: typeid,
	layout: struct{},
	group: []^Erased_Evaluated_Layer,
	parameters: Layout_Parameters,
	allocator := context.allocator,
) -> (
	erased_layout: ^Erased_Layout,
	err: mln_style.Error,
) where I ==
	Dem_Tiles {
	return nil, nil
}

// Fails, as the input doesn't lay out.
// impl(InputFind, read_bucket)
@(private)
dem_tiles_read_bucket :: proc(
	$I: typeid,
	layout: struct{},
	r: ^mln_wire.Reader,
) -> (
	bucket: ^Erased_Bucket,
	ok: bool,
) where I ==
	Dem_Tiles {
	mln_wire.reader_fail(r, "a bucket of a layer type that doesn't lay out")
	return nil, false
}

// Finds nothing, as the input doesn't lay out.
// impl(InputFind, laid)
@(private)
dem_tiles_laid :: proc(
	$I: typeid,
	contents: ^Geometry_Contents,
	layer_id: string,
) -> (
	data: ^Dem_Contents,
	ok: bool,
) where I ==
	Dem_Tiles {
	return
}

// Every layer of the source draws the same data.
// impl(InputFind, is_for)
@(private)
dem_tiles_is_for :: proc($I: typeid, data: ^Dem_Contents, layer_id: string) -> bool where I == Dem_Tiles {
	return true
}

// No passes, as the data isn't laid out.
// impl(InputFind, passes)
@(private)
dem_tiles_passes :: proc($I: typeid, data: ^Dem_Contents) -> Passes where I == Dem_Tiles {
	return {}
}

// The `input_find_*` procs of `No_Tiles`.

// impl(InputFind, kind)
@(private)
no_tiles_kind :: proc($I: typeid) -> mln_style.Source_Kind where I == No_Tiles {
	return .None
}

// impl(InputFind, find)
@(private)
no_tiles_find :: proc(
	$I: typeid,
	content: Tile_Content,
	layer_id: string,
) -> (
	data: struct{},
	place: View_Place,
	ok: bool,
) where I ==
	No_Tiles {
	return
}

// impl(InputFind, at)
@(private)
no_tiles_at :: proc(
	$I: typeid,
	content: Tile_Content,
	place: View_Place,
) -> (
	data: struct{},
	ok: bool,
) where I ==
	No_Tiles {
	return
}

// Never called: no tile holds the data that it takes.
// impl(InputFind, made_from)
@(private)
no_tiles_made_from :: proc($I: typeid, data: struct{}, mask: ^Tile_Mask) -> Made_From where I == No_Tiles {
	return {}
}

// No layout asks for anything.
// impl(InputFind, needs_resources)
@(private)
no_tiles_needs_resources :: proc(
	$I: typeid,
	layout: struct{},
	group: []^Erased_Evaluated_Layer,
) -> bool where I ==
	No_Tiles {
	return false
}

// The input doesn't lay out.
// impl(InputFind, create_layout)
@(private)
no_tiles_create_layout :: proc(
	$I: typeid,
	layout: struct{},
	group: []^Erased_Evaluated_Layer,
	parameters: Layout_Parameters,
	allocator := context.allocator,
) -> (
	erased_layout: ^Erased_Layout,
	err: mln_style.Error,
) where I ==
	No_Tiles {
	return nil, nil
}

// Fails, as the input doesn't lay out.
// impl(InputFind, read_bucket)
@(private)
no_tiles_read_bucket :: proc(
	$I: typeid,
	layout: struct{},
	r: ^mln_wire.Reader,
) -> (
	bucket: ^Erased_Bucket,
	ok: bool,
) where I ==
	No_Tiles {
	mln_wire.reader_fail(r, "a bucket of a layer type that doesn't lay out")
	return nil, false
}

// Finds nothing, as the input doesn't lay out.
// impl(InputFind, laid)
@(private)
no_tiles_laid :: proc(
	$I: typeid,
	contents: ^Geometry_Contents,
	layer_id: string,
) -> (
	data: struct{},
	ok: bool,
) where I ==
	No_Tiles {
	return
}

// Every layer of the source draws the same data.
// impl(InputFind, is_for)
@(private)
no_tiles_is_for :: proc($I: typeid, data: struct{}, layer_id: string) -> bool where I == No_Tiles {
	return true
}

// No passes, as the data isn't laid out.
// impl(InputFind, passes)
@(private)
no_tiles_passes :: proc($I: typeid, data: struct{}) -> Passes where I == No_Tiles {
	return {}
}
