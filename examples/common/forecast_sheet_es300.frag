// naga's translation of the sheet's WGSL shader, from
// examples/common/src/lab/probes/forecast/sheet.wgsl as examples/common/build.rs
// runs it, without its `#version` line and with the time in a uniform block, which
// OpenGL ES 3.00 and OpenGL 3.30 both read. To make it again:
//     cargo build -p mln-rs-example-common --features gl
// and edit the build's out/forecast_sheet_es300.frag so.
precision highp float;
precision highp int;

const float TAU = 6.2831855;
const float AA = 0.025;
const uint F_SUN = 1u;
const uint F_MOON = 2u;
const uint F_BACK = 4u;
const uint F_BACK_CLOUD = 8u;
const uint F_CLOUD = 16u;
const uint F_DARK = 32u;
const uint F_RAIN = 64u;
const uint F_DRIZZLE = 128u;
const uint F_SNOW = 256u;
const uint F_HAIL = 512u;
const uint F_BOLT = 1024u;
const uint F_FOG = 2048u;

layout(std140) uniform Immediates { vec4 _immediates_binding_fs; };

layout(location = 0) out vec4 _fs2p_location0;

uint icon_flags(uint idx) {
    switch(idx) {
        case 0u: {
            return F_SUN;
        }
        case 1u: {
            return F_MOON;
        }
        case 2u: {
            return 21u;
        }
        case 3u: {
            return 22u;
        }
        case 4u: {
            return 24u;
        }
        case 5u: {
            return 40u;
        }
        case 6u: {
            return 2064u;
        }
        case 7u: {
            return 144u;
        }
        case 8u: {
            return 80u;
        }
        case 9u: {
            return 336u;
        }
        case 10u: {
            return 272u;
        }
        case 11u: {
            return 1056u;
        }
        case 12u: {
            return 1120u;
        }
        case 13u: {
            return 544u;
        }
        case 14u: {
            return 85u;
        }
        case 15u: {
            return 86u;
        }
        case 16u: {
            return 277u;
        }
        case 17u: {
            return 278u;
        }
        default: {
            return 0u;
        }
    }
}

vec4 over(vec4 bg, vec3 rgb, float a) {
    vec4 fg = vec4((rgb * a), a);
    return (fg + (bg * (1.0 - a)));
}

float cov(float d) {
    return (1.0 - smoothstep(-0.025, AA, d));
}

float sd_seg(vec2 p, vec2 a_1, vec2 b) {
    vec2 pa = (p - a_1);
    vec2 ba = (b - a_1);
    float h = clamp((dot(pa, ba) / dot(ba, ba)), 0.0, 1.0);
    return length((pa - (ba * h)));
}

float sd_cloud(vec2 p_1) {
    float d1_ = (length((p_1 - vec2(-0.26, 0.06))) - 0.21);
    float d2_ = (length((p_1 - vec2(-0.04, -0.07))) - 0.27);
    float d3_ = (length((p_1 - vec2(0.24, 0.02))) - 0.22);
    vec2 q = (abs((p_1 - vec2(0.0, 0.13))) - vec2(0.26, 0.13));
    float d4_ = (length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0));
    return min(min(d1_, d2_), min(d3_, d4_));
}

vec4 layer_sun(vec4 bg_1, vec2 p_2, float t, float r) {
    vec4 c = vec4(0.0);
    float d_1 = length(p_2);
    float ang = (atan(p_2.y, p_2.x) + (t * 0.55));
    float rays = ((pow((0.5 + (0.5 * cos((ang * 8.0)))), 4.0) * smoothstep((r * 1.95), (r * 1.12), d_1)) * smoothstep((r * 0.92), (r * 1.18), d_1));
    vec4 _e38 = over(bg_1, vec3(1.0, 0.8, 0.22), (rays * 0.85));
    c = _e38;
    vec3 core = mix(vec3(1.0, 0.9, 0.34), vec3(0.99, 0.6, 0.12), clamp((d_1 / r), 0.0, 1.0));
    vec4 _e53 = c;
    float _e55 = cov((d_1 - r));
    vec4 _e56 = over(_e53, core, _e55);
    return _e56;
}

vec4 layer_moon(vec4 bg_2, vec2 p_3, float t_1, float r_1) {
    vec4 c_1 = vec4(0.0);
    float d_2 = max((length(p_3) - r_1), -((length((p_3 - vec2((r_1 * 0.44), (-(r_1) * 0.2)))) - (r_1 * 0.84))));
    vec3 shade = mix(vec3(1.0, 0.95, 0.76), vec3(0.9, 0.78, 0.46), clamp(((p_3.x + r_1) / (2.0 * r_1)), 0.0, 1.0));
    float _e36 = cov(d_2);
    vec4 _e37 = over(bg_2, shade, _e36);
    c_1 = _e37;
    vec2 sp = (p_3 - vec2((r_1 * 0.85), (-(r_1) * 0.62)));
    float tw = (0.6 + (0.4 * sin((t_1 * 2.6))));
    vec4 _e53 = c_1;
    float _e62 = cov((length(sp) - (0.055 * tw)));
    vec4 _e64 = over(_e53, vec3(1.0, 0.98, 0.86), (_e62 * tw));
    return _e64;
}

vec4 layer_cloud(vec4 bg_3, vec2 p_4, bool dark) {
    vec4 c_2 = vec4(0.0);
    float _e3 = sd_cloud(p_4);
    vec3 top = (dark ? vec3(0.54, 0.6, 0.68) : vec3(0.97, 0.98, 1.0));
    vec3 bot = (dark ? vec3(0.34, 0.39, 0.47) : vec3(0.76, 0.82, 0.9));
    vec3 rim = (dark ? vec3(0.24, 0.28, 0.35) : vec3(0.56, 0.64, 0.74));
    vec3 shade_1 = mix(top, bot, clamp(((p_4.y + 0.28) / 0.54), 0.0, 1.0));
    float _e42 = cov((_e3 - 0.025));
    vec4 _e45 = over(bg_3, rim, (_e42 * 0.55));
    c_2 = _e45;
    vec4 _e47 = c_2;
    float _e48 = cov(_e3);
    vec4 _e49 = over(_e47, shade_1, _e48);
    return _e49;
}

vec4 layer_precip(vec4 bg_4, vec2 p_5, float t_2, uint flags) {
    vec4 c_3 = vec4(0.0);
    int i = 0;
    int i_1 = 0;
    c_3 = bg_4;
    if (((flags & 192u) != 0u)) {
        bool light = ((flags & F_DRIZZLE) != 0u);
        int n = (light ? 2 : 3);
        bool loop_init = true;
        while(true) {
            if (!loop_init) {
                int _e67 = i;
                i = (_e67 + 1);
            }
            loop_init = false;
            int _e18 = i;
            if ((_e18 < n)) {
            } else {
                break;
            }
            {
                int _e20 = i;
                float fi = float(_e20);
                float cyc = fract(((t_2 * (light ? 1.05 : 1.45)) + (fi * 0.37)));
                vec2 a_2 = vec2(((fi - (0.5 * float((n - 1)))) * 0.3), (0.24 + (cyc * 0.48)));
                float _e47 = sd_seg(p_5, a_2, (a_2 + vec2(-0.07, 0.17)));
                float fade = (smoothstep(0.0, 0.16, cyc) * smoothstep(1.0, 0.78, cyc));
                vec4 _e55 = c_3;
                float _e64 = cov((_e47 - (light ? 0.026 : 0.036)));
                vec4 _e66 = over(_e55, vec3(0.3, 0.68, 0.98), (_e64 * fade));
                c_3 = _e66;
            }
        }
    }
    if (((flags & 768u) != 0u)) {
        bool hail = ((flags & F_HAIL) != 0u);
        bool loop_init_1 = true;
        while(true) {
            if (!loop_init_1) {
                int _e141 = i_1;
                i_1 = (_e141 + 1);
            }
            loop_init_1 = false;
            int _e80 = i_1;
            if ((_e80 < 3)) {
            } else {
                break;
            }
            {
                int _e83 = i_1;
                float fi_1 = float(_e83);
                float cyc_1 = fract((((t_2 * (hail ? 1.55 : 0.75)) + (fi_1 * 0.33)) + 0.15));
                float sway = (hail ? 0.0 : (sin(((t_2 * 2.2) + (fi_1 * 2.1))) * 0.06));
                vec2 ctr = vec2((((fi_1 - 1.0) * 0.28) + sway), (0.26 + (cyc_1 * 0.52)));
                float fade_1 = (smoothstep(0.0, 0.16, cyc_1) * smoothstep(1.0, 0.78, cyc_1));
                vec3 col_1 = (hail ? vec3(0.76, 0.88, 0.98) : vec3(0.9, 0.96, 1.0));
                vec4 _e131 = c_3;
                float _e138 = cov((length((p_5 - ctr)) - (hail ? 0.055 : 0.062)));
                vec4 _e140 = over(_e131, col_1, (_e138 * fade_1));
                c_3 = _e140;
            }
        }
    }
    vec4 _e144 = c_3;
    return _e144;
}

float wave_band(vec2 uv, float y0_, float amp, float phase) {
    float curve = ((y0_ + (sin(((uv.x * TAU) + phase)) * amp)) + (sin((((uv.x * TAU) * 2.0) - (phase * 0.7))) * (amp * 0.28)));
    float dy = (fract(((uv.y - curve) + 0.5)) - 0.5);
    float crest = exp(-(pow((dy / 0.042), 2.0)));
    float sheen = (0.55 + (0.45 * sin((((uv.x * TAU) + (phase * 1.3)) + (y0_ * TAU)))));
    return (crest * sheen);
}

vec4 shade_ocean(vec2 uv_1, float t_3) {
    vec3 col = vec3(0.0);
    float phase_1 = (t_3 * 0.9);
    float body = (0.5 + (0.5 * sin((((uv_1.y * TAU) * 2.0) + (sin(((uv_1.x * TAU) + (phase_1 * 0.6))) * 0.55)))));
    float _e26 = wave_band(uv_1, 0.22, 0.045, phase_1);
    float _e39 = wave_band(vec2(fract((uv_1.x + 0.5)), uv_1.y), 0.72, 0.04, ((phase_1 * 1.15) + 1.8));
    float crest_1 = clamp((_e26 + (_e39 * 0.85)), 0.0, 1.0);
    col = mix(vec3(0.055, 0.105, 0.165), vec3(0.085, 0.155, 0.235), body);
    vec3 _e56 = col;
    col = mix(_e56, vec3(0.2, 0.38, 0.54), (crest_1 * 0.55));
    vec3 _e64 = col;
    return vec4(_e64, 1.0);
}

vec4 shade_sheet(vec2 px, float t_4) {
    vec4 c_4 = vec4(0.0);
    int i_2 = 0;
    uint col_2 = uint((px.x / 128.0));
    uint row = uint((px.y / 128.0));
    uint idx_1 = ((row * 5u) + col_2);
    vec2 uv_2 = fract((px / vec2(128.0)));
    if ((idx_1 == 18u)) {
        vec4 _e19 = shade_ocean(uv_2, t_4);
        return _e19;
    }
    uint _e20 = icon_flags(idx_1);
    if ((_e20 == 0u)) {
        return vec4(0.0);
    }
    vec2 p_6 = ((uv_2 * 2.0) - vec2(1.0));
    float drift = (sin((t_4 * 1.1)) * 0.04);
    bool has_cloud = ((_e20 & 48u) != 0u);
    if (((_e20 & F_SUN) != 0u)) {
        vec2 off = (((_e20 & F_BACK) != 0u) ? vec2(0.24, -0.22) : vec2(0.0));
        vec4 _e56 = c_4;
        vec4 _e65 = layer_sun(_e56, (p_6 - off), t_4, (((_e20 & F_BACK) != 0u) ? 0.28 : 0.38));
        c_4 = _e65;
    }
    if (((_e20 & F_MOON) != 0u)) {
        vec2 off_1 = (((_e20 & F_BACK) != 0u) ? vec2(0.24, -0.22) : vec2(0.0));
        vec4 _e80 = c_4;
        vec4 _e89 = layer_moon(_e80, (p_6 - off_1), t_4, (((_e20 & F_BACK) != 0u) ? 0.3 : 0.42));
        c_4 = _e89;
    }
    if (((_e20 & F_BACK_CLOUD) != 0u)) {
        vec4 _e94 = c_4;
        vec4 _e106 = layer_cloud(_e94, ((p_6 - vec2((0.18 - drift), -0.18)) * 1.25), ((_e20 & F_DARK) != 0u));
        c_4 = _e106;
    }
    if (((_e20 & F_BOLT) != 0u)) {
        float flash = (0.65 + (0.35 * sin((t_4 * 5.2))));
        float _e124 = sd_seg(p_6, vec2(0.05, 0.14), vec2(-0.1, 0.44));
        float _e131 = sd_seg(p_6, vec2(-0.1, 0.44), vec2(0.06, 0.44));
        float _e138 = sd_seg(p_6, vec2(0.06, 0.44), vec2(-0.08, 0.78));
        vec4 _e139 = c_4;
        float _e148 = cov((min(min(_e124, _e131), _e138) - 0.055));
        vec4 _e150 = over(_e139, vec3(1.0, 0.88, 0.24), (_e148 * flash));
        c_4 = _e150;
    }
    vec4 _e151 = c_4;
    vec4 _e152 = layer_precip(_e151, p_6, t_4, _e20);
    c_4 = _e152;
    if (has_cloud) {
        float cy = (((_e20 & 4032u) != 0u) ? -0.06 : 0.06);
        vec4 _e160 = c_4;
        vec4 _e167 = layer_cloud(_e160, (p_6 - vec2(drift, cy)), ((_e20 & F_DARK) != 0u));
        c_4 = _e167;
    }
    if (((_e20 & F_FOG) != 0u)) {
        bool loop_init_2 = true;
        while(true) {
            if (!loop_init_2) {
                int _e209 = i_2;
                i_2 = (_e209 + 1);
            }
            loop_init_2 = false;
            int _e174 = i_2;
            if ((_e174 < 3)) {
            } else {
                break;
            }
            {
                int _e177 = i_2;
                float fi_2 = float(_e177);
                float y = (0.32 + (fi_2 * 0.17));
                float dx = (sin(((t_4 * 0.9) + (fi_2 * 1.4))) * 0.09);
                float _e197 = sd_seg(p_6, vec2((-0.46 + dx), y), vec2((0.46 + dx), y));
                float d_3 = (_e197 - 0.042);
                vec4 _e200 = c_4;
                float _e205 = cov(d_3);
                vec4 _e208 = over(_e200, vec3(0.84, 0.89, 0.94), (_e205 * 0.75));
                c_4 = _e208;
            }
        }
    }
    vec4 _e212 = c_4;
    return _e212;
}

void main() {
    vec4 pos = gl_FragCoord;
    float _e4 = _immediates_binding_fs.x;
    vec4 _e5 = shade_sheet(pos.xy, _e4);
    _fs2p_location0 = _e5;
    return;
}

