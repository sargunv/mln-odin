package mln_third_party_blazediff

// An RGBA8 image: `width * height` pixels of 4 bytes, row by row.
Image :: struct {
	data:   [dynamic]u8, // Owned.
	width:  u32,
	height: u32,
}

// A transparent black image in memory from `allocator`; free with
// `image_destroy`.
image_make :: proc(width, height: u32, allocator := context.allocator) -> Image {
	return {data = make([dynamic]u8, rgba_len(width, height), allocator), width = width, height = height}
}

// The length of the bytes of a `width` by `height` image, or the largest `int`
// if they are more.
@(private)
rgba_len :: proc "contextless" (width, height: u32) -> int {
	if pixels := u64(width) * u64(height); pixels <= u64(max(int)) / 4 {
		return int(pixels * 4)
	}
	return max(int)
}

// Frees the image's pixels.
image_destroy :: proc(img: ^Image) {
	delete(img.data)
	img^ = {}
}

// Borrowed RGBA pixels as native-endian words.
@(private)
Px :: struct {
	data:   []u32, // Borrowed: valid until the diff returns.
	width:  u32,
	height: u32,
}

// What the output shows under the diff pixels.
Background :: enum {
	// A faded gray copy of the first image.
	Faded,
	// Nothing: unchanged pixels stay transparent.
	Transparent,
}

// How the diff output is drawn. Has no effect on the count.
Render_Options :: struct {
	// Opacity of the faded background (0.0-1.0).
	alpha:          f64,
	diff_color:     [3]u8,
	// Color for pixels that get darker in the second image. Defaults to `diff_color`.
	diff_color_alt: Maybe([3]u8),
	// Color for detected anti-aliased pixels.
	aa_color:       [3]u8,
	background:     Background,
}

RENDER_OPTIONS_DEFAULT :: Render_Options {
	alpha      = 0.1,
	diff_color = {255, 0, 0},
	aa_color   = {255, 255, 0},
	background = .Faded,
}

// The options of a diff.
Diff_Options :: struct {
	// Color difference threshold (0.0-1.0). Lower is stricter.
	threshold:    f64,
	// Detect anti-aliased pixels and leave them out of the count.
	antialiasing: bool,
	render:       Render_Options,
}

DIFF_OPTIONS_DEFAULT :: Diff_Options {
	threshold    = 0.1,
	antialiasing = true,
	render       = RENDER_OPTIONS_DEFAULT,
}

Size :: struct {
	width:  u32,
	height: u32,
}

Diff_Result :: union #no_nil {
	Diff_Result_Compared,
	Diff_Result_Dimension_Mismatch,
}

Diff_Result_Compared :: struct {
	// Pixels that differ beyond `threshold`, after the AA exclusion.
	count:      u32,
	// `count` as a percentage of all pixels.
	percentage: f64,
	// True when `count` is 0.
	identical:  bool,
}

Diff_Result_Dimension_Mismatch :: struct {
	a: Size,
	b: Size,
}

@(private)
diff_result_compared :: proc "contextless" (count: u32, total_pixels: u32) -> Diff_Result {
	percentage := 100.0 * f64(count) / f64(total_pixels) if total_pixels > 0 else 0.0
	return Diff_Result_Compared{count = count, percentage = percentage, identical = count == 0}
}

// The diff count, or `ok = false` for a dimension mismatch.
diff_result_count :: proc "contextless" (result: Diff_Result) -> (count: u32, ok: bool) {
	compared := result.(Diff_Result_Compared) or_return
	return compared.count, true
}

// True for a comparison with no diff pixels.
diff_result_is_identical :: proc "contextless" (result: Diff_Result) -> bool {
	compared := result.(Diff_Result_Compared) or_return
	return compared.identical
}

// An error of `diff`: nil is success.
Diff_Error :: union {
	Diff_Error_Invalid_Data_Size,
}

Diff_Error_Invalid_Data_Size :: struct {
	expected: int,
	actual:   int,
}
