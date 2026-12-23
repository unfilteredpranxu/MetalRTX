#!/usr/bin/env python3
"""Generate the synthetic Iris/OptiFine test fixture MiniVibrant_Java.zip."""

from __future__ import annotations

from pathlib import Path
import zipfile

ROOT_PREFIX = "MiniVibrant-Java-1.0/shaders"

SHADERS_PROPERTIES = """\
# Synthetic Iris/OptiFine shaders.properties for MetalRTX Studio v0.1 tests
pack.name = MiniVibrant Java
pack.author = MetalRTX Test Fixture
pack.version = 1.0.0

colortex0Format = RGBA16F
sliders = EXPOSURE FOG_STRENGTH VIBRANCE VIGNETTE_AMOUNT

profile.LOW = !FOG_ENABLED EXPOSURE=1.0 FOG_STRENGTH=0.0 VIBRANCE=0.10 VIGNETTE_AMOUNT=0.05
profile.MEDIUM = profile.LOW FOG_ENABLED FOG_STRENGTH=0.25 VIBRANCE=0.20
profile.HIGH = profile.MEDIUM EXPOSURE=1.10 FOG_STRENGTH=0.45 VIBRANCE=0.30 VIGNETTE_AMOUNT=0.12
profile.ULTRA = profile.HIGH EXPOSURE=1.18 FOG_STRENGTH=0.65 VIBRANCE=0.40 VIGNETTE_AMOUNT=0.16
"""

EN_US_LANG = """\
option.EXPOSURE=Exposure
option.FOG_STRENGTH=Atmospheric Fog
option.VIBRANCE=Color Vibrance
option.VIGNETTE_AMOUNT=Vignette Strength
option.FOG_ENABLED=Enable Horizon Fog
profile.LOW=Low
profile.MEDIUM=Medium
profile.HIGH=High
profile.ULTRA=Ultra
"""

COMMON_TONEMAP = """\
// Shared ACES filmic tonemapping helper
vec3 acesFilm(vec3 x) {
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    return clamp((x * (a * x + b)) / max(x * (c * x + d) + e, vec3(0.0001)), 0.0, 1.0);
}

vec3 applyVibrance(vec3 color, float amount) {
    float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
    float mx = max(color.r, max(color.g, color.b));
    float mn = min(color.r, min(color.g, color.b));
    float sat = clamp((mx - mn) / max(mx, 0.0001), 0.0, 1.0);
    return max(mix(vec3(luma), color, 1.0 + amount * (1.0 - sat * sat)), vec3(0.0));
}
"""

COMPOSITE_FSH = """\
#version 120

uniform sampler2D colortex0;
uniform sampler2D depthtex0;
uniform float near;
uniform float far;
uniform float frameTimeCounter;

varying vec2 texcoord;

#define FOG_ENABLED // [false true]
#define FOG_STRENGTH 0.45 // [0.0 0.25 0.45 0.65 0.90]

float linearizeDepth(float d) {
    return (2.0 * near * far) / max(far + near - (d * 2.0 - 1.0) * (far - near), 0.0001);
}

/* DRAWBUFFERS:0 */
void main() {
    vec3 color = texture2D(colortex0, texcoord).rgb;
    float depthSample = texture2D(depthtex0, texcoord).r;
    float dist = linearizeDepth(depthSample);

#ifdef FOG_ENABLED
    float pulse = 0.96 + 0.04 * sin(frameTimeCounter * 0.5);
    float fogFactor = clamp((1.0 - exp(-max(dist - 16.0, 0.0) * 0.006 * FOG_STRENGTH)) * pulse, 0.0, 0.72);
    vec3 horizonColor = vec3(0.56, 0.74, 0.96);
    color = mix(color, horizonColor, fogFactor);
#endif

    gl_FragData[0] = vec4(color, 1.0);
}
"""

FINAL_FSH = """\
#version 130

uniform sampler2D colortex0;
uniform float viewWidth;
uniform float viewHeight;

#include "/common/tonemap.glsl"

#define EXPOSURE 1.10 // [0.6 0.8 1.0 1.10 1.18 1.4 1.6]
#define VIBRANCE 0.30 // [0.0 0.10 0.20 0.30 0.40 0.60]
#define VIGNETTE_AMOUNT 0.12 // [0.0 0.05 0.12 0.16 0.25]

void main() {
    vec2 uv = gl_TexCoord[0].st;
    vec2 aspect = vec2(viewWidth / max(viewHeight, 1.0), 1.0);
    vec3 color = texture2D(colortex0, uv).rgb;

    color = acesFilm(color * EXPOSURE);
    color = applyVibrance(color, VIBRANCE);

    vec2 centered = (uv * 2.0 - 1.0) * aspect;
    float vig = 1.0 - smoothstep(0.65, 2.2, dot(centered, centered)) * VIGNETTE_AMOUNT;
    color *= vig;

    gl_FragColor = vec4(color, 1.0);
}
"""

GBUFFERS_TERRAIN_FSH = """\
#version 120
varying vec2 texcoord;
void main() {
    gl_FragColor = vec4(texcoord, 0.0, 1.0);
}
"""

SHADOW_FSH = """\
#version 120
void main() {
    gl_FragColor = vec4(1.0);
}
"""


def write_fixture(output_zip: Path) -> Path:
    output_zip.parent.mkdir(parents=True, exist_ok=True)
    files = {
        f"{ROOT_PREFIX}/shaders.properties": SHADERS_PROPERTIES,
        f"{ROOT_PREFIX}/lang/en_US.lang": EN_US_LANG,
        f"{ROOT_PREFIX}/common/tonemap.glsl": COMMON_TONEMAP,
        f"{ROOT_PREFIX}/composite.fsh": COMPOSITE_FSH,
        f"{ROOT_PREFIX}/final.fsh": FINAL_FSH,
        f"{ROOT_PREFIX}/gbuffers_terrain.fsh": GBUFFERS_TERRAIN_FSH,
        f"{ROOT_PREFIX}/shadow.fsh": SHADOW_FSH,
    }
    with zipfile.ZipFile(output_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for arcname, content in files.items():
            zf.writestr(arcname, content)
    return output_zip


if __name__ == "__main__":
    dest = Path(__file__).resolve().parent / "fixtures" / "MiniVibrant_Java.zip"
    write_fixture(dest)
    print(f"Wrote fixture: {dest} ({dest.stat().st_size} bytes)")
