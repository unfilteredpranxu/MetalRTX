import tempfile
import unittest
from pathlib import Path

from studio.converter.variants import specialize, optimize_graph, _presentation, prune_entry_arguments


class PlanBProfiles(unittest.TestCase):
    def test_stage_switches_and_legal_ranges(self):
        source = ("  #define TAA\r\n//#define SHADER_SUN_MOON\r\n"
                  "#define CLOUDS 2 //[0 1 2]\r\n#define REFLECTION 2 //[2 3]\r\n"
                  "#define REFRACTION 0 //[0 1 2]\r\n#define WATER_PARALLAX\r\n")
        low = specialize(source, {"taa": False}, "Low")
        self.assertIn("//#define TAA\n", low)
        self.assertIn("\n#define SHADER_SUN_MOON\n", low)
        self.assertIn("CLOUDS 1", low)
        self.assertIn("REFLECTION 2", low)
        self.assertIn("//#define WATER_PARALLAX", low)
        high = specialize(source, {"taa": True}, "High")
        self.assertIn("  #define TAA\n", high)
        self.assertIn("REFRACTION 1", high)
        self.assertIn("CLOUDS 2", high)

    def test_preserve_persistent_history_and_rewire_rgb_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            source = ("fragment float4 fs() {main0_out out = {}; out.mrtx_fragData_0 = "
                      "float4(_mrtx_tex_colortex0.sample(_mrtx_lin_samp, in.uv, level(0.0)).xyz, 1.0);"
                      "return _mrtx_finite4(out.mrtx_fragData_0);}")
            (directory / "copy.metal").write_text(source)
            p = dict(stage="composite", inputs=["colortex0_prev"], output_targets=["colortex0"],
                     output="colortex0_copy", shader_file="copy.metal", pixel_format="r11f_g11f_b10f",
                     scale=1.0, is_final=False, blend={"enabled": False}, alpha_test={"enabled": False},
                     flip_buffers=[], no_flip_buffers=[])
            q = dict(p, inputs=["colortex0_copy"], stage="final")
            graph = optimize_graph([p, q], directory, "Low", {}, {"colortex0": True})
            self.assertEqual(graph, [q])
            self.assertEqual(q["inputs"], ["colortex0_prev"])
            self.assertEqual(optimize_graph([p], directory, "Low", {"colortex0": False}, {}), [p])
            alpha = dict(p, pixel_format="rgba8")
            self.assertEqual(optimize_graph([alpha], directory, "Low", {}, {}), [alpha])
            (directory / "copy.metal").write_text(source.replace("in.uv", "in.uv + 0.1"))
            self.assertEqual(optimize_graph([p], directory, "Low", {}, {}), [p])

            gather = ("fragment float4 fs() {float4 gl_FragCoord = in.position;" +
                      "for(;;)for(;;) src.sample(s, in.uv);" * 4 + "}")
            (directory / "gather.metal").write_text(gather)
            (directory / "reader.metal").write_text("_mrtx_tex_colortex0.sample(s, in.uv);")
            for profile, scale in (("Minimum", .25), ("Medium", .5), ("Ultra", .5)):
                gather_pass = dict(p, inputs=["colortex1_prev"], shader_file="gather.metal")
                reader = dict(q, inputs=["colortex0_copy"], shader_file="reader.metal")
                optimize_graph([gather_pass, reader], directory, profile, {}, {})
                self.assertEqual(gather_pass["scale"], scale)
                self.assertTrue(gather_pass["transient_output"])

    def test_present_uses_separate_buffer(self):
        source = "    FullscreenOut in [[stage_in]],\nreturn _mrtx_finite4(out.color);"
        self.assertIn("_mrtx_present [[buffer(3)]]", _presentation(source))
        self.assertIsNone(_presentation(source + " [[buffer(3)]]"))

    def test_prune_per_stage_without_moving_slots(self):
        source = ("vertex float4 vs(\n constant Params& a [[buffer(2)]],\n"
                  " sampler b [[sampler(1)]]\n) {return a.clip;}\n"
                  "fragment float4 fs(\n constant Params& a [[buffer(0)]],\n"
                  " sampler b [[sampler(1)]]\n) {return sampleColor(b);}")
        metal = prune_entry_arguments(source)
        self.assertIn("buffer(2)", metal)
        self.assertNotIn("buffer(0)", metal)
        self.assertEqual(metal.count("sampler(1)"), 1)
