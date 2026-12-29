#+test
#+private file
package mln_engine

import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support/testkit"

// An image texture with mips makes them from each image it uploads, after
// the write; one without has none to make.
@(test)
tests__texture_mips_test__an_image_texture_with_mips_makes_them_from_each_upload :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	// A strong reference, which the texture takes.
	image :: proc() -> ^mln_style.Shared_Premultiplied_Image {
		return mln_style.shared_premultiplied_image_create(
			mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 2}),
		)
	}
	res := Resources {
		gpu      = &gpu.gpu,
		context_ = &context_,
	}
	mipmapped := resources_mipmapped_image_texture(&res, image(), mln_gfx.SAMPLER_STATE_DEFAULT)
	defer store_shared_destroy(&mipmapped)
	plain := resources_image_texture(&res, image(), mln_gfx.SAMPLER_STATE_DEFAULT)
	defer store_shared_destroy(&plain)

	// Checks how often the mips of `texture` were made, once it uploads.
	expect_generations :: proc(
		t: ^testing.T,
		gpu: ^Fake_Gpu,
		context_: ^Draw_Context,
		texture: ^Texture,
		expected: Maybe(int),
		message := "",
		loc := #caller_location,
	) {
		err := draw_context_upload_texture(context_, &gpu.gpu, texture)
		testing.expectf(t, err == nil, "the upload: %v", err, loc = loc)
		gpu_texture := draw_context_gpu_texture(context_, texture)
		if !testing.expect(t, gpu_texture != nil, "the texture's", loc = loc) {
			return
		}
		generations: Maybe(int)
		if count, has_mips := fake_gpu_mip_generations(gpu, gpu_texture.id); has_mips {
			generations = count
		}
		testing.expectf(t, generations == expected, "%s: %v != %v", message, generations, expected, loc = loc)
	}
	expect_generations(t, &gpu, &context_, &mipmapped, 1)
	expect_generations(t, &gpu, &context_, &plain, nil)
	expect_generations(t, &gpu, &context_, &mipmapped, 1, "no image, no upload")

	res = Resources {
		gpu      = &gpu.gpu,
		context_ = &context_,
	}
	resources_set_image(&res, &mipmapped, image())
	expect_generations(t, &gpu, &context_, &mipmapped, 2, "a new image's")

	store_shared_destroy(&mipmapped)
	store_shared_destroy(&plain)
	draw_context_tear_down(&context_, &gpu.gpu)
	testing.expect_value(t, fake_gpu_live(&gpu), 0)
}
