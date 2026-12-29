package mln_third_party_glam

// Creates a perspective projection matrix for use with OpenGL, as
// `gluPerspective` does. Expects right-handed Y-up view space input. Outputs
// NDC with Z in [-1, 1] and Y-up.
@(require_results)
opengl_perspective :: proc "contextless" (vertical_fov, aspect_ratio, near, far: f64) -> matrix[4, 4]f64 {
	return perspective(true, false, false, vertical_fov, aspect_ratio, near, far)
}

// Creates an orthographic projection matrix for use with OpenGL, as `glOrtho`
// does. Expects right-handed Y-up view space input. Outputs NDC with Z in [-1,
// 1] and Y-up.
@(require_results)
opengl_orthographic :: proc "contextless" (left, right, bottom, top, near, far: f64) -> matrix[4, 4]f64 {
	return orthographic(true, false, false, left, right, bottom, top, near, far)
}
