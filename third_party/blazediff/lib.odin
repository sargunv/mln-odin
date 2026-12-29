// Package mln_third_party_blazediff compares images as the blazediff crate 8.1.3
// (MIT license) does: by pixelmatch's YIQ distance, with anti-aliasing
// detection.
//
// - `diff`: how many pixels of two RGBA8 images differ by more than a
//   threshold, leaving out the ones that look like anti-aliasing, with an
//   optional output image of the differences over a faded copy of the first.
// - `is_antialiased`, and the YIQ math (`color_delta`, `brightness_delta`,
//   `threshold_to_max_delta`).
//
// Counts and output pixels are those of the crate's aarch64 build, on every
// target (diff.odin says how). The crate's OKLab metric, masks, diff regions,
// image files and command line are left out.
package mln_third_party_blazediff
