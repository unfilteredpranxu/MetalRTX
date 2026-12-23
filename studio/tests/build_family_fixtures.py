#!/usr/bin/env python3
"""Generate all 5 shader-family stress-test fixtures for MetalRTX Studio v0.4.0 & CI Metal gate.

Families covered:
1. MiniVibrant_Java.zip        — Baseline GLSL 120/130 post-process + profiles
2. MakeUp_SEUS_Renewed.zip     — Legacy GLSL 120 (varying, attribute, texture2D*, shadow2D*,
                                 gl_FragData[0..3] MRT, gl_TexCoord[0], gl_Color, #extension GL_ARB_*,
                                 OptiFine constants, function-selector enum macro, duplicate varying)
3. Complementary_Style.zip     — GLSL 330 + nested #include + profiles + sampler2D helpers + gl_FragCoord
4. Bliss_Photon_Style.zip      — world0/ override + composite..composite22 + disabled #error +
                                 orphan trailing #endif + sampler3D 3D LUT lookup + level(0.0) depth read
5. SEUS_PTGI_Style.zip         — imageLoad/imageStore + .csh compute pass cleanly deferred while
                                 remaining fragment passes compile cleanly to valid MSL
"""

from __future__ import annotations

from pathlib import Path
import sys
import zipfile

_REPO_ROOT = Path(__file__).resolve().parent.parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

from studio.tests.build_fixture import write_fixture as write_minivibrant


def _write_zip(dest: Path, files: dict[str, str]) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(dest, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for arcname, content in files.items():
            zf.writestr(arcname, content)
    return dest


def write_all_family_fixtures(out_dir: str | Path) -> list[Path]:
    root = Path(out_dir)
    root.mkdir(parents=True, exist_ok=True)
    paths: list[Path] = []

    # 1. MiniVibrant (GLSL 120 / 130 baseline)
    mv_zip = root / "MiniVibrant_Java.zip"
    write_minivibrant(mv_zip)
    paths.append(mv_zip)

    # 2. MakeUp - Ultra Fast / SEUS Renewed pattern (GLSL 120 legacy dialect)
    p2 = _write_zip(
        root / "MakeUp_SEUS_Renewed.zip",
        {
            "MakeUp-SEUS-1.0/shaders/shaders.properties": (
                "pack.name = MakeUp SEUS Renewed\n"
                "sliders = EXPOSURE\n"
                "profile.LOW = EXPOSURE=0.95\n"
                "profile.HIGH = EXPOSURE=1.12\n"
            ),
            "MakeUp-SEUS-1.0/shaders/composite.fsh": (
                "#version 120\n"
                "#extension GL_ARB_shader_texture_lod : enable\n"
                "#extension GL_ARB_enhanced_layouts : require\n"
                "const int noiseTextureResolution = 64;\n"
                "attribute vec3 mc_unused_attr;\n"
                "uniform sampler2D colortex0;\n"
                "uniform sampler2D depthtex0;\n"
                "uniform sampler2D shadowtex0;\n"
                "varying vec2 texcoord;\n"
                "varying vec3 duplicateLight;\n"
                "varying vec3 duplicateLight;\n"
                "#define EXPOSURE 1.05 // [0.6 0.95 1.05 1.12 1.4]\n"
                "/* DRAWBUFFERS:0123 */\n"
                "void main() {\n"
                "    vec2 uv = gl_TexCoord[0].st;\n"
                "    vec3 c0 = texture2D(colortex0, uv).rgb * gl_Color.rgb;\n"
                "    vec3 c1 = texture2DLod(colortex0, texcoord, 0.0).rgb;\n"
                "    float d = texture2DLod(depthtex0, uv, 0.0).r;\n"
                "    vec2 ncoord = uv / float(noiseTextureResolution);\n"
                "    vec3 sh = shadow2D(shadowtex0, vec3(uv + ncoord * 0.01, d)).rgb;\n"
                "    vec3 outCol = (c0 * 0.5 + c1 * 0.5) * EXPOSURE * (0.9 + 0.1 * sh) + duplicateLight * 0.0;\n"
                "    outCol = mix(outCol, gl_Fog.color.rgb, 0.0 * gl_Fog.density);\n"
                "    gl_FragData[0] = vec4(outCol, 1.0);\n"
                "    gl_FragData[1] = vec4(d, d, d, 1.0);\n"
                "    gl_FragData[2] = vec4(uv, 0.0, 1.0);\n"
                "    gl_FragData[3] = vec4(1.0);\n"
                "}\n"
            ),
            "MakeUp-SEUS-1.0/shaders/composite1.fsh": (
                "#version 120\n"
                "uniform sampler2D gcolor, gdepth, gnormal, composite;\n"
                "uniform sampler2D gaux1, gaux2, gaux3, gaux4;\n"
                "uniform sampler2D colortex0, colortex1, depthtex0;\n"
                "uniform sampler2D noisetex;\n"
                "uniform sampler2DShadow watershadow;\n"
                "uniform mediump sampler2D customNoiseTex;\n"
                "varying vec2 texcoord;\n"
                "void main() {\n"
                "    vec3 a = texture2D(gcolor, texcoord).rgb * 0.1;\n"
                "    a += texture2D(gdepth, texcoord).rgb * 0.1;\n"
                "    a += texture2D(gnormal, texcoord).rgb * 0.1;\n"
                "    a += texture2D(composite, texcoord).rgb * 0.1;\n"
                "    a += texture2D(gaux1, texcoord).rgb * 0.05;\n"
                "    a += texture2D(gaux2, texcoord).rgb * 0.05;\n"
                "    a += texture2D(gaux3, texcoord).rgb * 0.05;\n"
                "    a += texture2D(gaux4, texcoord).rgb * 0.05;\n"
                "    a += texture2D(colortex0, texcoord).rgb * 0.1;\n"
                "    a += texture2D(colortex1, texcoord).rgb * 0.05;\n"
                "    float d = texture2D(depthtex0, texcoord).r;\n"
                "    a += texture2D(noisetex, texcoord).rgb * 0.05;\n"
                "    a += shadow2D(watershadow, vec3(texcoord, d)).rgb * 0.1;\n"
                "    a += texture2D(customNoiseTex, texcoord).rgb * 0.1;\n"
                "    gl_FragColor = vec4(a, 1.0);\n"
                "}\n"
            ),
            "MakeUp-SEUS-1.0/shaders/final.fsh": (
                "#version 120\n"
                "uniform sampler2D colortex0;\n"
                "varying vec2 texcoord;\n"
                "#define TONEMAP_OPERATOR DemoTonemap // [DemoTonemap AltTonemap]\n"
                "vec3 DemoTonemap(vec3 c) { return c / (1.0 + c); }\n"
                "vec3 AltTonemap(vec3 c) { return clamp(c, 0.0, 1.0); }\n"
                "void main() {\n"
                "    gl_FragColor = vec4(TONEMAP_OPERATOR(texture2D(colortex0, texcoord).rgb), 1.0);\n"
                "}\n"
            ),
        },
    )
    paths.append(p2)

    # 3. Complementary pattern (GLSL 330 + nested #include + profiles + sampler2D helpers + gl_FragCoord)
    p3 = _write_zip(
        root / "Complementary_Style.zip",
        {
            "Complementary-Style/shaders/shaders.properties": (
                "pack.name = Complementary Style\n"
                "sliders = BLOOM_STRENGTH VIBRANCE\n"
                "profile.LOW = !ENABLE_EXTRA BLOOM_STRENGTH=0.20 VIBRANCE=0.10\n"
                "profile.MEDIUM = profile.LOW ENABLE_EXTRA BLOOM_STRENGTH=0.35\n"
                "profile.ULTRA = profile.MEDIUM BLOOM_STRENGTH=0.55 VIBRANCE=0.30\n"
            ),
            "Complementary-Style/shaders/settings.glsl": (
                "#define ENABLE_EXTRA // [false true]\n"
                "#define BLOOM_STRENGTH 0.35 // [0.0 0.20 0.35 0.55 1.0]\n"
                "#define VIBRANCE 0.20 // [0.0 0.10 0.20 0.30 0.60]\n"
            ),
            "Complementary-Style/shaders/lib/sampling.glsl": (
                '#include "/lib/color.glsl"\n'
                "vec3 sampleSoft(sampler2D tex, vec2 uv, vec2 px) {\n"
                "    vec3 c = texture(tex, uv).rgb * 0.5;\n"
                "    c += texture(tex, uv + vec2(px.x, 0.0)).rgb * 0.25;\n"
                "    c += texture(tex, uv - vec2(px.x, 0.0)).rgb * 0.25;\n"
                "    return applySimpleVib(c, VIBRANCE);\n"
                "}\n"
            ),
            "Complementary-Style/shaders/lib/color.glsl": (
                "vec3 applySimpleVib(vec3 c, float amt) {\n"
                "    float l = dot(c, vec3(0.2126, 0.7152, 0.0722));\n"
                "    return max(mix(vec3(l), c, 1.0 + amt), vec3(0.0));\n"
                "}\n"
            ),
            "Complementary-Style/shaders/composite.fsh": (
                "#version 330 compatibility\n"
                "/* RENDERTARGETS: 0,1 */\n"
                '#include "/settings.glsl"\n'
                '#include "/lib/sampling.glsl"\n'
                "uniform sampler2D colortex0;\n"
                "uniform float viewWidth;\n"
                "uniform float viewHeight;\n"
                "in vec2 texcoord;\n"
                "layout(location = 0) out vec3 out_color;\n"
                "layout(location = 1) out vec4 out_meta;\n"
                "void main() {\n"
                "    vec2 px = vec2(1.0) / max(vec2(viewWidth, viewHeight), vec2(1.0));\n"
                "    vec2 p = gl_FragCoord.xy * px;\n"
                "    vec3 col = sampleSoft(colortex0, mix(texcoord, p, 0.1), px);\n"
                "    #ifdef ENABLE_EXTRA\n"
                "    col *= (1.0 + BLOOM_STRENGTH * 0.05);\n"
                "    #endif\n"
                "    out_color = col;\n"
                "    out_meta = vec4(p, 0.0, 1.0);\n"
                "    if (int(gl_FragCoord.x) == 0) { out_meta.w = 0.0; }\n"
                "}\n"
            ),
            "Complementary-Style/shaders/final.fsh": (
                "#version 330 compatibility\n"
                "uniform sampler2D colortex0;\n"
                "in vec2 texcoord;\n"
                "layout(location = 0) out vec4 out_final;\n"
                "void main() {\n"
                "    out_final = vec4(texture(colortex0, texcoord).rgb, 1.0);\n"
                "}\n"
            ),
        },
    )
    paths.append(p3)

    # 4. Bliss / Photon pattern (world0/ + composite22 + disabled #error + orphan #endif + sampler3D LUT)
    p4 = _write_zip(
        root / "Bliss_Photon_Style.zip",
        {
            "Bliss-Photon/shaders/shaders.properties": (
                "pack.name = Bliss Photon Style\n"
                "profile.LOW = !DOF\n"
                "profile.HIGH = !DOF\n"
            ),
            "Bliss-Photon/shaders/world0/deferred.fsh": (
                "#version 330 compatibility\n"
                "uniform sampler3D depthtex0;\n"
                "uniform sampler2D colortex0;\n"
                "#define ATMOSPHERE_SCATTERING_LUT depthtex0\n"
                "in vec2 texcoord;\n"
                "layout(location = 0) out vec4 out_col;\n"
                "vec3 sampleLut(sampler3D lut, vec3 uvw) {\n"
                "    return texture(lut, uvw).rgb;\n"
                "}\n"
                "void main() {\n"
                "    vec3 base = texture(colortex0, texcoord).rgb;\n"
                "    vec3 lutCol = sampleLut(ATMOSPHERE_SCATTERING_LUT, vec3(texcoord, 0.5));\n"
                "    out_col = vec4(mix(base, lutCol, 0.05), 1.0);\n"
                "}\n"
            ),
            "Bliss-Photon/shaders/world0/composite2.fsh": (
                "#version 330 compatibility\n"
                "#error This program should be disabled if Depth of Field is disabled\n"
                "void main() {}\n"
            ),
            "Bliss-Photon/shaders/world0/composite3.fsh": (
                "#version 330 compatibility\n"
                "uniform sampler2D colortex0;\n"
                "in vec2 texcoord;\n"
                "layout(location = 0) out vec4 out_col;\n"
                "void main() {\n"
                "    out_col = vec4(texture(colortex0, texcoord).rgb, 1.0);\n"
                "}\n"
                "#endif\n"
            ),
            "Bliss-Photon/shaders/world0/composite22.fsh": (
                "#version 330 compatibility\n"
                "uniform sampler2D colortex0;\n"
                "in vec2 texcoord;\n"
                "layout(location = 0) out vec4 out_col;\n"
                "void main() {\n"
                "    out_col = vec4(texture(colortex0, texcoord).rgb * 1.02, 1.0);\n"
                "}\n"
            ),
            "Bliss-Photon/shaders/world0/final.fsh": (
                "#version 330 compatibility\n"
                "uniform sampler2D colortex0;\n"
                "in vec2 texcoord;\n"
                "layout(location = 0) out vec4 out_col;\n"
                "void main() {\n"
                "    out_col = vec4(texture(colortex0, texcoord).rgb, 1.0);\n"
                "}\n"
            ),
            "Bliss-Photon/shaders/world-1/final.fsh": (
                "#version 120\nvoid main() { gl_FragColor = vec4(0.5, 0.0, 0.0, 1.0); }\n"
            ),
        },
    )
    paths.append(p4)

    # 5. SEUS PTGI pattern (imageLoad/imageStore + .csh compute pass gracefully isolated)
    p5 = _write_zip(
        root / "SEUS_PTGI_Style.zip",
        {
            "SEUS-PTGI/shaders/shaders.properties": (
                "pack.name = SEUS PTGI Style\n"
                "profile.HIGH = GI_ENABLED\n"
            ),
            "SEUS-PTGI/shaders/deferred.csh": (
                "#version 430 core\n"
                "layout(local_size_x = 8, local_size_y = 8) in;\n"
                "void main() {}\n"
            ),
            "SEUS-PTGI/shaders/composite.fsh": (
                "#version 430 core\n"
                "layout(rgba16f, binding = 0) uniform image2D voxel_img;\n"
                "void main() {\n"
                "    vec4 v = imageLoad(voxel_img, ivec2(0, 0));\n"
                "    imageStore(voxel_img, ivec2(0, 0), v);\n"
                "}\n"
            ),
            "SEUS-PTGI/shaders/composite1.fsh": (
                "#version 330 compatibility\n"
                "uniform sampler2D colortex0;\n"
                "in vec2 texcoord;\n"
                "layout(location = 0) out vec4 out_col;\n"
                "void main() {\n"
                "    out_col = vec4(texture(colortex0, texcoord).rgb, 1.0);\n"
                "}\n"
            ),
            "SEUS-PTGI/shaders/final.fsh": (
                "#version 330 compatibility\n"
                "uniform sampler2D colortex0;\n"
                "in vec2 texcoord;\n"
                "layout(location = 0) out vec4 out_col;\n"
                "void main() {\n"
                "    out_col = vec4(texture(colortex0, texcoord).rgb * 1.01, 1.0);\n"
                "}\n"
            ),
        },
    )
    paths.append(p5)

    return paths


if __name__ == "__main__":
    import sys

    dest = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("studio/tests/fixtures/families")
    created = write_all_family_fixtures(dest)
    for p in created:
        print(f"Wrote fixture: {p} ({p.stat().st_size} bytes)")
