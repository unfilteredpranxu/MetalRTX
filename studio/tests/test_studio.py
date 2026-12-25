"""Comprehensive end-to-end unit & integration tests for MetalRTX Studio v0.1."""

from __future__ import annotations

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from urllib import request as urlrequest
import zipfile

_REPO_ROOT = Path(__file__).resolve().parent.parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

from studio.converter.contract import FRAME_UNIFORMS_STRUCT_FIELDS  # noqa: E402
from studio.converter.glsl_patcher import patch_fragment_pass  # noqa: E402
from studio.converter.msl_compiler import detect_toolchain  # noqa: E402
from studio.converter.pipeline import convert_pack  # noqa: E402
from studio.converter.preprocessor import expand_includes, load_pack_contents  # noqa: E402
from studio.converter.properties_parser import build_pack_config  # noqa: E402
from studio.converter.validator import validate_mclpack  # noqa: E402
from studio.server import _ARTIFACTS, create_server  # noqa: E402
from studio.tests.build_fixture import write_fixture  # noqa: E402

FIXTURE_ZIP = Path(__file__).resolve().parent / "fixtures" / "MiniVibrant_Java.zip"


def _ensure_fixture() -> Path:
    if not FIXTURE_ZIP.is_file():
        write_fixture(FIXTURE_ZIP)
    return FIXTURE_ZIP


class PreprocessorAndPropertiesTests(unittest.TestCase):
    def test_nested_zip_discovery_and_pass_order(self) -> None:
        zpath = _ensure_fixture()
        contents = load_pack_contents(zpath)
        self.assertEqual(contents.shaders_root_prefix, "MiniVibrant-Java-1.0/shaders/")
        self.assertEqual([p.name for p in contents.supported_passes], ["composite", "final"])
        deferred_names = {d.name for d in contents.deferred_passes}
        self.assertIn("gbuffers_terrain", deferred_names)
        self.assertIn("shadow", deferred_names)

    def test_include_expansion_and_cycle_detection(self) -> None:
        files = {
            "a.glsl": '#include "/b.glsl"\nfloat a() { return 1.0; }\n',
            "b.glsl": '#include "a.glsl"\n// #include "/missing_commented.glsl"\nfloat b() { return 2.0; }\n',
            "main.fsh": '#ifdef KEEP_ME\n#include "/a.glsl"\n#endif\n',
        }
        res = expand_includes("main.fsh", files["main.fsh"], files)
        self.assertIn("#ifdef KEEP_ME", res.source)
        self.assertIn("float b()", res.source)
        self.assertEqual(len(res.cycles), 1)
        self.assertEqual(len(res.missing_includes), 0)

    def test_profile_inheritance_and_lang_labels(self) -> None:
        contents = load_pack_contents(_ensure_fixture())
        expanded_sources = [
            expand_includes(p.rel_path, p.raw_source, contents.files).source
            for p in contents.supported_passes
        ]
        cfg = build_pack_config(
            contents.pack_title,
            contents.properties_text,
            contents.en_us_lang_text,
            expanded_sources,
        )
        self.assertEqual(cfg.profile_order, ["Low", "Medium", "High", "Ultra"])
        # Inherited from LOW -> MEDIUM -> HIGH -> ULTRA
        self.assertFalse(cfg.profiles["Low"]["fog_enabled"])
        self.assertTrue(cfg.profiles["Medium"]["fog_enabled"])
        self.assertTrue(cfg.profiles["Ultra"]["fog_enabled"])
        self.assertAlmostEqual(cfg.profiles["Ultra"]["exposure"], 1.18)
        self.assertEqual(cfg.option_by_glsl["EXPOSURE"].label, "Exposure")
        self.assertEqual(cfg.option_by_glsl["EXPOSURE"].binding, "uniform")
        self.assertEqual(cfg.option_by_glsl["FOG_ENABLED"].binding, "constant")
        self.assertEqual(cfg.colortex_formats.get("colortex0"), "rgba16f")


class EndToEndConversionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = Path(tempfile.mkdtemp(prefix="mrtx_studio_test_"))
        self.tc = detect_toolchain()
        if not self.tc.can_compile:
            self.skipTest("glslang/spirv-cross not available")

    def tearDown(self) -> None:
        shutil.rmtree(self.tmpdir, ignore_errors=True)

    def test_convert_minivibrant_end_to_end(self) -> None:
        zpath = _ensure_fixture()
        res = convert_pack(zpath, self.tmpdir, make_zip=True, enable_spirv_opt=True)
        self.assertTrue(res.success, f"Conversion failed: {res.validation.errors} / {res.report}")
        self.assertEqual(res.pack_id, "MiniVibrant")
        self.assertEqual(res.report["status"], "PASSED")
        self.assertEqual(res.validation.errors, [])

        pack_dir = Path(res.output_dir)
        self.assertTrue((pack_dir / "manifest.json").is_file())
        self.assertTrue((pack_dir / "conversion_report.json").is_file())
        self.assertTrue(res.zip_path and Path(res.zip_path).is_file())

        # Verify manifest matches MRTXPackManager contract & pass chaining.
        manifest = json.loads((pack_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["format_version"], 1)
        self.assertEqual(manifest["type"], "java_converted")
        self.assertEqual([p["name"] for p in manifest["passes"]], ["composite", "final"])
        self.assertEqual(manifest["passes"][0]["inputs"], ["colortex0", "depthtex0"])
        self.assertEqual(manifest["passes"][0]["output"], "colortex0_composite")
        # Crucial: final reads composite's chained output, NOT raw colortex0!
        self.assertEqual(manifest["passes"][1]["inputs"], ["colortex0_composite"])
        self.assertTrue(manifest["passes"][1]["is_final"])

        # Verify deferred passes recorded explicitly.
        deferred = {p["name"] for p in res.report["passes"] if p["status"] == "deferred"}
        self.assertIn("gbuffers_terrain", deferred)
        self.assertIn("shadow", deferred)

        # Verify generated MSL contains exact MRTXFrameUniforms fields, FullscreenOut,
        # MRTXExtendedUniforms [[buffer(1)]], and v0.8 R32Float texture2d<float> depthtex0.
        comp_msl = (pack_dir / "shaders" / "composite.metal").read_text(encoding="utf-8")
        self.assertIn("texture2d<float> _mrtx_tex_depthtex0", comp_msl)
        self.assertIn("[[function_constant(", comp_msl)
        self.assertIn("[[buffer(0)]]", comp_msl)
        self.assertIn("[[buffer(1)]]", comp_msl)
        self.assertIn("mrtx_fullscreen_vs", comp_msl)
        self.assertIn("customParams[", comp_msl)
        self.assertNotIn("customParamsVec", comp_msl)
        for fname, ftype, _off, _sz in FRAME_UNIFORMS_STRUCT_FIELDS:
            needle = "float customParams[32];" if fname == "customParams" else f"{ftype} {fname};"
            self.assertIn(needle, comp_msl)
        # Verify v0.6 Standard-mode target still binds depth2d<float> for depthtex0.
        res_v06 = convert_pack(zpath, self.tmpdir / "out_v06", make_zip=False, runtime_target="v0.6")
        self.assertTrue(res_v06.success, f"v0.6 failed: {res_v06.validation.errors}")
        comp_v06 = (Path(res_v06.output_dir) / "shaders" / "composite.metal").read_text(encoding="utf-8")
        self.assertIn("depth2d<float> _mrtx_tex_depthtex0", comp_v06)

        # Verify zip layout contains MiniVibrant.mclpack/...
        with zipfile.ZipFile(res.zip_path, "r") as zf:
            names = set(zf.namelist())
        self.assertIn("MiniVibrant.mclpack/manifest.json", names)
        self.assertIn("MiniVibrant.mclpack/shaders/composite.metal", names)
        self.assertIn("MiniVibrant.mclpack/shaders/final.metal", names)
        self.assertIn("MiniVibrant.mclpack/conversion_report.json", names)

    def test_validator_catches_bad_msl_and_leftovers(self) -> None:
        bad_dir = self.tmpdir / "Bad.mclpack"
        (bad_dir / "shaders").mkdir(parents=True)
        (bad_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "id": "Bad",
                    "name": "Bad",
                    "author": "Test",
                    "version": "1.0.0",
                    "format_version": 1,
                    "type": "java_converted",
                    "profiles": {"High": {}},
                    "options": [],
                    "passes": [
                        {
                            "name": "final",
                            "shader_file": "shaders/final.metal",
                            "fragment_function": "mrtx_final_fs",
                            "scale": 1.0,
                            "inputs": ["colortex0", "depthtex0"],
                            "output": "final",
                            "pixel_format": "bgra8",
                            "is_final": True,
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        (bad_dir / "shaders" / "final.metal").write_text(
            "struct MRTXFrameUniforms { float bad; };\n"
            "fragment float4 mrtx_final_fs(texture2d<float> a [[texture(0)]]) {\n"
            "    return texture2D(a, float2(0.0));\n"
            "    depth2d_ms<float> x;\n"
            "}\n",
            encoding="utf-8",
        )
        vres = validate_mclpack(bad_dir)
        self.assertFalse(vres.passed)
        joined = "\n".join(vres.errors)
        self.assertIn("field count mismatch", joined)
        self.assertIn("texture2D", joined)
        self.assertIn("depth2d_ms", joined)
        self.assertIn("mrtx_fullscreen_vs", joined)

    def test_validator_catches_position_undeclared_out_and_directives(self) -> None:
        bad_dir = self.tmpdir / "BadSafety.mclpack"
        (bad_dir / "shaders").mkdir(parents=True)
        (bad_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "id": "BadSafety",
                    "name": "BadSafety",
                    "author": "Test",
                    "version": "1.0.0",
                    "format_version": 1,
                    "type": "java_converted",
                    "profiles": {"High": {}},
                    "options": [],
                    "passes": [
                        {
                            "name": "final",
                            "shader_file": "shaders/final.metal",
                            "fragment_function": "mrtx_final_fs",
                            "scale": 1.0,
                            "inputs": ["colortex0"],
                            "output": "final",
                            "pixel_format": "bgra8",
                            "is_final": True,
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        # Valid MRTXFrameUniforms + VS, but has duplicate [[position]], undeclared out., and unclosed #ifdef.
        fields = "\n    ".join(
            "float customParams[32];" if fname == "customParams" else f"{ftype} {fname};"
            for fname, ftype, _off, _sz in FRAME_UNIFORMS_STRUCT_FIELDS
        )
        (bad_dir / "shaders" / "final.metal").write_text(
            f"#ifdef UNCLOSED_DIRECTIVE\n"
            f"struct MRTXFrameUniforms {{\n    {fields}\n}};\n"
            "struct FullscreenOut { float4 position [[position]]; float2 uv; };\n"
            "vertex FullscreenOut mrtx_fullscreen_vs(uint vid [[vertex_id]]) { return FullscreenOut{}; }\n"
            "fragment float4 mrtx_final_fs(\n"
            "    FullscreenOut in [[stage_in]],\n"
            "    float4 gl_FragCoord [[position]],\n"
            "    constant MRTXFrameUniforms& mrtx_u [[buffer(0)]],\n"
            "    texture2d<float> t0 [[texture(0)]]\n"
            ") {\n"
            "    out.clouds_data.x = 1.0;\n"
            "    return out.result;\n"
            "}\n",
            encoding="utf-8",
        )
        vres = validate_mclpack(bad_dir)
        self.assertFalse(vres.passed)
        joined = "\n".join(vres.errors)
        self.assertIn("duplicate [[position]]", joined)
        self.assertIn("undeclared 'out.'", joined)
        self.assertIn("unclosed '#ifdef'", joined)

    def test_fragcoord_multiout_sampler_helper_and_skipped_profile_pass(self) -> None:
        pack_root = self.tmpdir / "RegressionPack"
        (pack_root / "shaders" / "world0").mkdir(parents=True)
        (pack_root / "shaders" / "include").mkdir(parents=True)
        (pack_root / "shaders" / "shaders.properties").write_text(
            "profile.HIGH = !ENABLE_DOF\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "include" / "helpers.glsl").write_text(
            "vec3 sampleBoosted(sampler2D s, vec2 uv) { return texture(s, uv).rgb * 1.05; }\n",
            encoding="utf-8",
        )
        # Pass 1: GLSL 330 world0 with gl_FragCoord, multi-output main0_out (float3 color(0) + secondary color(1)),
        # and sampler2D helper function.
        (pack_root / "shaders" / "world0" / "composite.fsh").write_text(
            "#version 330 compatibility\n"
            "/* RENDERTARGETS: 0,1 */\n"
            "uniform sampler2D colortex0;\n"
            "uniform float viewWidth;\n"
            "uniform float viewHeight;\n"
            "in vec2 texcoord;\n"
            '#include "/include/helpers.glsl"\n'
            "layout(location = 0) out vec3 out_color;\n"
            "layout(location = 1) out vec4 out_meta;\n"
            "void main() {\n"
            "    vec2 p = gl_FragCoord.xy / max(vec2(viewWidth, viewHeight), vec2(1.0));\n"
            "    vec3 c = sampleBoosted(colortex0, mix(texcoord, p, 0.25));\n"
            "    out_color = c;\n"
            "    out_meta = vec4(p, 0.0, 1.0);\n"
            "    if (int(gl_FragCoord.x) == 0) { out_meta.w = 0.0; }\n"
            "}\n",
            encoding="utf-8",
        )
        # Pass 2: disabled by #error (must classify as skipped_by_profile, not failed).
        (pack_root / "shaders" / "world0" / "composite2.fsh").write_text(
            "#version 330 compatibility\n"
            "#error This program should be disabled when DOF is off\n"
            "void main() {}\n",
            encoding="utf-8",
        )
        # Pass 3: GLSL 120 final pass reading composite output.
        (pack_root / "shaders" / "world0" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    gl_FragColor = vec4(texture2D(colortex0, texcoord).rgb, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )

        res = convert_pack(pack_root, self.tmpdir / "out_reg", make_zip=False, enable_spirv_opt=True)
        self.assertTrue(res.success, f"Errors: {res.validation.errors} / {res.report}")
        self.assertEqual(res.report["summary"]["failed"], 0)
        self.assertEqual(res.report["summary"]["skipped_by_profile"], 1)
        by_name = {p["name"]: p for p in res.report["passes"]}
        self.assertEqual(by_name["composite2"]["status"], "skipped_by_profile")

        comp_msl = (Path(res.output_dir) / "shaders" / "composite.metal").read_text(encoding="utf-8")
        # Duplicate [[position]] must be replaced by local init from in.position.
        frag_sig = comp_msl.split("fragment MRTXFragOut mrtx_composite_fs(", 1)[1].split(")", 1)[0]
        self.assertNotIn("[[position]]", frag_sig)
        self.assertIn("float4 gl_FragCoord = in.position;", comp_msl)
        # main0_out struct preserved cleanly without [[color(N)]] attributes; in v0.5 mode emits MRTXFragOut.
        self.assertIn("struct main0_out", comp_msl)
        self.assertIn("main0_out out = {};", comp_msl)
        self.assertIn("struct MRTXFragOut", comp_msl)
        self.assertIn("fragment MRTXFragOut mrtx_composite_fs(", comp_msl)
        self.assertIn("float4 color0 [[color(0)]];", comp_msl)
        self.assertIn("float4 color1 [[color(1)]];", comp_msl)
        # Verify v0.4 legacy compat mode still returns single-output float4 with zero [[color(N)]].
        res_v04 = convert_pack(pack_root, self.tmpdir / "out_reg_v04", make_zip=False, runtime_target="v0.4")
        self.assertTrue(res_v04.success, f"v0.4 errors: {res_v04.validation.errors}")
        comp_v04 = (Path(res_v04.output_dir) / "shaders" / "composite.metal").read_text(encoding="utf-8")
        self.assertIn("fragment float4 mrtx_composite_fs(", comp_v04)
        self.assertNotIn("[[color(", comp_v04)
        self.assertIn("return _mrtx_finite4(float4(out.", comp_v04)

    def test_auto_repair_loop_and_lut_metadata(self) -> None:
        from studio.converter.auto_repair import repair_glsl_errors
        from studio.converter.properties_parser import parse_properties_file

        # 1. Direct unit check of self-healing repair rules (undeclared, redefinition, unbound sampler, type).
        broken = (
            "#version 450\n"
            "layout(std140, set = 0, binding = 0) uniform MRTXFrameUniforms { vec2 resolution; } mrtx_u;\n"
            "uniform sampler2D strayTex;\n"
            "const float dupVal = 1.0;\n"
            "const float dupVal = 2.0;\n"
            "layout(location = 0) in vec2 uv;\n"
            "layout(location = 0) out vec4 frag;\n"
            "void main() {\n"
            "    vec3 c = mysteryColor + vec3(float(noiseTextureResolution) * 0.0);\n"
            "    float x = clamp(c.r, 0, 1);\n"
            "    frag = vec4(texture(strayTex, uv).rgb * x + dupVal, 1.0);\n"
            "}\n"
        )
        fake_errs = (
            "ERROR: t.frag:3: 'binding' : sampler/texture/image requires layout(binding=X)\n"
            "ERROR: t.frag:5: 'dupVal' : redefinition\n"
            "ERROR: t.frag:9: 'mysteryColor' : undeclared identifier\n"
            "ERROR: t.frag:9: 'noiseTextureResolution' : undeclared identifier\n"
            "ERROR: t.frag:10: 'clamp' : no matching overloaded function found\n"
        )
        outcome = repair_glsl_errors(broken, fake_errs, next_binding=0)
        self.assertTrue(outcome.changed)
        self.assertIn("auto_repaired_binding", outcome.tags)
        self.assertIn("auto_repaired_redefinition", outcome.tags)
        self.assertIn("auto_repaired_undeclared", outcome.tags)
        self.assertIn("auto_repaired_type", outcome.tags)
        self.assertIn("layout(set = 0, binding = 0) uniform sampler2D strayTex;", outcome.glsl_source)
        self.assertIn("const int noiseTextureResolution = 64;", outcome.glsl_source)
        self.assertIn("vec3 mysteryColor = vec3(0.0);", outcome.glsl_source)
        self.assertIn("// [auto_repaired_redefinition] const float dupVal = 2.0;", outcome.glsl_source)
        self.assertIn("clamp(c.r, 0.0, 1.0)", outcome.glsl_source)

        # 2. End-to-end compile with real glslangValidator triggering auto_repair + LUT metadata emission.
        pack_root = self.tmpdir / "RepairPack"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "shaders.properties").write_text(
            "pack.name = Repair Test\n"
            "texture.deferred.colortex6.1 = image/worley_bubbly.dat TEXTURE_3D R8 64 64 64 RED UNSIGNED_BYTE\n"
            "texture.gbuffers.noisetex = textures/noise.png\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 330 compatibility\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "layout(location = 0) out vec4 out_col;\n"
            "void main() {\n"
            "    float g = undeclaredGain;\n"
            "    out_col = vec4(texture(colortex0, texcoord).rgb * (1.0 + g), 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res = convert_pack(pack_root, self.tmpdir / "out_repair", make_zip=False, runtime_target="v0.5")
        self.assertTrue(res.success, f"RepairPack failed: {res.validation.errors} / {res.report}")
        self.assertEqual(res.report["summary"]["failed"], 0)
        self.assertEqual(res.report["summary"]["auto_repaired"], 1)
        self.assertIn("auto_repaired_undeclared", res.report["passes"][0]["repairs_applied"])
        self.assertEqual(len(res.manifest["luts"]), 2)
        lut3d = next(l for l in res.manifest["luts"] if l["dimension"] == "3d")
        self.assertEqual(lut3d["sampler"], "colortex6")
        self.assertEqual((lut3d["width"], lut3d["height"], lut3d["depth"]), (64, 64, 64))
        self.assertEqual(lut3d["internal_format"], "R8")

        # 3. Direct LUT descriptor parser check.
        _kv, _rp, _sl, _cf, _ct, luts, _w = parse_properties_file(
            "texture.deferred.depthtex0 = image/scattering.dat TEXTURE_3D RGB16F 32 64 32 RGB HALF_FLOAT\n"
        )
        self.assertEqual(luts[0]["dimension"], "3d")
        self.assertEqual(luts[0]["internal_format"], "RGB16F")
        self.assertEqual(luts[0]["width"], 32)
        self.assertEqual(luts[0]["height"], 64)
        self.assertEqual(luts[0]["depth"], 32)

    def test_depth_helper_nested_parens_in_msl(self) -> None:
        from studio.converter.msl_compiler import _rewrite_depth0_samples

        src = "float4 d = _mrtx_tex_depthtex0.sample(_mrtx_near_samp, in.uv, level(0.0));\n"
        out = _rewrite_depth0_samples(src, ["_mrtx_tex_depthtex0"])
        self.assertEqual(out, "float4 d = mrtx_sample_depth(_mrtx_tex_depthtex0, _mrtx_near_samp, in.uv);\n")
        self.assertEqual(out.count("("), out.count(")"))

    def test_texcoord_rewrite_validator_vec4_and_lut_bundling(self) -> None:
        import base64

        # 1. Minimal valid 1x1 PNG bytes bundled into pack.
        tiny_png = base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        )
        pack_root = self.tmpdir / "CompLutPack"
        (pack_root / "shaders" / "lib" / "textures").mkdir(parents=True)
        (pack_root / "shaders" / "lib" / "textures" / "noise.png").write_bytes(tiny_png)
        (pack_root / "shaders" / "shaders.properties").write_text(
            "pack.name = Comp LUT Test\n"
            "texture.noise = lib/textures/noise.png\n",
            encoding="utf-8",
        )
        # Test noperspective in vec2 texCoord (Complementary pattern) + DRAWBUFFERS:46.
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 330 compatibility\n"
            "/* DRAWBUFFERS:46 */\n"
            "uniform sampler2D colortex0;\n"
            "noperspective in vec2 texCoord;\n"
            "void main() {\n"
            "    vec3 c = texture(colortex0, texCoord).rgb;\n"
            "    gl_FragData[0] = vec4(c, 1.0);\n"
            "    gl_FragData[1] = vec4(c * 0.5, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        # Test varying vec4 texcoord (SEUS Renewed / SEUS v11 pattern).
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex4;\n"
            "uniform sampler2D noisetex;\n"
            "varying vec4 texcoord;\n"
            "void main() {\n"
            "    vec3 c = texture2D(colortex4, texcoord.xy).rgb;\n"
            "    c += texture2D(noisetex, texcoord.st).rgb * 0.01;\n"
            "    gl_FragColor = vec4(c, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res = convert_pack(pack_root, self.tmpdir / "out_complut", make_zip=True, runtime_target="v0.5")
        self.assertTrue(res.success, f"Errors: {res.validation.errors} / {res.report}")
        self.assertEqual(res.report["luts_bundled_count"], 1)
        lut = res.manifest["luts"][0]
        self.assertTrue(lut["bundled"])
        self.assertTrue((Path(res.output_dir) / lut["path"]).is_file())
        # Verify real DRAWBUFFERS:46 preserved in output_targets!
        self.assertEqual(res.manifest["passes"][0]["output_targets"], ["colortex4", "colortex6"])
        # Verify NO in.texCoord survived and vec4 texcoord wasn't dropped to float2(0.0).
        comp_msl = (Path(res.output_dir) / "shaders" / "composite.metal").read_text(encoding="utf-8")
        self.assertNotIn("in.texCoord", comp_msl)
        self.assertIn("in.uv", comp_msl)
        final_msl = (Path(res.output_dir) / "shaders" / "final.metal").read_text(encoding="utf-8")
        self.assertNotIn("sample(_mrtx_lin_samp, float2(0.0))", final_msl)
        self.assertIn("in.uv", final_msl)

        # 2. Verify validator explicitly rejects bogus `in.texCoord`.
        (Path(res.output_dir) / "shaders" / "composite.metal").write_text(
            comp_msl.replace("in.uv", "in.texCoord"), encoding="utf-8"
        )
        bad_val = validate_mclpack(res.output_dir)
        self.assertFalse(bad_val.passed)
        self.assertTrue(any("in.texCoord" in e for e in bad_val.errors))

    def test_all_five_shader_families_and_device_targets(self) -> None:
        from studio.tests.build_family_fixtures import write_all_family_fixtures

        fam_dir = self.tmpdir / "families"
        out_dir = self.tmpdir / "families_out"
        zips = write_all_family_fixtures(fam_dir)
        self.assertEqual(len(zips), 5)

        for zp in zips:
            target = "ios_4gb" if "MakeUp" in zp.name else ("apple_m_series" if "PTGI" in zp.name else "ipad_a16")
            res = convert_pack(zp, out_dir, make_zip=True, enable_spirv_opt=True, device_target=target)
            self.assertTrue(res.success, f"{zp.name} failed: {res.validation.errors} / {res.report['passes']}")
            self.assertEqual(res.validation.error_count if hasattr(res.validation, "error_count") else len(res.validation.errors), 0)
            self.assertEqual(res.manifest["device_target"]["id"], target)
            self.assertEqual(res.report["studio_version"], "0.6.0")
            self.assertEqual(res.manifest["runtime_target"], "v0.8")
            self.assertIn("gbufferContract", res.manifest)

            if "MakeUp" in zp.name:
                self.assertEqual(res.manifest["passes"][0]["scale"], 0.75)
                self.assertTrue(res.manifest["passes"][-1]["is_final"])
                self.assertEqual(res.manifest["passes"][-1]["scale"], 1.0)
                by_name = {p["name"]: p for p in res.report["passes"]}
                self.assertEqual(by_name["composite"]["status"], "converted")
                self.assertTrue(by_name["composite"]["is_mrt"])
                self.assertEqual(by_name["composite"]["output_targets"], ["colortex0", "colortex1", "colortex2", "colortex3"])
                comp_msl = (Path(res.output_dir) / "shaders" / "composite.metal").read_text(encoding="utf-8")
                self.assertIn("struct MRTXFragOut", comp_msl)
                self.assertIn("[[color(3)]]", comp_msl)
                self.assertIn("fragment MRTXFragOut mrtx_composite_fs(", comp_msl)
                self.assertEqual(by_name["composite1"]["status"], "converted")
                self.assertIn("custom_sampler_autobound", by_name["composite1"]["compatibility_tags"])
                self.assertEqual(by_name["final"]["status"], "converted")
                self.assertIn("func_enum_macro_preserved", by_name["final"]["compatibility_tags"])
            elif "Bliss_Photon" in zp.name:
                by_name = {p["name"]: p for p in res.report["passes"]}
                self.assertEqual(by_name["composite2"]["status"], "skipped_by_profile")
                self.assertEqual(by_name["composite3"]["status"], "converted")
                self.assertIn("directive_sanitized", by_name["composite3"]["compatibility_tags"])
                self.assertEqual(by_name["deferred"]["status"], "converted")
                self.assertIn("sampler3d_2d_fallback", by_name["deferred"]["compatibility_tags"])
            elif "SEUS_PTGI" in zp.name:
                by_name = {p["name"]: p for p in res.report["passes"]}
                self.assertEqual(by_name["composite"]["status"], "deferred_v05_compute")
                self.assertEqual(by_name["deferred.csh"]["status"], "deferred_v05_compute")
                self.assertGreaterEqual(res.report["summary"]["converted"], 2)

    def test_universal_sampler_binding_and_zero_unbound_samplers(self) -> None:
        import re

        src = (
            "#version 120\n"
            "uniform sampler2D gcolor, gdepth, gnormal, composite;\n"
            "uniform sampler2D gaux1, gaux2, gaux3, gaux4;\n"
            "uniform sampler2D colortex0, colortex1, depthtex0;\n"
            "uniform sampler2D noisetex;\n"
            "uniform sampler2DShadow watershadow;\n"
            "uniform highp sampler2D customNoiseTex;\n"
            "layout(set = 0) uniform sampler2D layoutNoBindingTex;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    vec3 c = texture2D(gcolor, texcoord).rgb\n"
            "           + texture2D(gdepth, texcoord).rgb\n"
            "           + texture2D(gnormal, texcoord).rgb\n"
            "           + texture2D(composite, texcoord).rgb\n"
            "           + texture2D(gaux1, texcoord).rgb\n"
            "           + texture2D(gaux2, texcoord).rgb\n"
            "           + texture2D(gaux3, texcoord).rgb\n"
            "           + texture2D(gaux4, texcoord).rgb\n"
            "           + texture2D(colortex0, texcoord).rgb\n"
            "           + texture2D(colortex1, texcoord).rgb\n"
            "           + texture2D(noisetex, texcoord).rgb\n"
            "           + shadow2D(watershadow, vec3(texcoord, texture2D(depthtex0, texcoord).r)).rgb\n"
            "           + texture2D(customNoiseTex, texcoord).rgb\n"
            "           + texture2D(layoutNoBindingTex, texcoord).rgb;\n"
            "    gl_FragColor = vec4(c, 1.0);\n"
            "}\n"
        )
        patched = patch_fragment_pass("composite", src, {}, {})
        self.assertEqual(patched.errors, [])
        self.assertIn("custom_sampler_autobound", patched.compatibility_tags)
        # Ensure ZERO non-comment lines declare `uniform ... sampler*` without `binding =`.
        for line in patched.glsl_source.splitlines():
            s = line.lstrip()
            if s.startswith("//") or s.startswith("/*"):
                continue
            if re.search(r"\buniform\b.*\bsampler\w*\b", s):
                self.assertRegex(s, r"\bbinding\s*=", f"Unbound sampler left in patched GLSL: {s}")
        self.assertIn("shadowtex0", patched.input_logical_names)
        self.assertIn("noisetex", patched.input_logical_names)
        self.assertIn("custom_customNoiseTex", patched.input_logical_names)
        self.assertIn("custom_layoutNoBindingTex", patched.input_logical_names)

    def test_cli_invocation(self) -> None:
        out_dir = self.tmpdir / "cli_out"
        proc = subprocess.run(
            [
                sys.executable,
                str(_REPO_ROOT / "studio" / "mclpack_convert.py"),
                "--input",
                str(_ensure_fixture()),
                "--output",
                str(out_dir),
                "--zip",
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("PASSED", proc.stdout)
        self.assertTrue((out_dir / "MiniVibrant.mclpack.zip").is_file())

    def test_world0_override_high_pass_indices_and_recursive_options(self) -> None:
        pack_root = self.tmpdir / "World0Pack"
        (pack_root / "shaders" / "world0").mkdir(parents=True)
        (pack_root / "shaders" / "world-1").mkdir(parents=True)
        (pack_root / "shaders" / "world1").mkdir(parents=True)
        (pack_root / "shaders" / "include").mkdir(parents=True)

        (pack_root / "shaders" / "shaders.properties").write_text(
            "profile.POTATO = !ENABLE_EXTRA\n"
            "profile.LOW = profile.POTATO EXTRA_AMT=0.2\n"
            "profile.ULTRA = profile.LOW ENABLE_EXTRA EXTRA_AMT=0.9\n"
            "sliders = EXTRA_AMT\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "settings.glsl").write_text(
            "#define ENABLE_EXTRA // [false true]\n"
            "#define EXTRA_AMT 0.5 // [0.0 0.2 0.5 0.9 1.0]\n",
            encoding="utf-8",
        )
        # Generate 40 extra sliders to verify customParams[0..31] cap is enforced.
        extra_defs = "\n".join(f"#define OPT_{i} 0.5 // [0.0 0.5 1.0]" for i in range(40))
        (pack_root / "shaders" / "include" / "many_opts.glsl").write_text(extra_defs + "\n", encoding="utf-8")
        (pack_root / "shaders" / "shaders.properties").write_text(
            (pack_root / "shaders" / "shaders.properties").read_text(encoding="utf-8")
            + " " + " ".join(f"OPT_{i}" for i in range(40)) + "\n",
            encoding="utf-8",
        )
        # Root final should be overridden by world0/final.
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\nvoid main() { gl_FragColor = vec4(1.0, 0.0, 0.0, 1.0); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "world0" / "composite22.fsh").write_text(
            '#version 330 compatibility\n#include "/settings.glsl"\n'
            "uniform sampler2D colortex0;\nin vec2 texcoord;\nlayout(location = 0) out vec3 out_col;\n"
            "void main() { vec3 c = texture(colortex0, texcoord).rgb * EXTRA_AMT; out_col = c; }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "world0" / "final.fsh").write_text(
            '#version 330 compatibility\n#include "/settings.glsl"\n'
            "uniform sampler2D colortex0;\nin vec2 texcoord;\nlayout(location = 0) out vec4 out_col;\n"
            "void main() { out_col = vec4(texture(colortex0, texcoord).rgb, 1.0); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "world-1" / "final.fsh").write_text(
            "#version 120\nvoid main() { gl_FragColor = vec4(0.5, 0.0, 0.0, 1.0); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "world1" / "final.fsh").write_text(
            "#version 120\nvoid main() { gl_FragColor = vec4(0.0, 0.0, 0.5, 1.0); }\n",
            encoding="utf-8",
        )

        res = convert_pack(pack_root, self.tmpdir / "out_w0", make_zip=False, enable_spirv_opt=True)
        self.assertTrue(res.success, f"{res.validation.errors} / {res.report}")
        self.assertEqual(res.report["overworld_mode"], "world0")
        self.assertEqual([p["name"] for p in res.manifest["passes"]], ["composite22", "final"])
        self.assertEqual(res.report["profile_order"], ["Potato", "Low", "Ultra"])
        # Uniform slots MUST never exceed 32.
        uniform_opts = [o for o in res.manifest["options"] if o["binding"] == "uniform"]
        self.assertLessEqual(len(uniform_opts), 32)
        self.assertGreaterEqual(res.report["total_options_discovered"], 42)
        deferred_names = {p["name"] for p in res.report["passes"] if p["status"] == "deferred"}
        self.assertIn("world-1/final", deferred_names)
        self.assertIn("world1/final", deferred_names)


    def test_exposure_varying_default_and_validator_rejects_black_final(self) -> None:
        # 1. Verify `varying float exposure;` defaults to 1.0 (not 0.0) so final.metal keeps live texture sampling.
        pack_root = self.tmpdir / "exposure_pack"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex1;\n"
            "varying vec2 texcoord;\n"
            "varying float exposure;\n"
            "void main() {\n"
            "    vec3 c = texture2D(colortex1, texcoord).rgb * vec3(exposure);\n"
            "    gl_FragData[0] = vec4(c, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res = convert_pack(pack_root, self.tmpdir / "out_exp", make_zip=False, enable_spirv_opt=True)
        self.assertTrue(res.success, f"Conversion failed: {res.validation.errors}")
        final_msl = (Path(res.output_dir) / "shaders" / "final.metal").read_text(encoding="utf-8")
        self.assertIn("_mrtx_tex_colortex1", final_msl)
        self.assertNotIn("_mrtx_unused_tex_colortex1", final_msl)
        self.assertIn("_mrtx_finite4(", final_msl)
        self.assertIn("_mrtx_powr(", final_msl)

        # 2. Verify validator rejects constant-black final.metal with 0 used texture inputs.
        bad_dir = self.tmpdir / "bad_black_final"
        (bad_dir / "shaders").mkdir(parents=True)
        bad_final = (
            Path(res.output_dir) / "shaders" / "final.metal"
        ).read_text(encoding="utf-8")
        bad_final = re.sub(
            r"fragment\s+float4\s+mrtx_final_fs\s*\(.*?\)\s*\{.*\}",
            "fragment float4 mrtx_final_fs(\n"
            "    FullscreenOut in [[stage_in]],\n"
            "    constant MRTXFrameUniforms& mrtx_u [[buffer(0)]],\n"
            "    texture2d<float> _mrtx_unused_tex_colortex1 [[texture(0)]]\n"
            ") {\n"
            "    return float4(0.0, 0.0, 0.0, 1.0);\n"
            "}",
            bad_final,
            flags=re.DOTALL,
        )
        (bad_dir / "shaders" / "final.metal").write_text(bad_final, encoding="utf-8")
        manifest = json.loads((Path(res.output_dir) / "manifest.json").read_text(encoding="utf-8"))
        (bad_dir / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        val = validate_mclpack(bad_dir)
        self.assertFalse(val.passed)
        self.assertTrue(any("0 used texture inputs" in e or "constant black" in e for e in val.errors), val.errors)


    def test_safe_math_wrappers_and_finite_return_sanitizer(self) -> None:
        pack_root = self.tmpdir / "nan_math_pack"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    vec3 c = texture2D(colortex0, texcoord).rgb;\n"
            "    c = pow(c - vec3(0.5), vec3(0.25)) + vec3(sqrt(c.r - 0.5)) + normalize(c - c);\n"
            "    gl_FragData[0] = vec4(c, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res = convert_pack(pack_root, self.tmpdir / "out_nan", make_zip=False, enable_spirv_opt=True)
        self.assertTrue(res.success, f"Conversion failed: {res.validation.errors}")
        msl = (Path(res.output_dir) / "shaders" / "final.metal").read_text(encoding="utf-8")
        self.assertIn("static inline float4 _mrtx_finite4(", msl)
        self.assertIn("static inline float3 _mrtx_powr(", msl)
        self.assertIn("_mrtx_powr(", msl)
        self.assertIn("_mrtx_sqrt(", msl)
        self.assertIn("_mrtx_norm(", msl)
        self.assertIn("return _mrtx_finite4(", msl)

    def test_v050_gbuffer_contract_safe_math_and_reinhard_gain(self) -> None:
        # 1. MakeUp-style pack: deferred reads colortex1 (not colortex0) -> sceneColorSlot == 1.
        mk = self.tmpdir / "mk_contract"
        (mk / "shaders").mkdir(parents=True)
        (mk / "shaders" / "deferred.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex1;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    vec4 blockColor = texture2D(colortex1, texcoord);\n"
            "    /* DRAWBUFFERS:14 */\n"
            "    gl_FragData[0] = blockColor;\n"
            "    gl_FragData[1] = blockColor;\n"
            "}\n",
            encoding="utf-8",
        )
        (mk / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex1;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    vec3 c = texture2D(colortex1, texcoord).rgb;\n"
            "    c = vec3(log(c.r), log2(c.g), acos(c.b) + asin(c.r));\n"
            "    gl_FragData[0] = vec4(c, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res_mk = convert_pack(mk, self.tmpdir / "out_mk", make_zip=False, runtime_target="v0.6")
        self.assertTrue(res_mk.success, f"mk errors: {res_mk.validation.errors}")
        gc = res_mk.manifest["gbufferContract"]
        self.assertEqual(gc["sceneColorSlot"], 1)
        f_msl = (Path(res_mk.output_dir) / "shaders" / "final.metal").read_text(encoding="utf-8")
        for sym in ("_mrtx_log(", "_mrtx_log2(", "_mrtx_acos(", "_mrtx_asin("):
            self.assertIn(sym, f_msl)

        # 2. SEUS-v11 style: CalculateExposure (*= 350.0) + *= 50.0 * normalized + recommendedExposure < 1.0.
        s11 = self.tmpdir / "s11_contract"
        (s11 / "shaders").mkdir(parents=True)
        (s11 / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void CalculateExposure(inout vec3 color) { color *= 0.617; color *= 350.0; }\n"
            "vec3 reinhard_inverse(vec3 rgb) { return rgb / (1.0 - rgb); }\n"
            "void main() {\n"
            "    vec3 color = texture2D(colortex0, texcoord).rgb;\n"
            "    CalculateExposure(color);\n"
            "    color *= 50.0 * 1.0;\n"
            "    gl_FragData[0] = vec4(reinhard_inverse(clamp(color, 0.0, 1.0)), 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res_s11 = convert_pack(s11, self.tmpdir / "out_s11", make_zip=False, runtime_target="v0.6")
        self.assertTrue(res_s11.success, f"s11 errors: {res_s11.validation.errors}")
        self.assertLess(res_s11.manifest["gbufferContract"]["recommendedExposure"], 1.0)
        final_s11 = res_s11.report["passes"][-1]
        self.assertIn("tone_gain_normalized", final_s11["compatibility_tags"])
        s11_msl = (Path(res_s11.output_dir) / "shaders" / "final.metal").read_text(encoding="utf-8")
        self.assertNotIn("* 350.0", s11_msl)
        self.assertIn("0.001000000047497451305389404296875", s11_msl)

    def test_v051_fastmath_proof_bitmask_fp16_mrt_sanitizer(self) -> None:
        pack_root = self.tmpdir / "fp16_mrt_pack"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 330\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "/* DRAWBUFFERS:01 */\n"
            "layout(location = 0) out vec4 outColor;\n"
            "layout(location = 1) out vec4 outData;\n"
            "void main() {\n"
            "    vec3 c = texture(colortex0, texcoord).rgb;\n"
            "    float e = exp(c.r * 100.0) + exp2(c.g * 80.0);\n"
            "    outColor = vec4(c * e, 1.0);\n"
            "    outData = vec4(1e6, -1e6, pow(c.b, 2.2), 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 330\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "layout(location = 0) out vec4 outColor;\n"
            "void main() {\n"
            "    outColor = texture(colortex0, texcoord);\n"
            "}\n",
            encoding="utf-8",
        )
        res = convert_pack(pack_root, self.tmpdir / "out_fp16_mrt", make_zip=False, runtime_target="v0.6")
        self.assertTrue(res.success, f"Conversion failed: {res.validation.errors}")
        self.assertEqual(res.report["studio_version"], "0.6.0")
        msl = (Path(res.output_dir) / "shaders" / "composite.metal").read_text(encoding="utf-8")
        for token in (
            "as_type<uint4>",
            "0x7F800000u",
            "65000.0f",
            "_mrtx_exp(",
            "_mrtx_exp2(",
            "_mrtx_powr(",
            "_mrtx_finite4(",
            "struct MRTXFragOut",
        ):
            self.assertIn(token, msl, f"Missing {token} in generated composite.metal")
        self.assertGreaterEqual(msl.count("_mrtx_finite4("), 2)

    def test_v052_comp_af_error_inicecaves_and_seus_matid_tolerance(self) -> None:
        # 1. Complementary-style: #ifdef MC_ANISOTROPIC_FILTERING must NOT trigger,
        #    and an in-body `float inIceCaves = 0.0;` must not collide with fallback globals.
        comp = self.tmpdir / "comp_v052"
        (comp / "shaders").mkdir(parents=True)
        (comp / "shaders" / "final.fsh").write_text(
            "#version 130\n"
            "uniform sampler2D colortex0;\n"
            "uniform float inIceCaves;\n"
            "in vec2 texcoord;\n"
            "#ifdef MC_ANISOTROPIC_FILTERING\n"
            "#error Should never trigger when AF is disabled!\n"
            "#endif\n"
            "float inIceCaves = 0.0;\n"
            "void main() {\n"
            "    vec3 c = texture2D(colortex0, texcoord).rgb + vec3(inIceCaves);\n"
            "    gl_FragColor = vec4(c, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res_c = convert_pack(comp, self.tmpdir / "out_comp_v052", make_zip=False, runtime_target="v0.6")
        self.assertTrue(res_c.success, f"comp v052 errors: {res_c.validation.errors} / {res_c.report['passes']}")
        self.assertEqual(res_c.report["studio_version"], "0.6.0")
        self.assertEqual(res_c.report["passes"][0]["status"], "converted")

        # 2. SEUS-Renewed-style: `if (matID == ID)` rewritten to float-tolerance check.
        sr = self.tmpdir / "seus_v052"
        (sr / "shaders").mkdir(parents=True)
        (sr / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "uniform sampler2D colortex3;\n"
            "varying vec2 texcoord;\n"
            "float GetMaterialMask(const in int ID, in float matID) {\n"
            "    if (matID > 254.0) matID = 0.0;\n"
            "    if (matID == ID) return 1.0;\n"
            "    else return 0.0;\n"
            "}\n"
            "void main() {\n"
            "    vec3 c = texture2D(colortex0, texcoord).rgb;\n"
            "    float land = GetMaterialMask(1, texture2D(colortex3, texcoord).b * 255.0);\n"
            "    gl_FragColor = vec4(c * land, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res_s = convert_pack(sr, self.tmpdir / "out_seus_v052", make_zip=False, runtime_target="v0.6")
        self.assertTrue(res_s.success, f"seus v052 errors: {res_s.validation.errors} / {res_s.report['passes']}")
        self.assertIn("matid_float_tolerance", res_s.report["passes"][0]["compatibility_tags"])
        sr_msl = (Path(res_s.output_dir) / "shaders" / "final.metal").read_text(encoding="utf-8")
        self.assertIn("0.5", sr_msl)

    def test_v053_seus_sun_dir_comp_bloom_clamp_and_photon_vl_fallback(self) -> None:
        from studio.converter.glsl_patcher import patch_fragment_pass

        # 1. SEUS-Renewed style: direction varyings must be unit-length, never RGB colors.
        p_sun = patch_fragment_pass(
            pass_name="composite2",
            expanded_source=(
                "#version 120\n"
                "uniform sampler2D colortex0;\n"
                "varying vec4 texcoord;\n"
                "varying vec3 worldSunVector;\n"
                "varying vec3 lightVector;\n"
                "varying vec3 colorSunlight;\n"
                "void main() {\n"
                "    float d = dot(normalize(vec3(texcoord.xy, 1.0)), worldSunVector) + dot(lightVector, vec3(0.0, 1.0, 0.0));\n"
                "    gl_FragColor = vec4(colorSunlight * d, 1.0);\n"
                "}\n"
            ),
            option_by_glsl={},
            prior_buffer_outputs={},
            runtime_target="v0.6",
        )
        self.assertIn("const vec3 worldSunVector = vec3(0.3809, 0.8020, 0.4611);", p_sun.glsl_source)
        self.assertIn("const vec3 lightVector = vec3(0.3809, 0.8020, 0.4611);", p_sun.glsl_source)
        self.assertIn("const vec3 colorSunlight = vec3(1.0, 0.94, 0.86);", p_sun.glsl_source)

        # 2. Complementary style: BLOOM_STRENGTH 10.00 outlier stripped + mix clamped to [0, 1].
        comp = self.tmpdir / "comp_v053"
        (comp / "shaders").mkdir(parents=True)
        (comp / "shaders" / "shaders.properties").write_text(
            "texture.deferred.depthtex2 = minecraft:textures/environment/clouds.png\n",
            encoding="utf-8",
        )
        (comp / "shaders" / "final.fsh").write_text(
            "#version 130\n"
            "#define BLOOM_STRENGTH 0.12 //[0.027 0.06 0.12 0.32 10.00]\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "void main() {\n"
            "    vec3 color = texture2D(colortex0, texcoord).rgb;\n"
            "    vec3 blur = color * 0.5;\n"
            "    float bloomStrength = BLOOM_STRENGTH;\n"
            "    color = mix(color, blur, bloomStrength);\n"
            "    gl_FragColor = vec4(color, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        res_c = convert_pack(comp, self.tmpdir / "out_comp_v053", make_zip=False, runtime_target="v0.6")
        self.assertTrue(res_c.success, f"comp v053 failed: {res_c.validation.errors}")
        self.assertEqual(res_c.report["studio_version"], "0.6.0")
        self.assertIn("bloom_mix_clamped", res_c.report["passes"][0]["compatibility_tags"])
        bloom_opts = [o for o in res_c.manifest["options"] if "bloom_strength" in o["id"].lower()]
        if bloom_opts:
            self.assertLessEqual(bloom_opts[0]["max"], 1.0)
        mc_luts = [l for l in res_c.manifest["luts"] if str(l.get("path", "")).startswith("minecraft:")]
        self.assertEqual(len(mc_luts), 1)
        self.assertEqual(mc_luts[0].get("source_type"), "minecraft_builtin")

        # 3. Photon style: composite1 reading colortex6_deferred3 replaces fog_transmittance with vec3(1.0).
        p_ph = patch_fragment_pass(
            pass_name="composite1",
            expanded_source=(
                "#version 330\n"
                "uniform sampler2D colortex0;\n"
                "uniform sampler2D colortex6;\n"
                "uniform sampler2D colortex7;\n"
                "in vec2 uv;\n"
                "vec4 smooth_filter(sampler2D s, vec2 c) { return texture(s, c); }\n"
                "out vec4 fragColor;\n"
                "void main() {\n"
                "    vec3 fog_transmittance = smooth_filter(colortex6, uv).rgb;\n"
                "    vec3 fog_scattering = smooth_filter(colortex7, uv).rgb;\n"
                "    fragColor = vec4(texture(colortex0, uv).rgb * fog_transmittance + fog_scattering, 1.0);\n"
                "}\n"
            ),
            option_by_glsl={},
            runtime_target="v0.6",
            prior_buffer_outputs={"colortex6": "colortex6_deferred3"},
        )
        self.assertIn("vl_fog_identity_fallback", p_ph.compatibility_tags)
        self.assertIn("vec3 fog_transmittance = vec3(1.0);", p_ph.glsl_source)
        self.assertIn("vec3 fog_scattering = vec3(0.0);", p_ph.glsl_source)

    def test_v060_live_ubos_vsh_lift_shadow2d_gdepthtex_and_seus_spheremap(self) -> None:
        from studio.converter.contract import (
            EXTENDED_UNIFORMS_SIZE,
            FRAME_UNIFORMS_SIZE,
            SHADOW_UNIFORMS_SIZE,
        )

        self.assertEqual((FRAME_UNIFORMS_SIZE, EXTENDED_UNIFORMS_SIZE, SHADOW_UNIFORMS_SIZE), (368, 592, 256))

        pack_root = self.tmpdir / "seus_like_v060"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "Common.inc").write_text(
            "vec2 EncodeNormal(vec3 normal) { float p = sqrt(normal.z * 8.0 + 8.0); return vec2(normal.xy / p + 0.5); }\n"
            "vec3 DecodeNormal(vec2 enc) { vec2 fenc = enc * 4.0 - 2.0; float f = dot(fenc, fenc); float g = sqrt(1.0 - f / 4.0); return vec3(fenc * g, 1.0 - f / 2.0); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.vsh").write_text(
            "#version 120\n"
            "varying vec4 texcoord;\n"
            "varying float timeNoon;\n"
            "varying vec3 worldSunVector;\n"
            "uniform mat4 shadowModelViewInverse;\n"
            "uniform vec3 upPosition;\n"
            "uniform vec3 sunPosition;\n"
            "float clamp01(float x)\n{\n    return clamp(x, 0.0, 1.0);\n}\n"
            "void main() {\n"
            "    gl_Position = ftransform();\n"
            "    texcoord = gl_MultiTexCoord0;\n"
            "    texcoord.x *= 0.51;\n"
            "    worldSunVector = normalize((shadowModelViewInverse * vec4(0.0, 0.0, 1.0, 0.0)).xyz);\n"
            "    timeNoon = clamp01(dot(normalize(upPosition), normalize(sunPosition)));\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 120\n"
            '#include "Common.inc"\n'
            "/* DRAWBUFFERS:46 */\n"
            "uniform sampler2D colortex0;\n"
            "uniform sampler2D gnormal;\n"
            "uniform sampler2D gdepthtex;\n"
            "uniform sampler2D noisetex;\n"
            "uniform sampler2DShadow shadow;\n"
            "uniform sampler2D shadowtex1;\n"
            "uniform mat4 gbufferModelViewInverse;\n"
            "uniform mat4 shadowModelView;\n"
            "uniform mat4 shadowProjection;\n"
            "varying vec4 texcoord;\n"
            "varying float timeNoon;\n"
            "varying vec3 worldSunVector;\n"
            "void main() {\n"
            "    vec3 n = DecodeNormal(texture2D(gnormal, texcoord.st).xy);\n"
            "    float d = texture2D(gdepthtex, texcoord.st).x;\n"
            "    float noise = texture2D(noisetex, texcoord.st * 2.5).x;\n"
            "    vec4 worldposition = gbufferModelViewInverse * vec4(texcoord.st * 2.0 - 1.0, d * 2.0 - 1.0, 1.0);\n"
            "    worldposition = shadowModelView * worldposition;\n"
            "    worldposition = shadowProjection * worldposition;\n"
            "    worldposition /= max(worldposition.w, 1e-4);\n"
            "    float distortFactor = 0.5;\n"
            "    worldposition.xy *= 0.95f / distortFactor;\n"
            "    worldposition.z = mix(worldposition.z, 0.5, 0.8);\n"
            "    worldposition = worldposition * 0.5 + 0.5;\n"
            "    float sh = shadow2D(shadow, worldposition.xyz).x;\n"
            "    float sh1 = texture2D(shadowtex1, worldposition.xy).x;\n"
            "    vec3 lit = texture2D(colortex0, texcoord.st).rgb * (0.2 + 0.8 * sh * timeNoon) * (0.9 + 0.1 * sh1);\n"
            "    gl_FragData[0] = vec4(n.xy, noise, 1.0);\n"
            "    gl_FragData[1] = vec4(lit * max(dot(n, worldSunVector), 0.1), 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex6;\n"
            "varying vec4 texcoord;\n"
            "void main() { gl_FragColor = vec4(texture2D(colortex6, texcoord.st).rgb, 1.0); }\n",
            encoding="utf-8",
        )
        res = convert_pack(pack_root, self.tmpdir / "out_v060", make_zip=True, runtime_target="v0.8")
        self.assertTrue(res.success, f"v0.6.0 test failed: {res.validation.errors} / {res.report['passes']}")
        self.assertEqual(res.manifest["gbufferContract"]["normalEncoding"], "seus_spheremap")
        comp_pass = next(p for p in res.manifest["passes"] if p["name"] == "composite")
        comp_rep = next(p for p in res.report["passes"] if p["name"] == "composite")
        self.assertIn("depthtex0", comp_pass["inputs"])
        self.assertIn("shadowtex0", comp_pass["inputs"])
        self.assertIn("shadowtex1", comp_pass["inputs"])
        self.assertTrue(comp_rep["uses_extended_uniforms"])
        self.assertTrue(comp_rep["uses_shadow_uniforms"])
        self.assertIn("timeNoon", comp_rep["vsh_varyings_lifted"])
        self.assertIn("worldSunVector", comp_rep["vsh_varyings_lifted"])
        for tag in ("shadow2d_sw_compare", "vsh_varyings_lifted", "noisetex_repeat_wrap", "vv_shadow_linear_ortho"):
            self.assertIn(tag, comp_rep["compatibility_tags"])
        comp_msl = (Path(res.output_dir) / "shaders" / "composite.metal").read_text(encoding="utf-8")
        self.assertIn("[[buffer(0)]]", comp_msl)
        self.assertIn("[[buffer(1)]]", comp_msl)
        self.assertIn("[[buffer(2)]]", comp_msl)
        self.assertIn("struct MRTXExtendedUniforms", comp_msl)
        self.assertIn("struct MRTXShadowUniforms", comp_msl)
        self.assertIn("texture2d<float> _mrtx_tex_depthtex0", comp_msl)
        self.assertIn("fract(", comp_msl)

    def test_m1_formats_gaux_directives_and_drawbuffers(self) -> None:
        from studio.converter.glsl_patcher import _parse_drawbuffers
        from studio.converter.pipeline import sanitize_pack_id

        # 1. Versioned naming for universal target.
        self.assertEqual(
            sanitize_pack_id("SEUS-Renewed-v1.0.1.zip", preserve_version=True, target_suffix="universal"),
            "SEUS-Renewed-v1.0.1_universal",
        )
        self.assertEqual(
            sanitize_pack_id("BSL_v10.1.10.zip", preserve_version=True, target_suffix="universal"),
            "BSL_v10.1.10_universal",
        )
        self.assertEqual(sanitize_pack_id("MiniVibrant_Java.zip"), "MiniVibrant")

        # 2. Conditional DRAWBUFFERS & RENDERTARGETS parsing across #if branches.
        src_cond = (
            "// /* DRAWBUFFERS:76543210 */\n"
            "#if 0\n"
            "/* DRAWBUFFERS:012345 */\n"
            "#endif\n"
            "#if MC_VERSION >= 260400\n"
            "/* DRAWBUFFERS:01234 */\n"
            "#else\n"
            "/* DRAWBUFFERS:06 */\n"
            "#ifdef EXTRA_NORMAL\n"
            "/* DRAWBUFFERS:064 */\n"
            "#endif\n"
            "#endif\n"
        )
        self.assertEqual(_parse_drawbuffers(src_cond), [0, 6, 4])

        src_rt = (
            "/* DRAWBUFFERS:01 */\n"
            "#ifdef USE_RT\n"
            "/* RENDERTARGETS: 0, 2, 11 */\n"
            "#endif\n"
        )
        self.assertEqual(_parse_drawbuffers(src_rt), [0, 2, 11])

        src_tie = "/* DRAWBUFFERS:01 */\n/* RENDERTARGETS: 0, 4 */\n"
        self.assertEqual(_parse_drawbuffers(src_tie), [0, 4])

        # 3. Full colortex format preservation + gaux1..4Format + clear/mipmap/flip/blend/alphaTest/depthWrite/culling/shadow.
        props = (
            "colortex0Format=R8\n"
            "colortex1Format=RG8\n"
            "colortex2Format=RGBA8\n"
            "colortex3Format=RGBA8_SNORM\n"
            "colortex8Format=R16F\n"
            "colortex9Format=RG16F\n"
            "colortex10Format=RGBA16F\n"
            "colortex11Format=R32F\n"
            "colortex12Format=RG32F\n"
            "colortex13Format=RGBA32F\n"
            "colortex14Format=RGB10_A2\n"
            "colortex15Format=R11F_G11F_B10F\n"
            "colortex0.clear=false\n"
            "colortex0.clearColor=0.1 0.2 0.3 1.0\n"
            "colortex2.mipmap=true\n"
            "flip.composite.colortex0=true\n"
            "flip.composite.colortex1=false\n"
            "blend.gbuffers_water=src_alpha one_minus_src_alpha one zero\n"
            "alphaTest.gbuffers_terrain=greater 0.1\n"
            "depthWrite.gbuffers_water=false\n"
            "culling.gbuffers_terrain=back\n"
            "culling.gbuffers_water=off\n"
            "shadowMapResolution=1024\n"
            "shadowDistance=96.0\n"
            "sunPathRotation=-30.0\n"
            "shadowHardwareFiltering=true\n"
            "shadowHardwareFiltering1=false\n"
        )
        glsl_src = (
            "const int gaux1Format = RG16F; // colortex4\n"
            "const int gaux2Format = RGB10_A2;\n"
            "const int gaux3Format = R11F_G11F_B10F;\n"
            "const int gaux4Format = MY_UNKNOWN_FMT;\n"
            "const bool colortex4Clear = false;\n"
            "const vec4 colortex4ClearColor = vec4(0.5, 0.5, 0.5, 1.0);\n"
            "const bool colortex5MipmapEnabled = true;\n"
            "const int shadowMapResolution = 4096;\n"
        )
        cfg = build_pack_config("M1Pack", props, "", [glsl_src])
        expected_fmts = {
            "colortex0": "r8",
            "colortex1": "rg8",
            "colortex2": "rgba8",
            "colortex3": "rgba8_snorm",
            "colortex4": "rg16f",
            "colortex5": "rgb10_a2",
            "colortex6": "r11f_g11f_b10f",
            "colortex7": "rgba16f",
            "colortex8": "r16f",
            "colortex9": "rg16f",
            "colortex10": "rgba16f",
            "colortex11": "r32f",
            "colortex12": "rg32f",
            "colortex13": "rgba32f",
            "colortex14": "rgb10_a2",
            "colortex15": "r11f_g11f_b10f",
        }
        for k, v in expected_fmts.items():
            self.assertEqual(cfg.colortex_formats.get(k), v, f"{k} mismatch")

        self.assertEqual(cfg.colortex_clear["colortex0"], False)
        self.assertEqual(cfg.colortex_clear["colortex4"], False)
        self.assertEqual(cfg.colortex_clear_colors["colortex0"], [0.1, 0.2, 0.3, 1.0])
        self.assertEqual(cfg.colortex_clear_colors["colortex4"], [0.5, 0.5, 0.5, 1.0])
        self.assertEqual(cfg.colortex_mipmaps["colortex2"], True)
        self.assertEqual(cfg.colortex_mipmaps["colortex5"], True)
        self.assertEqual(cfg.flip_buffers_by_pass["composite"], ["colortex0"])
        self.assertEqual(
            cfg.blend_by_pass["gbuffers_water"],
            {
                "enabled": True,
                "src_rgb": "src_alpha",
                "dst_rgb": "one_minus_src_alpha",
                "src_alpha": "one",
                "dst_alpha": "zero",
            },
        )
        self.assertEqual(cfg.alpha_test_by_pass["gbuffers_terrain"], {"enabled": True, "func": "greater", "ref": 0.1})
        self.assertEqual(cfg.depth_write_by_pass["gbuffers_water"], False)
        self.assertEqual(cfg.culling_by_pass["gbuffers_terrain"], "back")
        self.assertEqual(cfg.culling_by_pass["gbuffers_water"], "none")
        # shaders.properties shadowMapResolution=1024 overrides const 4096.
        self.assertEqual(
            cfg.shadow_config,
            {
                "resolution": 1024,
                "distance": 96.0,
                "sun_path_rotation": -30.0,
                "hardware_filtering": {"shadowtex0": True, "shadowtex1": False},
            },
        )

    def test_m1_universal_target_depthtex0_and_manifest_schema(self) -> None:
        pack_root = self.tmpdir / "UnivDemo_v1.2.3"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "shaders.properties").write_text(
            "colortex0Format=R11F_G11F_B10F\n"
            "colortex1Format=RG16F\n"
            "colortex0.clear=false\n"
            "colortex1.mipmap=true\n"
            "flip.composite.colortex0=true\n"
            "blend.composite=off\n"
            "alphaTest.composite=greater 0.25\n"
            "depthWrite.composite=false\n"
            "culling.composite=off\n"
            "shadowMapResolution=1024\n"
            "shadowDistance=80.0\n"
            "sunPathRotation=25.0\n"
            "shadowHardwareFiltering=true\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:01 */\n"
            "uniform sampler2D colortex0;\n"
            "uniform sampler2D depthtex0;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    float d = texture2D(depthtex0, texcoord).r;\n"
            "    vec3 c = texture2D(colortex0, texcoord).rgb;\n"
            "    gl_FragData[0] = vec4(c * (0.5 + 0.5 * d), 1.0);\n"
            "    gl_FragData[1] = vec4(d, d, 0.0, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    gl_FragColor = vec4(texture2D(colortex0, texcoord).rgb, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )

        res = convert_pack(pack_root, self.tmpdir / "out_univ", runtime_target="universal")
        self.assertTrue(res.success, f"universal convert failed: {res.validation.errors}")
        self.assertEqual(res.pack_id, "UnivDemo_v1.2.3_universal")
        self.assertTrue(Path(res.output_dir).name == "UnivDemo_v1.2.3_universal.mclpack")

        manifest = res.manifest
        self.assertEqual(manifest["format_version"], 2)
        self.assertEqual(manifest["runtime_target"], "universal")
        self.assertEqual(manifest["colortex_formats"]["colortex0"], "r11f_g11f_b10f")
        self.assertEqual(manifest["colortex_formats"]["colortex1"], "rg16f")
        self.assertEqual(manifest["colortex_clear"]["colortex0"], False)
        self.assertEqual(manifest["colortex_mipmaps"]["colortex1"], True)
        self.assertEqual(manifest["shadow"]["resolution"], 1024)
        self.assertEqual(manifest["shadow"]["distance"], 80.0)
        self.assertEqual(manifest["shadow"]["sun_path_rotation"], 25.0)
        self.assertEqual(manifest["shadow"]["hardware_filtering"], {"shadowtex0": True, "shadowtex1": True})

        comp_pass = next(p for p in manifest["passes"] if p["name"] == "composite")
        self.assertEqual(comp_pass["stage"], "composite")
        self.assertEqual(comp_pass["vertex_function"], "mrtx_fullscreen_vs")
        self.assertEqual(comp_pass["vertex_layout"], "fullscreen")
        self.assertEqual(comp_pass["pixel_format"], "r11f_g11f_b10f")
        self.assertEqual(comp_pass["blend"], {"enabled": False})
        self.assertEqual(comp_pass["alpha_test"], {"enabled": True, "func": "greater", "ref": 0.25})
        self.assertEqual(comp_pass["depth_write"], False)
        self.assertEqual(comp_pass["cull"], "none")
        self.assertEqual(comp_pass["flip_buffers"], ["colortex0"])

        final_pass = next(p for p in manifest["passes"] if p["name"] == "final")
        self.assertEqual(final_pass["stage"], "final")
        self.assertEqual(final_pass["vertex_function"], "mrtx_fullscreen_vs")
        self.assertEqual(final_pass["vertex_layout"], "fullscreen")

        # Crucial: universal mode emits hardware depth2d<float> for depthtex0.
        comp_msl = (Path(res.output_dir) / "shaders" / "composite.metal").read_text(encoding="utf-8")
        self.assertIn("depth2d<float> _mrtx_tex_depthtex0", comp_msl)
        self.assertNotIn("texture2d<float> _mrtx_tex_depthtex0", comp_msl)

        # Ensure validator rejects mismatched format_version=1 on universal target.
        bad_manifest_path = Path(res.output_dir) / "manifest.json"
        bad_m = dict(manifest)
        bad_m["format_version"] = 1
        bad_manifest_path.write_text(json.dumps(bad_m), encoding="utf-8")
        bad_val = validate_mclpack(res.output_dir)
        self.assertFalse(bad_val.passed)

    def test_m2_modern_iris_geometry_pack_universal(self) -> None:
        pack_root = self.tmpdir / "ModernIris_v1.0.0"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "shadow.vsh").write_text(
            "#version 330 core\n"
            "in vec3 vaPosition;\n"
            "in vec2 vaUV0;\n"
            "in vec4 vaColor;\n"
            "uniform mat4 modelViewMatrix;\n"
            "uniform mat4 projectionMatrix;\n"
            "out vec2 texcoord;\n"
            "out vec4 vcolor;\n"
            "void main() {\n"
            "    texcoord = vaUV0;\n"
            "    vcolor = vaColor;\n"
            "    gl_Position = projectionMatrix * modelViewMatrix * vec4(vaPosition, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "shadow.fsh").write_text(
            "#version 330 core\n"
            "uniform sampler2D gtexture;\n"
            "in vec2 texcoord;\n"
            "in vec4 vcolor;\n"
            "void main() {\n"
            "    vec4 albedo = texture(gtexture, texcoord) * vcolor;\n"
            "    if (albedo.a < 0.1) discard;\n"
            "    gl_FragData[0] = albedo;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_terrain.vsh").write_text(
            "#version 330 core\n"
            "in vec3 vaPosition;\n"
            "in vec4 vaColor;\n"
            "in vec2 vaUV0;\n"
            "in ivec2 vaUV2;\n"
            "in vec3 vaNormal;\n"
            "in vec2 mc_Entity;\n"
            "in vec4 at_tangent;\n"
            "uniform mat4 modelViewMatrix;\n"
            "uniform mat4 modelViewMatrixInverse;\n"
            "uniform mat4 projectionMatrix;\n"
            "uniform mat3 normalMatrix;\n"
            "uniform vec3 chunkOffset;\n"
            "out vec2 texcoord;\n"
            "out vec2 lmcoord;\n"
            "out vec4 vcolor;\n"
            "flat out float matId;\n"
            "out vec3 viewNormal;\n"
            "void main() {\n"
            "    texcoord = vaUV0;\n"
            "    lmcoord = vec2(vaUV2) * (1.0 / 240.0);\n"
            "    vcolor = vaColor;\n"
            "    matId = mc_Entity.x;\n"
            "    vec4 mvPos = modelViewMatrix * vec4(vaPosition + chunkOffset, 1.0);\n"
            "    vec4 worldCheck = modelViewMatrixInverse * mvPos;\n"
            "    viewNormal = normalize(normalMatrix * vaNormal) + vec3(worldCheck.x * 0.0);\n"
            "    gl_Position = projectionMatrix * mvPos;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_terrain.fsh").write_text(
            "#version 330 core\n"
            "/* RENDERTARGETS: 0,1,2 */\n"
            "uniform sampler2D gtexture;\n"
            "uniform sampler2D lightmap;\n"
            "uniform sampler2D normals;\n"
            "uniform sampler2D specular;\n"
            "in vec2 texcoord;\n"
            "in vec2 lmcoord;\n"
            "in vec4 vcolor;\n"
            "flat in float matId;\n"
            "in vec3 viewNormal;\n"
            "in float unwrittenExtra;\n"
            "void main() {\n"
            "    vec4 albedo = texture(gtexture, texcoord) * vcolor;\n"
            "    if (albedo.a < 0.1) discard;\n"
            "    vec4 lm = texture(lightmap, lmcoord);\n"
            "    vec3 nTex = texture(normals, texcoord).rgb;\n"
            "    vec3 spTex = texture(specular, texcoord).rgb;\n"
            "    vec4 tanV = at_tangent;\n"
            "    vec3 geoN = gl_Normal;\n"
            "    gl_FragData[0] = vec4(albedo.rgb + spTex * 0.01, albedo.a);\n"
            "    gl_FragData[1] = vec4(lm.rg, unwrittenExtra, 1.0);\n"
            "    gl_FragData[2] = vec4(normalize(geoN + nTex * 0.01 + tanV.xyz * 0.01 + viewNormal * 0.01) * 0.5 + 0.5, matId);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "deferred.fsh").write_text(
            "#version 330 core\n"
            "/* RENDERTARGETS: 0 */\n"
            "uniform sampler2D colortex0;\n"
            "uniform sampler2D colortex1;\n"
            "uniform sampler2D colortex2;\n"
            "uniform sampler2D depthtex0;\n"
            "in vec2 texcoord;\n"
            "void main() {\n"
            "    vec3 c = texture(colortex0, texcoord).rgb * (0.2 + 0.8 * texture(colortex1, texcoord).r);\n"
            "    float d = texture(depthtex0, texcoord).r;\n"
            "    gl_FragData[0] = vec4(c * (0.8 + 0.2 * d) + texture(colortex2, texcoord).rgb * 0.01, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 330 core\n"
            "/* RENDERTARGETS: 0 */\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "void main() { gl_FragData[0] = texture(colortex0, texcoord); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 330 core\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "void main() { gl_FragColor = texture(colortex0, texcoord); }\n",
            encoding="utf-8",
        )

        res = convert_pack(pack_root, self.tmpdir / "out_iris", runtime_target="universal")
        self.assertTrue(res.success, f"Modern Iris universal failed: {res.validation.errors} / {res.report['passes']}")
        by_name = {p["name"]: p for p in res.manifest["passes"]}
        for req in ("shadow", "gbuffers_terrain", "gbuffers_water", "deferred", "composite", "final"):
            self.assertIn(req, by_name, f"missing pass {req}")
        # gbuffers_water inherited via Iris fallback chain from gbuffers_terrain.
        self.assertEqual(by_name["gbuffers_water"]["source_program"], "gbuffers_terrain")
        self.assertEqual(by_name["gbuffers_terrain"]["source_program"], "gbuffers_terrain")
        self.assertEqual(by_name["gbuffers_terrain"]["inputs"][:4], ["lightmap", "gtexture", "normals", "specular"])
        self.assertEqual(by_name["gbuffers_terrain"]["vertex_function"], "mrtx_gbuffers_terrain_vs")
        self.assertEqual(by_name["gbuffers_terrain"]["vertex_layout"], "renderchunk")
        self.assertEqual(by_name["gbuffers_terrain"]["output_targets"], ["colortex0", "colortex1", "colortex2"])
        self.assertEqual(by_name["shadow"]["stage"], "shadow")
        self.assertEqual(by_name["shadow"]["vertex_function"], "mrtx_shadow_vs")

        terr_msl = (Path(res.output_dir) / "shaders" / "gbuffers_terrain.metal").read_text(encoding="utf-8")
        self.assertIn("MRTXRenderChunkVGlobal", terr_msl)
        self.assertIn("[[buffer(0)]]", terr_msl)
        self.assertIn("[[buffer(3)]]", terr_msl)
        self.assertIn("discard_fragment()", terr_msl)
        self.assertIn("dfdy(", terr_msl)
        self.assertIn("0.5 * (", terr_msl)
        self.assertIn("[[texture(0)]]", terr_msl)
        self.assertIn("[[texture(1)]]", terr_msl)
        self.assertIn("[[texture(2)]]", terr_msl)
        self.assertIn("[[texture(3)]]", terr_msl)
        self.assertNotIn("main0(", terr_msl)
        self.assertNotIn("fragment gbuffers_terrain_frag_out main", terr_msl)

        # Ensure vertex signature has no [[buffer(1)]] collision.
        vm = re.search(r"\bvertex\s+\w+\s+mrtx_gbuffers_terrain_vs\s*\((.*?)\)\s*\{", terr_msl, re.DOTALL)
        self.assertIsNotNone(vm)
        self.assertNotIn("[[buffer(1)]]", vm.group(1))

    def test_m2_legacy_optifine_geometry_pack_universal(self) -> None:
        pack_root = self.tmpdir / "LegacyOptiFine_v2.0"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "gbuffers_basic.vsh").write_text(
            "#version 120\n"
            "void main() {\n"
            "    gl_Position = ftransform();\n"
            "    gl_FrontColor = gl_Color;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_basic.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "void main() {\n"
            "    gl_FragData[0] = gl_Color;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "shadow.vsh").write_text(
            "#version 120\n"
            "void main() {\n"
            "    gl_Position = ftransform();\n"
            "    gl_TexCoord[0] = gl_TextureMatrix[0] * gl_MultiTexCoord0;\n"
            "    gl_FrontColor = gl_Color;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "shadow.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D texture;\n"
            "void main() {\n"
            "    vec4 c = texture2D(texture, gl_TexCoord[0].st) * gl_Color;\n"
            "    if (c.a < 0.1) discard;\n"
            "    gl_FragData[0] = c;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_terrain.vsh").write_text(
            "#version 120\n"
            "varying float fogD;\n"
            "void main() {\n"
            "    gl_Position = ftransform();\n"
            "    gl_ClipVertex = gl_Vertex;\n"
            "    gl_TexCoord[0] = gl_TextureMatrix[0] * gl_MultiTexCoord0;\n"
            "    gl_TexCoord[1] = gl_TextureMatrix[1] * gl_MultiTexCoord1;\n"
            "    gl_FrontColor = gl_Color;\n"
            "    gl_FogFragCoord = length(gl_Vertex.xyz);\n"
            "    fogD = gl_FogFragCoord;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_terrain.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:01 */\n"
            "uniform sampler2D texture;\n"
            "uniform sampler2D lightmap;\n"
            "varying float fogD;\n"
            "void main() {\n"
            "    vec4 albedo = texture2D(texture, gl_TexCoord[0].st) * gl_Color;\n"
            "    vec4 lm = texture2D(lightmap, gl_TexCoord[1].st);\n"
            "    if (albedo.a < 0.1) discard;\n"
            "    gl_FragData[0] = vec4(albedo.rgb * lm.rgb, albedo.a);\n"
            "    gl_FragData[1] = vec4(lm.rg, fogD * 0.01, gl_FogFragCoord * 0.01);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_water.vsh").write_text(
            "#version 120\n"
            "void main() {\n"
            "    gl_Position = ftransform();\n"
            "    gl_TexCoord[0] = gl_TextureMatrix[0] * gl_MultiTexCoord0;\n"
            "    gl_FrontColor = gl_Color;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_water.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "uniform sampler2D texture;\n"
            "void main() {\n"
            "    vec4 c = texture2D(texture, gl_TexCoord[0].st) * gl_Color;\n"
            "    gl_FragData[0] = vec4(c.rgb, 0.7);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "deferred.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() { gl_FragData[0] = texture2D(colortex0, texcoord); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() { gl_FragData[0] = texture2D(colortex0, texcoord); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() { gl_FragColor = texture2D(colortex0, texcoord); }\n",
            encoding="utf-8",
        )

        res = convert_pack(pack_root, self.tmpdir / "out_legacy", runtime_target="universal")
        self.assertTrue(res.success, f"Legacy OptiFine universal failed: {res.validation.errors} / {res.report['passes']}")
        by_name = {p["name"]: p for p in res.manifest["passes"]}
        for req in ("shadow", "gbuffers_skybasic", "gbuffers_terrain", "gbuffers_water", "deferred", "composite", "final"):
            self.assertIn(req, by_name, f"missing pass {req}")
        self.assertEqual(by_name["gbuffers_skybasic"]["source_program"], "gbuffers_basic")
        self.assertEqual(by_name["gbuffers_water"]["source_program"], "gbuffers_water")

        # Pure ftransform() camera pass must NOT double-convert Metal clip Z.
        terr_msl = (Path(res.output_dir) / "shaders" / "gbuffers_terrain.metal").read_text(encoding="utf-8")
        self.assertIn("u_modelViewProj", terr_msl)
        self.assertNotIn("0.5 * (gl_Position.z", terr_msl)
        self.assertIn("discard_fragment()", terr_msl)
        # Shadow pass MUST remap GL ortho Z [-1,1] -> Metal [0,1].
        sh_msl = (Path(res.output_dir) / "shaders" / "shadow.metal").read_text(encoding="utf-8")
        self.assertIn("shadowProjection", sh_msl)
        self.assertIn("0.5 * (", sh_msl)

    def test_m2_auto_repair_refuses_protected_geometry_builtins_and_z_math(self) -> None:
        from studio.converter.auto_repair import repair_glsl_errors

        bad_glsl = "#version 450\nvoid main() { vec3 p = vaPosition + mc_Entity.xyz + at_tangent.xyz + gl_Normal; }\n"
        err_log = (
            "ERROR: 0:2: 'vaPosition' : undeclared identifier\n"
            "ERROR: 0:2: 'mc_Entity' : undeclared identifier\n"
            "ERROR: 0:2: 'at_tangent' : undeclared identifier\n"
            "ERROR: 0:2: 'gl_Normal' : undeclared identifier\n"
            "ERROR: 0:2: 'modelViewMatrix' : undeclared identifier\n"
            "ERROR: 0:2: 'projectionMatrix' : undeclared identifier\n"
        )
        outcome = repair_glsl_errors(bad_glsl, err_log, is_geometry=True)
        self.assertFalse(outcome.changed)
        self.assertEqual(outcome.glsl_source, bad_glsl)

        # Numeric dry-run: OpenGL [-1, 1] NDC Z -> Metal [0, 1] NDC Z and inverse round-trip.
        near, far = 0.05, 512.0
        for z_view in (-near, -1.0, -10.0, -100.0, -far):
            w = -z_view
            # Standard RH OpenGL perspective Z row: z_gl = -(f+n)/(f-n)*z - 2fn/(f-n)
            z_gl = (-(far + near) / (far - near)) * z_view + (-2.0 * far * near / (far - near))
            z_metal = 0.5 * (z_gl + w)
            ndc_metal = z_metal / w
            self.assertGreaterEqual(ndc_metal, -1e-6)
            self.assertLessEqual(ndc_metal, 1.0 + 1e-6)
            z_gl_back = 2.0 * z_metal - w
            self.assertAlmostEqual(z_gl_back, z_gl, places=6)
        self.assertAlmostEqual(0.5 * ((-near + near) / near), 0.0, places=6)
        self.assertAlmostEqual(0.5 * ((far + far) / far), 1.0, places=6)

    def test_m3_matrix_varyings_shared_ifdef_vertex_sampler_and_frag_matrices(self) -> None:
        from studio.converter.pipeline import sanitize_pack_id

        self.assertEqual(
            sanitize_pack_id("ComplementaryReimagined_r5.10.1 (1)", preserve_version=True, target_suffix="universal"),
            "ComplementaryReimagined_r5.10.1_universal",
        )
        self.assertEqual(
            sanitize_pack_id("SEUS-Renewed-v1.0.1 (2)", preserve_version=True, target_suffix="universal"),
            "SEUS-Renewed-v1.0.1_universal",
        )

        pack_root = self.tmpdir / "SynthM3_r1.2.3 (1)"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "shaders.properties").write_text(
            "colortex0Format=RGBA16F\n"
            "colortex16Format=RGBA8\n",
            encoding="utf-8",
        )
        # gbuffers_terrain: tests mat3 varying slot stride, shared #ifdef multi-main + FSH `in` not shadowing
        # VSH `out spriteBounds`, unknown `attribute int blockEntityId`, active vertex `noisetex` helper call,
        # declaration-bearing `#ifdef`, macro RHS uniform/option rewriting, `#define nightVision` protection,
        # `#ifdef`-guarded uimage3D/imageStore, and geometry fragment `gl_ModelViewMatrix`.
        (pack_root / "shaders" / "gbuffers_terrain.vsh").write_text(
            "#version 120\n"
            "#define WATER_NORMAL 1\n"
            "#define USE_VOXEL_IMG 0\n"
            "#define ATM_ALT 64.0 // [32.0 64.0 128.0]\n"
            "#define ATM_FLAG 1\n"
            "attribute int blockEntityId;\n"
            "uniform sampler2D noisetex;\n"
            "uniform float frameTimeCounter;\n"
            "#define MY_TIME frameTimeCounter\n"
            "#define SHIFT_ALT (ATM_ALT * 0.001)\n"
            "varying mat3 tbnMat;\n"
            "varying vec2 afterMat;\n"
            "varying vec4 spriteBounds;\n"
            "varying vec2 texCoord;\n"
            "#if 0\n"
            "in vec4 spriteBounds;\n"
            "void main() { gl_Position = vec4(0.0); }\n"
            "#endif\n"
            "vec4 sampleNoise(in sampler2D tex, in vec2 uv) { return texture2D(tex, uv); }\n"
            "void main() {\n"
            "    float n = sampleNoise(noisetex, gl_MultiTexCoord0.xy + vec2(MY_TIME * 0.01, SHIFT_ALT)).r;\n"
            "    float nWrap = texture2D(noisetex, gl_MultiTexCoord0.xy * 2.0).g;\n"
            "    texCoord = gl_MultiTexCoord0.xy + vec2(float(blockEntityId) * 0.0 + (n + nWrap) * 0.01);\n"
            "    tbnMat = mat3(1.0);\n"
            "    afterMat = texCoord;\n"
            "    spriteBounds = vec4(0.0, 0.0, 1.0, 1.0);\n"
            "    gl_Position = ftransform();\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_terrain.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "#define WATER_NORMAL 1\n"
            "#define USE_VOXEL_IMG 0\n"
            "uniform sampler2D texture;\n"
            "uniform sampler2D lightmap;\n"
            "uniform float nightVision;\n"
            "uniform float screenBrightness;\n"
            "uniform float frameTimeCounter;\n"
            "#define MY_TIME frameTimeCounter\n"
            "varying mat3 tbnMat;\n"
            "varying vec2 afterMat;\n"
            "varying vec4 spriteBounds;\n"
            "varying vec2 texCoord;\n"
            "#if USE_VOXEL_IMG == 1\n"
            "layout(rgba16f) uniform uimage3D voxelImg;\n"
            "void writeVox() { imageStore(voxelImg, ivec3(0), uvec4(1)); }\n"
            "#endif\n"
            "void main() {\n"
            "    float nightVisionWithAddedSupport = screenBrightness > 1.0 ? 1.0 : nightVision;\n"
            "    #define nightVision nightVisionWithAddedSupport\n"
            "#ifdef WATER_NORMAL\n"
            "    vec3 waterNormalBase = vec3(0.0, 0.0, 1.0);\n"
            "#endif\n"
            "    vec4 mv = gl_ModelViewMatrix * vec4(afterMat, 0.0, 1.0);\n"
            "    vec3 c = texture2D(texture, texCoord).rgb * texture2D(lightmap, afterMat).rg.xxx;\n"
            "    c += tbnMat[0] * (0.001 * MY_TIME) + waterNormalBase * 0.01 + spriteBounds.xyz * 0.01;\n"
            "    gl_FragData[0] = vec4(c + vec3(nightVision * 0.01 + mv.x * 0.001), 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        # gbuffers_clouds: tests fragment void main0() normalization (no outputs written).
        (pack_root / "shaders" / "gbuffers_clouds.vsh").write_text(
            "#version 330 core\n"
            "in vec3 vaPosition;\n"
            "uniform mat4 modelViewMatrix;\n"
            "uniform mat4 projectionMatrix;\n"
            "void main() { gl_Position = projectionMatrix * modelViewMatrix * vec4(vaPosition, 1.0); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_clouds.fsh").write_text(
            "#version 330 core\n"
            "void main() { }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 330 core\n"
            "/* RENDERTARGETS: 0 */\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "void main() { gl_FragData[0] = texture(colortex0, texcoord); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 330 core\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "void main() { gl_FragColor = texture(colortex0, texcoord); }\n",
            encoding="utf-8",
        )

        res = convert_pack(pack_root, self.tmpdir / "out_m3", runtime_target="universal")
        self.assertTrue(res.success, f"M3 regression pack failed: {res.validation.errors} / {res.report['passes']}")
        self.assertEqual(res.manifest["id"], "SynthM3_r1.2.3_universal")
        self.assertNotIn("colortex16", res.manifest["colortex_formats"])

        by_name = {p["name"]: p for p in res.manifest["passes"]}
        terr = by_name["gbuffers_terrain"]
        self.assertEqual(terr.get("vertex_inputs"), ["noisetex"])

        terr_msl = (Path(res.output_dir) / "shaders" / "gbuffers_terrain.metal").read_text(encoding="utf-8")
        vm = re.search(r"\bvertex\s+\w+\s+mrtx_gbuffers_terrain_vs\s*\((.*?)\)\s*\{", terr_msl, re.DOTALL)
        self.assertIsNotNone(vm)
        self.assertIn("[[texture(0)]]", vm.group(1))
        self.assertIn("[[sampler(0)]]", vm.group(1))
        self.assertNotIn("[[buffer(1)]]", vm.group(1))
        self.assertIn("fract(", terr_msl)
        self.assertIn("mrtx_eu.nightVision", terr_msl)
        self.assertNotIn("nightVisionWithAddedSupport", terr_msl.split("// --- Fragment Stage ---", 1)[1].split("return", 1)[0].replace("float nightVisionWithAddedSupport", ""))

        clouds_msl = (Path(res.output_dir) / "shaders" / "gbuffers_clouds.metal").read_text(encoding="utf-8")
        self.assertIn("fragment void mrtx_gbuffers_clouds_fs(", clouds_msl)

    def test_m3_vsh_lifter_sampler_and_active_compute_deferral(self) -> None:
        pack_root = self.tmpdir / "SynthM3Comp_v1.0"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "composite.vsh").write_text(
            "#version 120\n"
            "uniform sampler2D gaux3;\n"
            "varying vec2 texcoord;\n"
            "varying float exposure;\n"
            "void main() {\n"
            "    texcoord = gl_MultiTexCoord0.xy;\n"
            "    exposure = max(texture2D(gaux3, vec2(0.5)).r, 0.25);\n"
            "    gl_Position = ftransform();\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "varying float exposure;\n"
            "void main() {\n"
            "    gl_FragData[0] = vec4(texture2D(colortex0, texcoord).rgb * exposure, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite1.fsh").write_text(
            "#version 450\n"
            "/* RENDERTARGETS: 0 */\n"
            "layout(rgba16f) uniform uimage3D voxelImg;\n"
            "uniform sampler2D colortex0;\n"
            "in vec2 texcoord;\n"
            "void main() {\n"
            "    imageStore(voxelImg, ivec3(0), uvec4(1));\n"
            "    gl_FragData[0] = texture(colortex0, texcoord);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() { gl_FragColor = texture2D(colortex0, texcoord); }\n",
            encoding="utf-8",
        )

        res = convert_pack(pack_root, self.tmpdir / "out_m3_comp", runtime_target="universal")
        self.assertTrue(res.success, f"M3 vsh_lifter/compute test failed: {res.validation.errors} / {res.report['passes']}")
        by_name = {p["name"]: p for p in res.manifest["passes"]}
        self.assertIn("colortex6", by_name["composite"]["inputs"])
        rep_by_name = {p["name"]: p for p in res.report["passes"]}
        self.assertEqual(rep_by_name["composite1"]["status"], "deferred_v05_compute")

    def test_m3_validator_vertex_buffer2_not_shadow_uniforms(self) -> None:
        from studio.converter.validator import _validate_uniforms_struct
        from studio.converter.contract import (
            MRTX_EXTENDED_UNIFORMS_MSL,
            MRTX_FRAME_UNIFORMS_MSL,
            MRTX_SHADOW_UNIFORMS_MSL,
        )

        # Vertex shader referencing MRTXFrameUniforms at [[buffer(2)]] must NOT require MRTXShadowUniforms.
        src_ok = (
            MRTX_FRAME_UNIFORMS_MSL
            + "\nvertex float4 vs(constant MRTXFrameUniforms& mrtx_u [[buffer(2)]]) { return float4(0); }\n"
        )
        errs_ok: list[str] = []
        _validate_uniforms_struct(src_ok, "test.metal", errs_ok)
        self.assertEqual(errs_ok, [])

        # Missing MRTXShadowUniforms definition when MRTXShadowUniforms& IS referenced must fail.
        src_bad = (
            MRTX_FRAME_UNIFORMS_MSL
            + "\nfragment float4 fs(constant MRTXShadowUniforms& mrtx_shu [[buffer(2)]]) { return float4(0); }\n"
        )
        errs_bad: list[str] = []
        _validate_uniforms_struct(src_bad, "test.metal", errs_bad)
        self.assertTrue(any("MRTXShadowUniforms" in e for e in errs_bad))

        # Sanity: full structs pass cleanly.
        src_full = (
            MRTX_FRAME_UNIFORMS_MSL
            + "\n"
            + MRTX_EXTENDED_UNIFORMS_MSL
            + "\n"
            + MRTX_SHADOW_UNIFORMS_MSL
            + "\nfragment float4 fs(constant MRTXExtendedUniforms& e [[buffer(1)]], constant MRTXShadowUniforms& s [[buffer(2)]]) { return float4(0); }\n"
        )
        errs_full: list[str] = []
        _validate_uniforms_struct(src_full, "test.metal", errs_full)
        self.assertEqual(errs_full, [])

    def test_audit_dedup_templates_and_cutout_fc63(self) -> None:
        pack_root = self.tmpdir / "AuditFix_v1.0"
        (pack_root / "shaders").mkdir(parents=True)
        (pack_root / "shaders" / "gbuffers_terrain.vsh").write_text(
            "#version 120\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    texcoord = mod(gl_MultiTexCoord0.xy, vec2(1.0));\n"
            "    gl_Position = ftransform();\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "gbuffers_terrain.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "uniform sampler2D texture;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    vec2 u = mod(texcoord, vec2(1.0));\n"
            "    gl_FragData[0] = texture2D(texture, u);\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() { gl_FragData[0] = texture2D(colortex0, texcoord); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() { gl_FragColor = texture2D(colortex0, texcoord); }\n",
            encoding="utf-8",
        )
        res = convert_pack(pack_root, self.tmpdir / "out_audit", runtime_target="universal")
        self.assertTrue(res.success, f"Audit fix test failed: {res.validation.errors} / {res.report['passes']}")
        terr_msl = (Path(res.output_dir) / "shaders" / "gbuffers_terrain.metal").read_text(encoding="utf-8")
        # Both .vsh and .fsh called mod(), but combined .metal must contain only ONE template mod().
        self.assertEqual(terr_msl.count("inline Tx mod("), 1)
        # Cutout discard gated by [[function_constant(63)]] must be present and validated.
        self.assertIn("[[function_constant(63)]]", terr_msl)
        self.assertIn("MRTX_CUTOUT_DISCARD", terr_msl)
        self.assertIn("discard_fragment()", terr_msl)

    def test_geom_output_targets_reconciled_with_compiled_msl(self) -> None:
        pack_root = self.tmpdir / "GeomTargets_v1.0"
        (pack_root / "shaders").mkdir(parents=True)
        vsh = (
            "#version 120\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    texcoord = gl_MultiTexCoord0.xy;\n"
            "    gl_Position = ftransform();\n"
            "}\n"
        )
        # 1) Inactive #ifdef branch declares DRAWBUFFERS:08367, but only gl_FragData[0] is active (like BSL default).
        (pack_root / "shaders" / "gbuffers_terrain.vsh").write_text(vsh, encoding="utf-8")
        (pack_root / "shaders" / "gbuffers_terrain.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D texture;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    /* DRAWBUFFERS:0 */\n"
            "    gl_FragData[0] = texture2D(texture, texcoord);\n"
            "    #ifdef UNUSED_ADV_MAT\n"
            "    /* DRAWBUFFERS:08367 */\n"
            "    gl_FragData[1] = vec4(1.0);\n"
            "    gl_FragData[2] = vec4(0.5);\n"
            "    gl_FragData[3] = vec4(0.25);\n"
            "    gl_FragData[4] = vec4(0.75);\n"
            "    #endif\n"
            "}\n",
            encoding="utf-8",
        )
        # 2) Active 4-target MRT (all 4 declared and written).
        (pack_root / "shaders" / "gbuffers_water.vsh").write_text(vsh, encoding="utf-8")
        (pack_root / "shaders" / "gbuffers_water.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D texture;\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    /* DRAWBUFFERS:0367 */\n"
            "    vec4 c = texture2D(texture, texcoord);\n"
            "    gl_FragData[0] = c;\n"
            "    gl_FragData[1] = vec4(0.2, 0.4, 0.0, 1.0);\n"
            "    gl_FragData[2] = vec4(0.5, 0.5, 1.0, 1.0);\n"
            "    gl_FragData[3] = vec4(0.1, 0.2, 0.3, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        # 3) Undeclared second gl_FragData[1] write (like SEUS gbuffers_skybasic).
        (pack_root / "shaders" / "gbuffers_skybasic.vsh").write_text(vsh, encoding="utf-8")
        (pack_root / "shaders" / "gbuffers_skybasic.fsh").write_text(
            "#version 120\n"
            "varying vec2 texcoord;\n"
            "void main() {\n"
            "    gl_FragData[0] = vec4(texcoord, 0.0, 1.0);\n"
            "    gl_FragData[1] = vec4(0.0, 1.0, 0.0, 1.0);\n"
            "}\n",
            encoding="utf-8",
        )
        # 4) Void/discard-only geometry pass (like BSL gbuffers_clouds).
        (pack_root / "shaders" / "gbuffers_clouds.vsh").write_text(vsh, encoding="utf-8")
        (pack_root / "shaders" / "gbuffers_clouds.fsh").write_text(
            "#version 120\n"
            "void main() {\n"
            "    /* DRAWBUFFERS:0367 */\n"
            "    discard;\n"
            "}\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "composite.fsh").write_text(
            "#version 120\n"
            "/* DRAWBUFFERS:0 */\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() { gl_FragData[0] = texture2D(colortex0, texcoord); }\n",
            encoding="utf-8",
        )
        (pack_root / "shaders" / "final.fsh").write_text(
            "#version 120\n"
            "uniform sampler2D colortex0;\n"
            "varying vec2 texcoord;\n"
            "void main() { gl_FragColor = texture2D(colortex0, texcoord); }\n",
            encoding="utf-8",
        )
        res = convert_pack(pack_root, self.tmpdir / "out_geom_targets", runtime_target="universal")
        self.assertTrue(res.success, f"Geom targets test failed: {res.validation.errors} / {res.report['passes']}")
        manifest = json.loads((Path(res.output_dir) / "manifest.json").read_text(encoding="utf-8"))
        by_name = {p["name"]: p for p in manifest["passes"]}
        self.assertEqual(by_name["gbuffers_terrain"]["output_targets"], ["colortex0"])
        self.assertEqual(by_name["gbuffers_water"]["output_targets"], ["colortex0", "colortex3", "colortex6", "colortex7"])
        self.assertEqual(by_name["gbuffers_skybasic"]["output_targets"], ["colortex0", "colortex1"])
        self.assertEqual(by_name["gbuffers_clouds"]["output_targets"], [])



class WebServerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tc = detect_toolchain()
        if not self.tc.can_compile:
            self.skipTest("glslang/spirv-cross not available")
        self.server = create_server("127.0.0.1", 0)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)
        _ARTIFACTS.clear()

    def test_get_index_and_post_convert_and_download(self) -> None:
        base = f"http://127.0.0.1:{self.port}"
        with urlrequest.urlopen(f"{base}/") as resp:
            self.assertEqual(resp.status, 200)
            html = resp.read().decode("utf-8")
            self.assertIn("MetalRTX Studio", html)

        with urlrequest.urlopen(f"{base}/api/health") as resp:
            self.assertEqual(resp.status, 200)
            health = json.loads(resp.read().decode("utf-8"))
            self.assertTrue(health["toolchain"]["ready"])
            self.assertEqual(health["studio_version"], "0.6.0")
            self.assertIn("glslang_version", health["toolchain"])
            self.assertEqual(len(health["device_targets"]), 3)
            self.assertEqual(health["runtime_targets"], ["v0.8", "v0.6", "v0.5", "v0.4", "universal"])

        # POST two multipart uploads (device_target=ipad_a16) and test /api/download + /api/download-batch.
        def upload(fname: str, raw: bytes, target: str, runtime_target: str = "v0.5") -> dict:
            boundary = "----MRTXStudioTestBoundary"
            body = (
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="device_target"\r\n\r\n{target}\r\n'
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="runtime_target"\r\n\r\n{runtime_target}\r\n'
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="file"; filename="{fname}"\r\n'
                f"Content-Type: application/zip\r\n\r\n"
            ).encode("utf-8") + raw + f"\r\n--{boundary}--\r\n".encode("utf-8")
            req = urlrequest.Request(
                f"{base}/api/convert",
                data=body,
                method="POST",
                headers={
                    "Content-Type": f"multipart/form-data; boundary={boundary}",
                    "Content-Length": str(len(body)),
                },
            )
            with urlrequest.urlopen(req) as resp:
                self.assertEqual(resp.status, 200)
                return json.loads(resp.read().decode("utf-8"))

        payload1 = upload("MiniVibrant_Java.zip", _ensure_fixture().read_bytes(), "ipad_a16")
        self.assertEqual(payload1["status"], "PASSED")
        self.assertEqual(payload1["pack_id"], "MiniVibrant")
        self.assertEqual(payload1["manifest"]["device_target"]["id"], "ipad_a16")
        dl_url = payload1["download_url"]
        self.assertTrue(dl_url)
        self.assertTrue(payload1["job_id"])

        with urlrequest.urlopen(f"{base}{dl_url}") as resp:
            self.assertEqual(resp.status, 200)
            self.assertEqual(resp.headers.get("Content-Type"), "application/zip")
            self.assertGreater(len(resp.read()), 500)

        payload2 = upload("MiniVibrant_Copy.zip", _ensure_fixture().read_bytes(), "ios_4gb")
        self.assertEqual(payload2["manifest"]["device_target"]["id"], "ios_4gb")
        self.assertTrue(payload2["job_id"])

        batch_body = json.dumps({"job_ids": [payload1["job_id"], payload2["job_id"]]}).encode("utf-8")
        batch_req = urlrequest.Request(
            f"{base}/api/download-batch",
            data=batch_body,
            method="POST",
            headers={"Content-Type": "application/json", "Content-Length": str(len(batch_body))},
        )
        with urlrequest.urlopen(batch_req) as resp:
            self.assertEqual(resp.status, 200)
            self.assertEqual(resp.headers.get("Content-Type"), "application/zip")
            batch_bytes = resp.read()
        with tempfile.NamedTemporaryFile(suffix=".zip") as tf:
            tf.write(batch_bytes)
            tf.flush()
            with zipfile.ZipFile(tf.name, "r") as zf:
                self.assertEqual(len(zf.namelist()), 2)


if __name__ == "__main__":
    unittest.main()
