package mln_engine

// Directional shadow mapping driven by `light.shadow-intensity` and
// `light.position`.
//
// Shadow rendering is layer-agnostic:
// 1. Layers report `Evaluation.casts_shadow` so the engine knows before
//    `prepare` whether to allocate and fit the frame's shadow map
//    (`Shadow_Pass`).
// 2. During `prepare`, layers read `Layer_Frame.shadow` (`Frame_Shadow`) to
//    push shadow casters into `draws_shadow` and bind `SHADOW_MAP` + receiver
//    matrices on shadow-receiving draws.
// 3. Before the main render pass, the engine renders all layers' shadow groups
//    into one `Depth16_Unorm` atlas. The left square resolves nearby buildings.
//    Pitched views and tall scenes add a smaller square that covers three times
//    the width, with an overlapping transition. Receivers use a single
//    comparison sampler for both.
// 4. Ground surfaces receive shadows either via `Ground_Shadow_Pass` (flat
//    Mercator and globe) or directly inside the `programs_terrain` fragment
//    shader.
