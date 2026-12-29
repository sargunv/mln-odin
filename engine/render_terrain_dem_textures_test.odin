#+test
#+private file
package mln_engine

import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support/testkit"

context_ :: proc() -> Draw_Context {
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	return draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
}

dem_filled :: proc(t: ^testing.T, pixel: [4]u8, loc := #caller_location) -> Dem_Contents {
	pixel := pixel
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
	defer mln_style.bitmap_image_destroy(&image)
	for start := 0; start + 4 <= len(image.data); start += 4 {
		copy(image.data[start:start + 4], pixel[:])
	}
	dem, err := dem_data_make(&image, mln_style.Raster_Encoding_Terrarium{})
	testing.expectf(t, err == nil, "the DEM decodes: %v", err, loc = loc)
	return dem_contents_make(dem)
}

dem :: proc(t: ^testing.T, loc := #caller_location) -> Dem_Contents {
	return dem_filled(t, {0, 0, 0, 0}, loc)
}

@(test)
render__terrain__dem_textures__tests__a_dem_texture_uploads_again_once_its_border_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw := context_()
	defer draw_context_destroy(&draw)
	textures := dem_textures_default()
	defer dem_textures_destroy(&textures)
	contents := dem(t)
	defer dem_contents_destroy(&contents)
	first := dem_textures_texture(&textures, &draw, &contents)
	defer store_shared_destroy(&first)
	texture := draw_context_texture(&draw, &first)
	testing.expect(t, texture != nil && texture.size == {8, 8}, "with its border")
	again := dem_textures_texture(&textures, &draw, &contents)
	defer store_shared_destroy(&again)
	testing.expect(t, store_shared_equal(&again, &first))

	// Identical neighbor pixels do not trigger a re-upload.
	same := dem(t)
	defer dem_contents_destroy(&same)
	dem_contents_backfill(&contents, &same, Offset{dx = 1, dy = 0})
	unchanged := dem_textures_texture(&textures, &draw, &contents)
	defer store_shared_destroy(&unchanged)
	testing.expect(t, store_shared_equal(&unchanged, &first))

	// Distinct neighbor pixels backfill the border and upload a new texture.
	other := dem_filled(t, {128, 0, 0, 255})
	defer dem_contents_destroy(&other)
	dem_contents_backfill(&contents, &other, Offset{dx = 1, dy = 0})
	second := dem_textures_texture(&textures, &draw, &contents)
	defer store_shared_destroy(&second)
	testing.expect(t, !store_shared_equal(&second, &first))
	kept := dem_textures_texture(&textures, &draw, &contents)
	defer store_shared_destroy(&kept)
	testing.expect(t, store_shared_equal(&kept, &second))
}

@(test)
render__terrain__dem_textures__tests__a_dem_texture_goes_once_no_tile_reads_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	draw := context_()
	defer draw_context_destroy(&draw)
	textures := dem_textures_default()
	defer dem_textures_destroy(&textures)
	kept, dropped := dem(t), dem(t)
	defer dem_contents_destroy(&kept)
	defer dem_contents_destroy(&dropped)
	kept_texture := dem_textures_texture(&textures, &draw, &kept)
	defer store_shared_destroy(&kept_texture)
	dropped_texture := dem_textures_texture(&textures, &draw, &dropped)
	defer store_shared_destroy(&dropped_texture)
	dem_textures_finish_frame(&textures)

	kept_again := dem_textures_texture(&textures, &draw, &kept)
	defer store_shared_destroy(&kept_again)
	testing.expect(t, store_shared_equal(&kept_again, &kept_texture))
	dem_textures_finish_frame(&textures)
	testing.expect_value(t, len(textures.textures), 1)
	dropped_again := dem_textures_texture(&textures, &draw, &dropped)
	defer store_shared_destroy(&dropped_again)
	testing.expect(t, !store_shared_equal(&dropped_again, &dropped_texture))
}
