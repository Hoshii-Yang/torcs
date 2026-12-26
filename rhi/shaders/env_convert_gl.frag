#version 450 core
// Env_Convert fragment shader (GL): face atlas -> equirect env map.
// Vulkan twin env_convert.frag (only polar and atlas_v differ in sign).
in vec2 v_uv;
uniform sampler2D u_tex; // face atlas (unit 0)
uniform sampler2D u_env; // baked env (unit 3)
uniform vec4 u_mat_amb;  // x = exposure
out vec4 frag;
const float PI = 3.14159265358979323846;
void main() {
	float az = v_uv.x * PI;
	// FBO v=0 row = zenith, quad uv.y=-1 writes v=0.
	float polar = (0.5 + 0.5 * v_uv.y) * PI;
	vec3 dir = vec3(sin(polar) * cos(az), sin(polar) * sin(az), cos(polar));
	vec3 F;
	vec2 cell;
	if (abs(dir.x) >= abs(dir.y)) {
		F = vec3(sign(dir.x), 0.0, 0.0);
		cell = dir.x > 0.0 ? vec2(0.0, 0.0) : vec2(1.0, 0.0);
	} else {
		F = vec3(0.0, sign(dir.y), 0.0);
		cell = dir.y > 0.0 ? vec2(0.0, 1.0) : vec2(1.0, 1.0);
	}
	vec3 S = cross(F, vec3(0.0, 0.0, 1.0));
	vec2 ndc = vec2(dot(dir, S), dir.z) / max(dot(dir, F), 1e-4);
	vec2 fuv = clamp(ndc * 0.5 + 0.5, 0.002, 0.998);
	float atlas_u = (cell.x + fuv.x) * 0.5;
	float atlas_v = ((1.0 - cell.y) + fuv.y) * 0.5;
	vec3 dyn = texture(u_tex, vec2(atlas_u, atlas_v)).rgb * u_mat_amb.x;
	vec3 baked = texture(u_env, vec2(az / (2.0 * PI) + 0.5, polar / PI)).rgb;
	float t = smoothstep(0.55, 0.85, abs(dir.z));
	frag = vec4(mix(dyn, baked, t), 1.0);
}
