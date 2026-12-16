#include <metal_stdlib>
using namespace metal;
// Foca original de Narval, modelada con distancias (SDF). accion 0: escucha y aplaude; 1: nada con un pez; 2: cuerpo entero; 3: icono, solo la cabeza.
struct U { float t; int action; float2 size; };
struct Hit { float d; int m; float3 q; };
constant float TAU = 6.2831853;
static float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * 0.25; }
static float ell(float3 p, float3 r) { float a = length(p / r), b = length(p / (r * r)); return a * (a - 1.0) / max(b, 1e-4); }
static float cap(float3 p, float3 a, float3 b, float r1, float r2) { float3 u = p - a, v = b - a; float h = clamp(dot(u, v) / dot(v, v), 0.0, 1.0); return length(u - v * h) - mix(r1, r2, h); }
static float2 rot(float2 p, float a) { float c = cos(a), s = sin(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }
static void put(thread Hit &h, float d, int m, float3 q) { if (d < h.d) { h.d = d; h.m = m; h.q = q; } }

static void face(thread Hit &h, float3 q, float blink, float open) {
    float ax = abs(q.x); float3 s = float3(ax, q.y, q.z);
    float muzzle = smin(length(s - float3(0.16, -0.15, 0.52)) - 0.21, ell(q - float3(0, -0.27 - open * 0.10, 0.46), float3(0.17, 0.11, 0.16)), 0.06);
    put(h, muzzle, 2, q);
    put(h, ell(q - float3(0, 0.0, 0.72), float3(0.115, 0.08, 0.075)), 3, q);
    put(h, ell(q - float3(0, -0.24 - open * 0.05, 0.60), float3(0.10, 0.03 + open * 0.07, 0.10)), 4, q);
    float3 e = s - float3(0.30, 0.13, 0.475);
    put(h, ell(e, float3(0.135, mix(0.155, 0.022, blink), 0.10)), 3, q);
    if (blink < 0.5) { put(h, length(e - float3(q.x > 0 ? -0.035 : 0.045, 0.06, 0.092)) - 0.038, 5, q); }
    for (int i = 0; i < 3; i++) { float y = -0.10 - 0.07 * i; put(h, cap(s, float3(0.26, y, 0.62), float3(0.66, y + 0.10 - 0.09 * i, 0.60), 0.011, 0.005), 6, q); }
}

static Hit map(float3 p, constant U &u) {
    Hit h; h.d = 1e3; h.m = 0; h.q = p;
    float t = u.t, w = t * TAU;
    if (u.action != 1) {
        float jump = abs(sin(w)), sq = 1.0 + 0.10 * (jump - 0.45);
        float3 q = p - float3(0, 0.24 * jump - 0.95, 0);
        q.xz = rot(q.xz, 0.30 * sin(w)); q.y /= sq; q.xz *= sqrt(sq);
        q.xy = rot(q.xy, 0.07 * sin(w));
        float b = smin(ell(q - float3(0, 0.0, 0), float3(0.80, 0.74, 0.74)), ell(q - float3(0, 0.55, 0.05), float3(0.60, 0.62, 0.56)), 0.35);
        float flap = 0.22 * sin(w * 2);
        float3 s = float3(abs(q.x), q.y, q.z);
        b = smin(b, ell(q - float3(0, -0.35, -0.7), float3(0.5, 0.34, 0.8)), 0.3);
        b = smin(b, cap(s, float3(0.42, -0.55, 0.35), float3(0.98, -0.60 + flap * 0.5, 0.62), 0.16, 0.12), 0.12);
        float c = 0.5 + 0.5 * cos(w * 2);
        float3 tip = mix(float3(0.13, 0.42, 1.02), float3(1.28, 0.72, 0.42), c);
        float arm = cap(s, float3(0.50, 0.55, 0.18), tip, 0.19, 0.13);
        if (u.action != 3) b = smin(b, arm, 0.14);
        float3 k = q - float3(0, 1.22, 0.10);
        k.xy = rot(k.xy, -0.26 * sin(w)); k.yz = rot(k.yz, 0.10 * cos(w * 2));
        b = smin(b, ell(k, float3(0.66, 0.60, 0.58)), 0.22);
        put(h, b, 1, q);
        face(h, k, smoothstep(0.06, 0.02, abs(t - 0.54)), u.action >= 2 ? 0.9 : 0.5 + 0.5 * sin(w * 2));
        if (u.action >= 2) {  // cuerno de narval en espiral con un anillo; en el icono, mas corto y grueso para que se vea en pequeno
            float len = u.action == 3 ? 0.98 : 1.25, fat = u.action == 3 ? 1.25 : 1.0;
            float3 c = k - float3(0, 0.46, 0.22);
            c.yz = rot(c.yz, -0.22); c.xy = rot(c.xy, 0.30);
            float y = clamp(c.y / len, 0.0, 1.0), r = fat * mix(0.17, 0.02, y);
            float groove = 0.5 + 0.5 * cos(atan2(c.z, c.x) * 2 - c.y * 17);
            float horn = max(length(c.xz) - r * (0.86 + 0.22 * groove), max(-c.y - 0.15, c.y - len)) * 0.6;
            put(h, horn, 8, float3(groove, y, 0));
            float3 o = c - float3(0, u.action == 3 ? 0.40 : 0.50, 0); o.xy = rot(o.xy, -0.20); o.yz = rot(o.yz, 0.30);
            put(h, length(float2(length(o.xz) - 0.29 * fat, o.y)) - 0.085 * fat, 9, o);
        }
    } else {
        float3 q = p; q.y -= 0.14 * sin(w);
        q.xz = rot(q.xz, 0.80); q.xy = rot(q.xy, 0.30 * sin(w));
        q.z += 0.15;
        q.y -= 0.24 * sin(w - q.z * 1.5) * smoothstep(0.9, -1.8, q.z);
        float b = smin(ell(q, float3(0.64, 0.58, 1.05)), ell(q - float3(0, 0, -1.0), float3(0.36, 0.30, 0.85)), 0.35);
        float3 s = float3(abs(q.x), q.y, q.z);
        b = smin(b, ell(float3(s.x - 0.26, s.y, s.z + 1.95), float3(0.26, 0.07, 0.40)), 0.14);
        float beat = 0.55 * sin(w * 2);
        b = smin(b, cap(s, float3(0.50, -0.15, 0.35), float3(1.15, -0.35 + beat * 0.6, -0.15), 0.17, 0.10), 0.14);
        float3 k = q - float3(0, 0.22, 1.02);
        k.yz = rot(k.yz, 0.12 * sin(w));
        b = smin(b, ell(k, float3(0.62, 0.58, 0.58)), 0.24);
        put(h, b, 1, q);
        face(h, k, smoothstep(0.06, 0.02, abs(t - 0.3)), 0.6);
        float3 f = k - float3(0, -0.30, 0.72); f.xz = rot(f.xz, 0.35 * sin(w * 2) * sign(f.x)); 
        float fish = smin(ell(f, float3(0.46, 0.15, 0.08)), ell(float3(f.x + 0.52, abs(f.y) - 0.09, f.z), float3(0.15, 0.10, 0.035)), 0.07);
        put(h, fish, 7, f);
        put(h, length(f - float3(0.30, 0.04, 0.07)) - 0.032, 3, f);
    }
    return h;
}

static float3 normal(float3 p, constant U &u) {
    float2 e = float2(0.0015, -0.0015);
    return normalize(e.xyy * map(p + e.xyy, u).d + e.yyx * map(p + e.yyx, u).d + e.yxy * map(p + e.yxy, u).d + e.xxx * map(p + e.xxx, u).d);
}

static float4 shade(float2 uv, constant U &u) {
    float3 ro = float3(0, 0.25, 7.5), rd = normalize(float3(uv * (u.action == 0 ? 0.208 : u.action == 2 ? 0.315 : u.action == 3 ? 0.168 : 0.205), -1));
    ro.y = u.action == 0 ? -0.24 : u.action == 2 ? 0.32 : u.action == 3 ? 0.70 : -0.02; ro.x = u.action == 1 ? 0.10 : u.action == 3 ? 0.17 : 0.0; float d = 4; Hit h; bool hit = false;
    for (int i = 0; i < 160 && d < 11; i++) { h = map(ro + rd * d, u); if (h.d < 0.0012) { hit = true; break; } d += h.d * 0.7; }
    if (!hit) return float4(0);
    float3 p = ro + rd * d, n = normal(p, u), q = h.q;
    float3 a = float3(0.60, 0.70, 0.80);
    if (h.m == 1) {
        float belly = u.action != 1 ? smoothstep(0.25, 0.75, q.z) * smoothstep(1.0, 0.3, q.y) : smoothstep(0.05, -0.35, q.y);
        float sp = sin(q.x * 7.1 + 1.3) * sin(q.y * 6.3 + 0.4) * sin(q.z * 6.7 + 2.1);
        a = mix(a, float3(0.36, 0.46, 0.58), smoothstep(0.38, 0.48, sp) * (1 - belly));
        a = mix(a, float3(0.95, 0.96, 0.95), belly);
    }
    if (h.m == 2) a = float3(0.97, 0.96, 0.93);
    if (h.m == 3) a = float3(0.02, 0.025, 0.04);
    if (h.m == 4) a = float3(0.95, 0.42, 0.47);
    if (h.m == 5) return float4(1);
    if (h.m == 6) a = float3(0.85);
    if (h.m == 8) a = mix(float3(0.80, 0.66, 0.48), float3(1.0, 0.96, 0.86), q.x);
    if (h.m == 9) a = float3(0.02, 0.66, 0.68);
    if (h.m == 7) a = mix(float3(1.0, 0.62, 0.20), float3(0.98, 0.40, 0.16), smoothstep(-0.1, 0.1, q.y));
    float3 l = normalize(float3(0.5, 0.8, 0.8));
    float ao = 1; for (int i = 1; i < 5; i++) { float s = 0.07 * i; ao -= (s - map(p + n * s, u).d) * 0.9 / i; }
    ao = clamp(ao, 0.35, 1.0);
    float dif = clamp(dot(n, l) * 0.6 + 0.4, 0.0, 1.0);
    float rim = pow(1 - clamp(dot(n, -rd), 0.0, 1.0), 3.0);
    float gloss = h.m == 3 || h.m == 9 ? 90 : 28;
    float sp = pow(clamp(dot(reflect(rd, n), l), 0.0, 1.0), gloss) * (h.m == 3 || h.m == 9 ? 0.9 : 0.22);
    float3 c = a * (float3(1.0, 0.97, 0.92) * dif * 1.12 + float3(0.16, 0.24, 0.34) * (0.5 + 0.5 * n.y)) * ao + sp + rim * float3(0.28, 0.62, 0.72) * 0.55;
    return float4(clamp(c, 0.0, 1.0), 1);
}

kernel void foca(texture2d<float, access::write> o [[texture(0)]], constant U &u [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float4 c = 0;
    for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) {
        float2 f = (float2(g) + (float2(i, j) + 0.5) / 4.0) / u.size;
        float2 uv = float2((f.x * 2 - 1) * u.size.x / u.size.y, 1 - f.y * 2);
        c += shade(uv, u);
    }
    o.write(c / 16, g);  // alfa premultiplicado
}
