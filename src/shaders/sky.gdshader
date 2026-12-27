shader_type sky;

// Alpine Snowboard — 冬日晴空、薄卷云与柔和太阳光晕
uniform vec3 sun_dir = vec3(0.86, 0.48, 0.20);
uniform vec3 zenith_color : source_color = vec3(0.032, 0.11, 0.34);
uniform vec3 mid_color : source_color = vec3(0.115, 0.33, 0.69);
uniform vec3 horizon_color : source_color = vec3(0.58, 0.75, 0.92);
uniform vec3 sun_color : source_color = vec3(1.0, 0.87, 0.67);
uniform float cloud_amount = 0.45;
uniform float cloud_drift = 0.0012;
uniform float exposure = 1.0;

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

float fbm(vec2 p) {
	float s = 0.0;
	float a = 0.5;
	mat2 rot = mat2(vec2(0.80, 0.60), vec2(-0.60, 0.80));
	for (int i = 0; i < 5; i++) {
		s += a * vnoise(p);
		p = rot * p * 2.07 + vec2(13.7, 7.1);
		a *= 0.5;
	}
	return s;
}

void sky() {
	vec3 eye = normalize(EYEDIR);
	vec3 sd = normalize(sun_dir);
	float h = clamp(eye.y, 0.0, 1.0);
	float sun_cos = clamp(dot(eye, sd), 0.0, 1.0);
	float sun_az = clamp(dot(normalize(eye.xz + vec2(0.0001)), normalize(sd.xz + vec2(0.0001))), -1.0, 1.0) * 0.5 + 0.5;

	// 三段渐变：地平线 / 中空 / 天顶
	vec3 col = mix(horizon_color, mid_color, pow(h, 0.42));
	col = mix(col, zenith_color, pow(h, 1.1));
	// 接近地平线的大气薄雾（略暖、偏亮）
	float haze = exp(-h * 8.5);
	col = mix(col, vec3(0.78, 0.86, 0.94) + sun_color * 0.08 * sun_az, haze * 0.36);

	// 高空薄卷云：投影到穹顶平面并做域扭曲
	if (eye.y > 0.015) {
		vec2 cp = eye.xz / (eye.y + 0.16);
		cp *= 1.35;
		float t = TIME * cloud_drift;
		vec2 warp = vec2(fbm(cp * 0.55 + vec2(t, 1.3)), fbm(cp * 0.55 + vec2(5.7, -t)));
		vec2 cuv = cp * vec2(0.80, 1.65) + warp * vec2(1.15, 0.55) + vec2(t * 0.8, 0.0);
		float n1 = fbm(cuv * 1.25 + vec2(2.1, 4.4));
		float n2 = fbm(cuv * 3.6 + vec2(-1.7, 0.8));
		float streak = smoothstep(0.52, 0.80, n1) * (0.55 + 0.45 * n2);
		// 让云更靠近中高空，地平线附近淡出
		float cloud_band = smoothstep(0.02, 0.22, eye.y) * (1.0 - smoothstep(0.82, 1.0, eye.y) * 0.35);
		float cover = clamp(streak * cloud_amount * 1.9 * cloud_band, 0.0, 1.0);
		vec3 cloud_col = mix(vec3(0.91, 0.94, 0.98), vec3(1.0, 0.96, 0.90), pow(sun_cos, 5.0) * 0.65 + sun_az * 0.12);
		// 背光侧云底略灰蓝
		cloud_col = mix(cloud_col * vec3(0.80, 0.86, 0.95), cloud_col, smoothstep(0.40, 0.78, n1));
		col = mix(col, cloud_col, cover * 0.62);
	}

	// 太阳光晕与日轮
	col += sun_color * pow(sun_cos, 10.0) * 0.12;
	col += sun_color * pow(sun_cos, 60.0) * 0.30;
	col += vec3(1.0, 0.92, 0.78) * pow(sun_cos, 1300.0) * 7.0;

	// 地平线以下：大气映照的浅蓝灰，与远山雾气融合
	if (eye.y < 0.0) {
		float below = smoothstep(0.0, -0.22, eye.y);
		col = mix(col, vec3(0.78, 0.84, 0.90), clamp(below * 0.9 + 0.22, 0.0, 1.0) * 0.72);
	}

	COLOR = col * exposure;
}
