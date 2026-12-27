shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

// Alpine Snowboard — 雪面 / 压雪道 / 岩壁 融合地形着色器
// 世界坐标直接驱动纹理；无需 UV/切线。雪道压雪信息来自 terrain_mask：
// R = 压雪强度, G = 雪道流向角, B = 强制岩石偏置。

uniform sampler2D snow_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D snow_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D snow_rough : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D groomed_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D groomed_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D groomed_rough : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_rough : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D terrain_mask : hint_default_black, filter_linear, repeat_disable;

uniform float half_size = 2048.0;
uniform vec3 snow_tint : source_color = vec3(0.94, 0.97, 1.0);
uniform vec3 groom_tint : source_color = vec3(0.98, 0.99, 1.0);
uniform vec3 rock_tint : source_color = vec3(0.82, 0.87, 0.93);
uniform float snow_brightness = 1.0;
uniform float normal_strength = 0.72;
uniform float debug_view = 0.0;

varying vec3 v_wpos;
varying vec3 v_wn;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash12(i);
	float b = hash12(i + vec2(1.0, 0.0));
	float c = hash12(i + vec2(0.0, 1.0));
	float d = hash12(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float fbm2(vec2 p) {
	float s = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		s += a * vnoise(p);
		p = p * 2.03 + vec2(17.1, 3.7);
		a *= 0.5;
	}
	return s;
}

void vertex() {
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_wn = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec2 w = v_wpos.xz;
	vec3 n = normalize(v_wn);
	float inside = step(abs(w.x), 2040.0) * step(abs(w.y), 2040.0);
	vec4 mk = texture(terrain_mask, (w + vec2(half_size)) / (2.0 * half_size));
	float groom = smoothstep(0.28, 0.86, mk.r) * inside;
	float flow = mk.g * 6.2831853;
	vec2 tdir = vec2(cos(flow), sin(flow));
	vec2 sdir = vec2(-tdir.y, tdir.x);
	float rock_bias = mk.b * inside;

	// --- 压雪灯芯绒 UV：U 横跨沟槽，V 沿雪道流向 ---
	vec2 guv = vec2(dot(w, sdir) / 3.35, dot(w, tdir) / 4.6);
	vec2 guv_far = guv * vec2(0.72, 0.81) + vec2(0.31, 0.57);
	vec3 g_alb = texture(groomed_albedo, guv).rgb;
	g_alb = mix(g_alb, texture(groomed_albedo, guv_far).rgb, 0.18);
	vec3 g_nm = texture(groomed_normal, guv).xyz * 2.0 - 1.0;
	float g_rough = texture(groomed_rough, guv * vec2(1.0, 0.75)).r;

	// --- 自然积雪：双层采样破除重复感 ---
	vec2 suv_a = w * 0.058;
	vec2 suv_b = w * 0.163 + vec2(0.37, 0.19);
	vec3 s_alb = mix(texture(snow_albedo, suv_a).rgb, texture(snow_albedo, suv_b).rgb, 0.32);
	vec2 suv_c = w * 0.37 + vec2(0.12, 0.44);
	s_alb = mix(s_alb, texture(snow_albedo, suv_c).rgb, 0.16);
	vec3 s_nm = texture(snow_normal, w * 0.185).xyz * 2.0 - 1.0;
	vec3 s_nm2 = texture(snow_normal, w * 0.071 + vec2(0.3, 0.6)).xyz * 2.0 - 1.0;
	float s_rough = texture(snow_rough, w * 0.17).r;

	// --- 大尺度风蚀与颜色变化 ---
	float macro = fbm2(w * 0.0036 + vec2(2.7, 5.1));
	float macro2 = fbm2(w * 0.015 + vec2(11.3, 4.8));
	float macro3 = vnoise(w * 0.0019 + vec2(8.2, 1.4));
	float drift = smoothstep(0.35, 0.72, macro) * (1.0 - groom);

	vec3 snow_col = s_alb * snow_tint * snow_brightness;
	snow_col *= 0.90 + 0.14 * macro + 0.05 * (macro2 - 0.5);
	// 风积雪较亮的粉雪带，阴影里保留冷蓝
	snow_col = mix(snow_col, snow_col * vec3(1.02, 1.025, 1.045), drift * 0.55);

	vec3 groom_col = g_alb * groom_tint * 0.995;
	groom_col *= 0.94 + 0.07 * macro2;
	vec3 base_col = mix(snow_col, groom_col, groom);

	// --- 岩石：坡度 + 海拔 + 岩壁偏置 + 噪声 ---
	float slope = 1.0 - clamp(n.y, 0.0, 1.0);
	float high_band = smoothstep(2380.0, 2780.0, v_wpos.y);
	float rock_noise = fbm2(w * 0.026 + vec2(7.3, 2.1));
	float rock_signal = slope + (rock_noise - 0.5) * 0.15 + rock_bias * 0.78 + high_band * 0.055;
	float rock_amt = smoothstep(0.235, 0.405, rock_signal);
	// 压雪道上不出现岩石；自然积雪覆盖的缓坡与山顶也保持雪面
	rock_amt *= (1.0 - groom * 0.985);
	rock_amt *= smoothstep(0.12, 0.30, slope + rock_bias * 0.55 + high_band * 0.06);

	vec3 bw = pow(abs(n), vec3(5.0));
	bw /= max(bw.x + bw.y + bw.z, 0.0001);
	vec2 ruv_x = vec2(w.y, v_wpos.y) * 0.057;
	vec2 ruv_y = vec2(w.x, v_wpos.y) * 0.057;
	vec2 ruv_z = w * 0.057;
	vec3 rock_c = texture(rock_albedo, ruv_x + vec2(0.13, 0.3)).rgb * bw.x
		+ texture(rock_albedo, ruv_y + vec2(0.4, 0.1)).rgb * bw.y
		+ texture(rock_albedo, ruv_z + vec2(0.2, 0.7)).rgb * bw.z;
	vec3 rock_d = texture(rock_albedo, ruv_z * 2.7 + vec2(0.37, 0.12)).rgb * bw.y
		+ texture(rock_albedo, ruv_x * 2.7 + vec2(0.11, 0.47)).rgb * bw.x
		+ texture(rock_albedo, ruv_y * 2.7).rgb * bw.z;
	rock_c = mix(rock_c, rock_d, 0.28);
	rock_c *= rock_tint * (0.86 + 0.28 * macro2);
	float r_rough = texture(rock_rough, ruv_z * 1.25).r;

	// 岩壁表面积雪：凹陷或较缓的凸台留雪
	float ledge = smoothstep(0.32, 0.12, rock_signal + (macro2 - 0.5) * 0.16);
	float rock_final = clamp(rock_amt * (1.0 - ledge * 0.55), 0.0, 1.0);

	ALBEDO = mix(base_col, rock_c, rock_final);
	float rough = mix(mix(s_rough, g_rough, groom), r_rough, rock_final);
	// 压雪雪面在低粗糙度区域有柔和反光
	rough = clamp(rough, 0.24, 0.98);
	// 阳光下细碎雪晶反光
	float cam_dist = length(CAMERA_POSITION_WORLD - v_wpos);
	float near_fade = 1.0 - smoothstep(16.0, 80.0, cam_dist);
	float glint = step(0.9935, hash12(floor(w * 19.0) + floor(n.xz * 4.0)));
	glint *= (1.0 - rock_final) * (1.0 - groom * 0.45);
	glint *= near_fade;
	ROUGHNESS = mix(rough, 0.19, glint * 0.72);
	SPECULAR = mix(0.44, 0.30, rock_final);
	METALLIC = 0.0;

	// --- 法线扰动（世界空间手工混合，再转视图空间）---
	float snow_far_fade = 1.0 - smoothstep(25.0, 110.0, cam_dist) * 0.72;
	float gro_near_fade = 1.0 - smoothstep(28.0, 105.0, cam_dist) * 0.82;
	vec2 snow_pert = (s_nm.xy * 0.62 + s_nm2.xy * 0.42) * normal_strength * snow_far_fade;
	vec2 gro_pert = (sdir * g_nm.x + tdir * g_nm.y) * 0.86 * normal_strength * gro_near_fade;
	n.xz += snow_pert * (1.0 - groom) + gro_pert * groom;
	// 岩石使用少量三平面法线细节
	vec3 r_nm = texture(rock_normal, ruv_z * 1.9).xyz * 2.0 - 1.0;
	float rock_ok = rock_final;
	n.xz += r_nm.xy * vec2(0.42) * rock_ok;
	n = normalize(n);
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);

	if (debug_view > 0.5) {
		ALBEDO = mix(vec3(0.18, 0.42, 0.72), vec3(1.0), groom);
		ROUGHNESS = 0.6;
	}
}
