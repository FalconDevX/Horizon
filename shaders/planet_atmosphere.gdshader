shader_type canvas_item;
render_mode unshaded;

uniform vec4 atmosphere_color : source_color = vec4(0.45, 0.7, 0.9, 0.2);
uniform vec2 light_direction = vec2(-0.7, -0.45);
uniform float planet_ratio : hint_range(0.5, 0.95) = 0.82;

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0 || r < planet_ratio * 0.965) {
		discard;
	}
	float shell = clamp((r - planet_ratio) / max(1.0 - planet_ratio, 0.001), 0.0, 1.0);
	float inner_softness = smoothstep(planet_ratio * 0.965, planet_ratio * 1.015, r);
	float outer_falloff = pow(1.0 - shell, 2.25);
	vec2 radial = p / max(r, 0.0001);
	float facing = dot(radial, normalize(light_direction)) * 0.5 + 0.5;
	float illumination = mix(0.32, 1.0, smoothstep(0.0, 1.0, facing));
	float alpha = atmosphere_color.a * 2.15 * inner_softness * outer_falloff * illumination;
	COLOR = vec4(atmosphere_color.rgb, clamp(alpha, 0.0, 0.72));
}
