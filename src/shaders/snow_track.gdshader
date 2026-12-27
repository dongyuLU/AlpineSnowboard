shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

uniform vec3 track_color : source_color = vec3(0.29, 0.41, 0.57);
uniform float opacity = 0.62;

varying float v_alpha;

void vertex() {
	v_alpha = UV.y;
}

void fragment() {
	float edge = smoothstep(0.0, 0.34, UV.x) * (1.0 - smoothstep(0.66, 1.0, UV.x));
	// 中央压痕略深，两侧柔和过渡
	float core = 1.0 - smoothstep(0.0, 0.22, abs(UV.x - 0.5));
	ALBEDO = track_color * (0.88 + 0.12 * core);
	ALPHA = clamp(edge * v_alpha * opacity, 0.0, 1.0);
}
