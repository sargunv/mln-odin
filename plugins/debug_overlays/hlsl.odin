package mln_plugins_debug_overlays

// The HLSL of the plugin's program.

// What both stages read.
@(private)
HLSL_SHARED :: `
struct Varyings {
    float4 position : SV_Position;
    float4 color : TEXCOORD0;
};
`

@(private)
HLSL_VERTEX ::
	`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;
` +
	"    // `units_to_pixels` is half the view's size in logical pixels, its y\n" +
	`    // negated: down the view is down clip space.
    output.position = float4(input.a_pos / paintParams.units_to_pixels + float2(-1.0, 1.0), 0.0, 1.0);
    output.color = input.a_color;
    return output;
}
`

@(private)
HLSL_FRAGMENT :: `
float4 main(Varyings input) : SV_Target {
    return input.color;
}
`
