package mln_engine

import mln_style "mln:style"
import "mln:support"

// raster-dem: what a DEM tile holds, and its border. Each DEM tile takes
// its border from its eight neighbours' edges, so that hillshading is
// seamless across tiles. Whenever a tile's DEM arrives, the store backfills
// it and its renderable neighbours both ways, so a DEM that reloads refills
// its border and theirs.

// A raster-dem tile's DEM, which the tile backfills from its neighbours.
// The layers and the terrain that read it make their textures and quads of it.
// Free it with `dem_contents_destroy`.
Dem_Contents :: struct {
	id:         Simple_Identity,
	dem:        DEM_Data, // Owned.
	// Counts the backfills of the DEM's border, after which what is made of
	// the DEM is made again.
	generation: u64,
}

// Contents with an identity of their own. Takes ownership of `dem`.
@(private, require_results)
dem_contents_make :: proc(dem: DEM_Data) -> Dem_Contents {
	return {id = simple_identity_make(), dem = dem}
}

@(private)
dem_contents_destroy :: proc(self: ^Dem_Contents) {
	dem_data_destroy(&self.dem)
	self^ = {}
}

// What a layer's value of a tile of these contents is made from: their
// identity, the active tile mask's stamp, and their DEM border generation.
@(private, require_results)
dem_contents_stamp :: proc(self: ^Dem_Contents, mask: ^Tile_Mask) -> Made_From {
	return {self.id, {tile_mask_stamp(mask), self.generation}}
}

// Whether there is a DEM to draw.
@(require_results)
dem_contents_has_data :: proc(self: ^Dem_Contents) -> bool {
	return mln_style.bitmap_image_valid(&self.dem.image.premultiplied_image)
}

// Copies the edge of `border`, the tile's neighbour at `offset`, into
// the DEM's border, advancing `generation` only if pixels changed.
@(private)
dem_contents_backfill :: proc(self, border: ^Dem_Contents, offset: Offset) {
	if dem_data_backfill_border(&self.dem, &border.dem, offset.dx, offset.dy) {
		self.generation += 1
	}
}

// Where a neighbour is, in tiles: `dx` east and `dy` south.
@(private)
Offset :: struct {
	dx: i8,
	dy: i8,
}

@(private = "file")
offset_opposite :: proc(self: Offset) -> Offset {
	return {dx = -self.dx, dy = -self.dy}
}

// The cursor of `neighbors`: `index` counts the nine offsets it looks at next,
// row by row from the north-west. A plain value.
@(private)
Neighbors_Iter :: struct {
	id:    Data_Tile_ID,
	wraps: bool,
	index: int,
}

// The neighbours of tile `id`, and where each is. When `wraps` is `true`,
// horizontal neighbours wrap across the antimeridian by canonical column
// arithmetic (except at zoom 0, where the east and west neighbour is the tile
// itself). When `wraps` is `false`, columns outside `0..dim` have no
// neighbour. Rows above the first and below the last never have tiles.
//
// Loop with `for offset, neighbor in neighbors_next(&it)`.
@(private)
neighbors :: proc(id: Data_Tile_ID, wraps: bool) -> Neighbors_Iter {
	return {id = id, wraps = wraps}
}

@(private)
neighbors_next :: proc(it: ^Neighbors_Iter) -> (offset: Offset, id: Data_Tile_ID, ok: bool) {
	canonical := it.id.canonical
	dim := i64(1) << canonical.z
	for it.index < 9 {
		at := Offset {
			dx = i8(it.index % 3) - 1,
			dy = i8(it.index / 3) - 1,
		}
		it.index += 1
		y := i64(canonical.y) + i64(at.dy)
		if at == (Offset{}) || y < 0 || y >= dim || (at.dx != 0 && dim == 1) {
			continue
		}
		x_signed := i64(canonical.x) + i64(at.dx)
		x: u32
		if it.wraps {
			x = u32(support.rem_euclid(x_signed, dim))
		} else if x_signed >= 0 && x_signed < dim {
			x = u32(x_signed)
		} else {
			continue
		}
		// A literal, not `data_tile_id_with_zxy`, which asserts a zoom of at
		// most 32: a source's can be past that.
		neighbor := mln_style.Canonical_Tile_ID {
			z = canonical.z,
			x = x,
			y = u32(y),
		}
		return at, data_tile_id_make(it.id.overscaled_z, neighbor), true
	}
	return {}, {}, false
}

// Backfills the DEM of `tile`, a raster-dem tile's contents, from the edge
// of `border`, its neighbour's at `offset`, and `border`'s from `tile`'s, if
// `border` is renderable.
@(private)
backfill_pair :: proc(tile, border: ^Contents, offset: Offset) {
	tile_dem, tile_ok := &tile.(Dem_Contents)
	border_dem, border_ok := &border.(Dem_Contents)
	if !tile_ok || !border_ok {
		return
	}
	dem_contents_backfill(tile_dem, border_dem, offset)
	dem_contents_backfill(border_dem, tile_dem, offset_opposite(offset))
}
