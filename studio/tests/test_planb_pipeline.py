"""Regression coverage for the Standard 26.70 universal compiler contract."""
from pathlib import Path
import tempfile
import unittest

from studio.converter.pipeline import convert_pack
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

    def test_live_geometry_and_fullscreen(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "DayCycle" / "shaders"
            src.mkdir(parents=True)
            def write(name, text):
                (src / name).write_text(text, encoding="utf-8")
            write("shaders.properties", """
variable.float.orbit = frac(sunAngle + 0.25)
uniform.float.strength = clamp(sin(orbit * 2 * pi), 0, 1)
uniform.int.phase = frameCounter % 8
flip.deferred.colortex5 = false
colortex0Format = R11F_G11F_B10F
colortex5Format = RGB10_A2
colortex5Clear = false
""")
            write("gbuffers_terrain.vsh", """#version 120
uniform int phase;
uniform float viewWidth;
uniform vec3 sunPosition;
attribute vec4 at_tangent;
varying vec3 face;
varying vec3 light;
varying vec2 coord;
varying vec4 basis;
void main() {
    face = gl_NormalMatrix * gl_Normal;
    basis = at_tangent;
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
varying vec3 face;
varying vec3 light;
varying vec2 coord;
varying vec4 basis;
void main() {
    vec4 albedo = texture2D(gtexture, coord);
    float direct = strength * max(dot(normalize(face), normalize(light)), 0.0);
    gl_FragData[0] = vec4(albedo.rgb * (direct + 0.01 * abs(basis.x)), albedo.a);
}
""")
            write("deferred.fsh", """#version 120
/* RENDERTARGETS: 0,5 */
uniform sampler2D colortex0;
uniform float strength;
varying vec2 texcoord;
void main() {
    gl_FragData[0] = texture2D(colortex0,texcoord);
    gl_FragData[1] = vec4(strength);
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
            self.assertEqual(terrain["output_targets"], ["colortex0"])
            self.assertEqual(passes["deferred"]["no_flip_buffers"], ["colortex5"])
            self.assertEqual(passes["deferred"]["output_targets"], ["colortex0", "colortex5"])
            root = Path(result.output_dir)
            vs_fs = (root / terrain["shader_file"]).read_text(encoding="utf-8")
            for fragment in ("[[buffer(5)]]", "[[buffer(6)]]", "[[buffer(7)]]", "[[vertex_id]]",
                             "cross(", "sunPosition", "frameCounter", "sunAngle", "MRTX_CUTOUT_DISCARD",
                             "_mrtx_atlas_samp [[sampler(2)]]", "32767"):
                self.assertTrue(fragment in vs_fs, f"Missing {fragment} in emitted MSL")
            self.assertRegex(vs_fs, r"_mrtx_tex_gtexture\.sample\(_mrtx_atlas_samp,")
            self.assertNotIn("_mrtx_tex_gtexture.sample(_mrtx_lin_samp", vs_fs)
            deferred = (root / passes["deferred"]["shader_file"]).read_text(encoding="utf-8")
            self.assertTrue("sunAngle" in deferred and "sin(" in deferred)
