#version 450
layout(location = 0) out vec4 vColor;
void main() {
    // 6 vertices = 2 triangles:
    // Tri 0 (indices 0..2): z = 0.25 (near), covers [(-0.5,-0.5), (0.5,-0.5), (-0.5,0.5)] -> bottom-left/top-left in Vulkan NDC
    // Tri 1 (indices 3..5): z = 0.75 (far), full-screen triangle covering all [-1,1]x[-1,1]
    const vec3 pos[6] = vec3[6](
        vec3(-0.6, -0.6, 0.25),
        vec3( 0.6, -0.6, 0.25),
        vec3(-0.6,  0.6, 0.25),
        vec3(-1.0, -1.0, 0.75),
        vec3( 3.0, -1.0, 0.75),
        vec3(-1.0,  3.0, 0.75)
    );
    vec3 p = pos[gl_VertexIndex];
    gl_Position = vec4(p, 1.0);
    if (gl_VertexIndex < 3) {
        // Spatially varying color across pixels (detects any tiling/swizzle bug!)
        vColor = vec4((p.x + 1.0) * 0.5, (p.y + 1.0) * 0.5, 0.25, 1.0);
    } else {
        // Far triangle: distinct constant magenta-ish color, must lose depth test under Tri 0
        vColor = vec4(0.875, 0.125, 0.75, 1.0);
    }
}
