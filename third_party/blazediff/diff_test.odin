#+test
#+private file
package mln_third_party_blazediff

import "core:testing"
import "mln:support/testkit"

create_solid_image :: proc(width, height: u32, color: u32) -> Image {
	img := image_make(width, height)
	for &pixel in words(img.data[:]) {
		pixel = color
	}
	return img
}

@(test)
port__diff__tests__test_identical_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	img1 := create_solid_image(100, 100, pack_pixel(255, 255, 255, 255))
	defer image_destroy(&img1)
	img2 := create_solid_image(100, 100, pack_pixel(255, 255, 255, 255))
	defer image_destroy(&img2)
	options := DIFF_OPTIONS_DEFAULT
	result, err := diff(&img1, &img2, nil, &options)
	testing.expect_value(t, err, nil)
	count, ok := diff_result_count(result)
	testing.expect(t, ok)
	testing.expect_value(t, count, 0)
	testing.expect(t, diff_result_is_identical(result))
}

@(test)
port__diff__tests__test_completely_different :: proc(t: ^testing.T) {
	testkit.begin(t)
	img1 := create_solid_image(100, 100, pack_pixel(0, 0, 0, 255))
	defer image_destroy(&img1)
	img2 := create_solid_image(100, 100, pack_pixel(255, 255, 255, 255))
	defer image_destroy(&img2)
	options := DIFF_OPTIONS_DEFAULT
	options.antialiasing = false
	result, err := diff(&img1, &img2, nil, &options)
	testing.expect_value(t, err, nil)
	count, ok := diff_result_count(result)
	testing.expect(t, ok)
	testing.expect_value(t, count, 10000)
	testing.expect(t, !diff_result_is_identical(result))
}

@(test)
port__diff__tests__test_size_mismatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	img1 := create_solid_image(100, 100, pack_pixel(0, 0, 0, 255))
	defer image_destroy(&img1)
	img2 := create_solid_image(50, 50, pack_pixel(0, 0, 0, 255))
	defer image_destroy(&img2)
	options := DIFF_OPTIONS_DEFAULT
	result, err := diff(&img1, &img2, nil, &options)
	testing.expect_value(t, err, nil)
	testing.expect_value(
		t,
		result,
		Diff_Result(Diff_Result_Dimension_Mismatch{a = {width = 100, height = 100}, b = {width = 50, height = 50}}),
	)
}

@(test)
port__diff__tests__test_aa_excluded_from_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	img1 := create_solid_image(10, 10, pack_pixel(100, 100, 100, 255))
	defer image_destroy(&img1)
	img2 := create_solid_image(10, 10, pack_pixel(100, 100, 100, 255))
	defer image_destroy(&img2)

	pixels := words(img2.data[:])
	pixels[0] = pack_pixel(100, 100, 104, 255)
	pixels[1] = pack_pixel(100, 101, 100, 255)

	options_no_aa := DIFF_OPTIONS_DEFAULT
	options_no_aa.antialiasing = true
	options_no_aa.threshold = 0.1

	result, err := diff(&img1, &img2, nil, &options_no_aa)
	testing.expect_value(t, err, nil)
	count, _ := diff_result_count(result)
	testing.expectf(t, count < 2, "AA pixels should be excluded from count, got %d", count)
}

@(test)
port__diff__tests__test_no_aa_vs_aa_difference :: proc(t: ^testing.T) {
	testkit.begin(t)
	img1 := create_solid_image(10, 10, pack_pixel(0, 0, 0, 255))
	defer image_destroy(&img1)
	img2 := create_solid_image(10, 10, pack_pixel(255, 255, 255, 255))
	defer image_destroy(&img2)

	options_with_aa := DIFF_OPTIONS_DEFAULT
	options_with_aa.antialiasing = false
	options_with_aa.threshold = 0.1

	options_without_aa := DIFF_OPTIONS_DEFAULT
	options_without_aa.antialiasing = true
	options_without_aa.threshold = 0.1

	result_with, err_with := diff(&img1, &img2, nil, &options_with_aa)
	testing.expect_value(t, err_with, nil)
	result_without, err_without := diff(&img1, &img2, nil, &options_without_aa)
	testing.expect_value(t, err_without, nil)

	count_with, _ := diff_result_count(result_with)
	count_without, _ := diff_result_count(result_without)
	// With the same threshold, antialiasing should not affect the diff count
	// (it only affects output coloring).
	testing.expect_value(t, count_with, count_without)
}

// The constants of the f32 kernels, bit for bit.
@(test)
port__diff__f32_constants_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	constants := [12]f32 {
		0.29889531,
		0.58662247,
		0.11448223,
		0.59597799,
		-0.2741761,
		-0.32180189,
		0.21147017,
		-0.52261711,
		0.31114694,
		0.5053,
		0.299,
		0.1957,
	}
	bits := [12]u32 {
		0x3e9908ce,
		0x3f162ce4,
		0x3dea75a9,
		0x3f189203,
		0xbe8c60cf,
		0xbea4c338,
		0x3e588ba3,
		0xbf05ca3c,
		0x3e9f4ea7,
		0x3f015b57,
		0x3e991687,
		0x3e486595,
	}
	for c, i in constants {
		testing.expect_value(t, transmute(u32)c, bits[i])
	}
	testing.expect_value(t, transmute(u32)(f32(1.0) / f32(255.0)), 0x3b808081)
}

// A buffer of another length is an error, not a crash.
@(test)
port__diff__invalid_data_size_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	img1 := create_solid_image(4, 4, pack_pixel(0, 0, 0, 255))
	defer image_destroy(&img1)
	img2 := create_solid_image(4, 4, pack_pixel(0, 0, 0, 255))
	defer image_destroy(&img2)
	resize(&img2.data, 10)
	options := DIFF_OPTIONS_DEFAULT
	_, err := diff(&img1, &img2, nil, &options)
	testing.expect_value(t, err, Diff_Error(Diff_Error_Invalid_Data_Size{expected = 64, actual = 10}))
}

// So is a size whose bytes no buffer can hold.
@(test)
port__diff__size_beyond_memory_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	img := Image {
		width  = max(u32),
		height = max(u32),
	}
	options := DIFF_OPTIONS_DEFAULT
	_, err := diff(&img, &img, nil, &options)
	testing.expect_value(t, err, Diff_Error(Diff_Error_Invalid_Data_Size{expected = max(int), actual = 0}))
}
