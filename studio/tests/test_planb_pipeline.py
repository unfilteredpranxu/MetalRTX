"""Regression coverage for the Standard 26.70 universal compiler contract."""
from pathlib import Path
import tempfile
import unittest

from studio.converter.pipeline import _renderchunk_materials, convert_pack
from studio.converter.property_uniforms import property_uniforms


class PlanBCompilerTests(unittest.TestCase):
    def test_property_dependencies(self):
        warnings = []
        lowered = property_uniforms({
            "variable.float.orbit": "frac(sunAngle + 0.25)",
            "uniform.float.irradiance": "if(between(orbit,0,0.5),max(0,sin(orbit*2*pi)),0)",
            "uniform.int.phase": "frameCounter % 8",
            "uniform.float.altitude": "sunPosition.y / 100",
            "uniform.float.eye": "eyeBrightnessSmooth.y / 240",
            "uniform.bool.check": "equals(worldTime, 6000, 0.25) || worldTime > 12000",
        }, {}, warnings)
        self.assertFalse(warnings)
        self.assertNotIn("orbit", lowered)
        self.assertIn("mrtx_eu.sunAngle", lowered["irradiance"].expr)
        self.assertIn("mrtx_eu.sunPosition", lowered["altitude"].expr)
        self.assertIn("mrtx_eu.frameCounter", lowered["phase"].expr)
        self.assertIn("mod(", lowered["phase"].expr)
        self.assertIn("eyeBrightness", lowered["eye"].expr)
        self.assertIn("worldTime", lowered["check"].expr)

    def test_reject_cycles_and_unrecognized_calls(self):
        warnings = []
        result = property_uniforms({
            "variable.float.a": "b",
            "uniform.float.b": "a",
            "uniform.float.c": "alien(sunAngle)",
            "uniform.float.d": "0.25);discard;",
        }, {}, warnings)
        self.assertFalse(result)
        self.assertEqual(len(warnings), 3)

    def test_renderchunk_layer_ids_follow_pack_block_properties(self):
        props = """#if MC_VERSION >= 11300
block.37 = minecraft:stone
block.88 = \\
    minecraft:oak_leaves
block.123 = water
block.9 = minecraft:water:level=2
#else
block.4 = minecraft:water
#endif
"""
        ids = _renderchunk_materials(props)
        self.assertEqual(ids, {"solid": 37, "cutout": 88, "translucent": 123})
        self.assertEqual(_renderchunk_materials("block.2 = glass")["translucent"], -1)
        self.assertEqual(_renderchunk_materials(props + "block.73 = stone")["solid"], -1)

    def test_live_geometry_and_fullscreen(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "DayCycle" / "shaders"
            src.mkdir(parents=True)
            def write(name, text):
                (src / name).write_text(text, encoding="utf-8")
            write("block.properties", "block.53 = minecraft:oak_leaves\nblock.62 = water\n")
            write("shaders.properties", """
variable.float.orbit = frac(sunAngle + 0.25)
uniform.float.strength = clamp(sin(orbit * 2 * pi), 0, 1)
uniform.float.shadowWeight = clamp(sunAngle * 2, 0, 1)
uniform.int.phase = frameCounter % 8
flip.deferred.colortex5 = false
colortex0Format = R11F_G11F_B10F
colortex5Format = RGB10_A2
colortex5Clear = false
""")
            write("shadow.vsh", """#version 120
void main() { gl_Position = ftransform(); }
""")
            write("shadow.fsh", """#version 120
/* DRAWBUFFERS:0 */
void main() { gl_FragData[0] = vec4(1.0); }
""")
            write("gbuffers_terrain.vsh", """#version 120
uniform int phase;
uniform float viewWidth;
uniform vec3 sunPosition;
attribute vec4 at_tangent;
attribute vec4 mc_Entity;
varying vec3 face;
varying vec3 light;
varying vec2 coord;
varying vec4 basis;
void main() {
    face = gl_NormalMatrix * gl_Normal;
    basis = at_tangent + vec4(0.001 * mc_Entity.x);
    light = normalize(sunPosition);
    coord = gl_MultiTexCoord0.xy;
    gl_Position = ftransform();
    gl_Position.x += (float(phase) - 3.5) * gl_Position.w / viewWidth;
}
""")
            write("gbuffers_terrain.fsh", """#version 120
/* DRAWBUFFERS:0 */
uniform sampler2D gtexture;
uniform float strength;
uniform float shadowWeight;
varying vec3 face;
varying vec3 light;
varying vec2 coord;
varying vec4 basis;
float localFade(float distanceToEdge) {
    float shadowWeight = 1.0 - distanceToEdge;
    return shadowWeight;
}
void main() {
    vec4 albedo = texture2D(gtexture, coord);
    float direct = strength * shadowWeight * localFade(coord.x) * max(dot(normalize(face), normalize(light)), 0.0);
    gl_FragData[0] = vec4(albedo.rgb * (direct + 0.01 * abs(basis.x)), albedo.a);
}
""")
            write("deferred.fsh", """#version 120
/* RENDERTARGETS: 0,5 */
uniform sampler2D colortex0;
const bool shadowHardwareFiltering = true;
uniform sampler2DShadow shadowtex0;
uniform sampler2DShadow shadowtex1;
uniform float strength;
varying vec2 texcoord;
void main() {
    gl_FragData[0] = texture2D(colortex0,texcoord);
    float a = shadow2D(shadowtex0, vec3(texcoord, strength)).x;
    float b = texture(shadowtex1, vec3(texcoord, strength));
    gl_FragData[1] = vec4(a, b, strength, 1.0);
}
""")
            write("final.fsh", """#version 120
uniform sampler2D colortex0;
varying vec2 texcoord;
void main() { gl_FragColor = texture2D(colortex0,texcoord); }
""")
            result = convert_pack(src.parent, Path(tmp) / "out", runtime_target="universal", enable_auto_repair=False)
            self.assertTrue(result.success, (result.validation.errors, [
                (p["name"], p.get("error")) for p in result.report["passes"] if p.get("error")]))
            passes = {p["name"]: p for p in result.manifest["passes"]}
            terrain = passes["gbuffers_terrain"]
            self.assertTrue(terrain["triangle_pull"])
            self.assertEqual(result.manifest["renderchunk_materials"],
                             {"solid": -1, "cutout": 53, "translucent": 62})
            self.assertIn("gbuffers_water", passes)
            self.assertEqual(passes["gbuffers_water"]["stage"], "gbuffers")
            self.assertEqual(passes["gbuffers_water"]["source_program"], "gbuffers_terrain")
            self.assertEqual(terrain["output_targets"], ["colortex0"])
            self.assertEqual(passes["deferred"]["no_flip_buffers"], ["colortex5"])
            self.assertEqual(passes["deferred"]["output_targets"], ["colortex0", "colortex5"])
            root = Path(result.output_dir)
            vs_fs = (root / terrain["shader_file"]).read_text(encoding="utf-8")
            for fragment in ("[[buffer(5)]]", "[[buffer(6)]]", "[[buffer(7)]]", "[[vertex_id]]", "[[function_constant(63)]]",
                             "cross(", "sunPosition", "frameCounter", "sunAngle", "MRTX_CUTOUT_DISCARD",
                             "_mrtx_atlas_samp [[sampler(2)]]", "32767", "[[buffer(8)]]"):
                self.assertTrue(fragment in vs_fs, f"Missing {fragment} in emitted MSL")
            self.assertRegex(vs_fs, r"_mrtx_tex_gtexture\.sample\(_mrtx_atlas_samp,")
            self.assertNotIn("_mrtx_tex_gtexture.sample(_mrtx_lin_samp", vs_fs)
            deferred = (root / passes["deferred"]["shader_file"]).read_text(encoding="utf-8")
            self.assertTrue("sunAngle" in deferred and "sin(" in deferred)
            shadow = (root / passes["shadow"]["shader_file"]).read_text(encoding="utf-8")
            self.assertTrue(result.manifest["shadow"]["camera_relative"])
            self.assertEqual(passes["shadow"]["output_targets"], ["shadowcolor0"])
            for field in ("gbufferModelViewInverse", "u_modelView", "shadowProjection", "shadowModelView"):
                self.assertIn(field, shadow)
            self.assertRegex(shadow, r"gl_Position\.y = -")
            self.assertGreaterEqual(deferred.count(".read("), 8)
            self.assertNotIn("_mrtx_tex_shadowtex0.sample(", deferred)

    def test_missing_program_is_reported_without_publishing_a_zip(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "Broken" / "shaders"
            src.mkdir(parents=True)
            (src / "gbuffers_terrain.vsh").write_text(
                "#version 120\nvoid main() { gl_Position = ftransform(); }\n", encoding="utf-8")
            (src / "gbuffers_terrain.fsh").write_text(
                "#version 120\nvoid main() { float float(1.0) = 0.0; }\n", encoding="utf-8")
            (src / "final.fsh").write_text(
                "#version 120\nvoid main() { gl_FragColor = vec4(1.0); }\n", encoding="utf-8")
            result = convert_pack(src.parent, Path(tmp) / "out", runtime_target="universal",
                                  make_zip=True, enable_auto_repair=False)
            self.assertFalse(result.success)
            self.assertIsNone(result.zip_path)
            failure = next(p for p in result.report["passes"] if p["name"] == "gbuffers_terrain")
            self.assertEqual(failure["status"], "failed")
            self.assertIn("float float(1.0)", failure["error"])
