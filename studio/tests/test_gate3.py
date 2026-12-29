from unittest import TestCase

from studio.converter.glsl_patcher import _initialize_lifted_globals
from studio.converter.msl_compiler import _SAFE_MATH_HELPERS_MSL, compact_texture_bindings
from studio.converter.renderchunk import TRIANGLE_INPUTS


class TextureBindingTests(TestCase):
    def test_geometry_fragment_drops_unused_lightmap(self):
        source = """fragment float4 water(
            texture2d<float> _mrtx_unused_tex_lightmap [[texture(0)]],
            texture2d<float> atlas [[texture(1)]],
            texture2d<float> _mrtx_unused_tex_custom_a [[texture(2)]],
            texture2d<float> scene [[texture(3)]],
            texture2d<float> alias [[texture(4)]],
            sampler s [[sampler(0)]]) {
            return atlas.read(p) + scene.read(p) + alias.read(q);
        }"""
        names = ["lightmap", "gtexture", "colortex0", "colortex0_deferred", "colortex0"]
        result = compact_texture_bindings(source, "water", names)
        self.assertEqual(names, ["gtexture", "colortex0_deferred"])
        self.assertIn("atlas [[texture(0)]]", result)
        self.assertNotIn("_mrtx_unused_tex_", result)
        self.assertIn("scene [[texture(1)]]", result)
        self.assertIn("scene.read(q)", result)
        self.assertNotIn("alias", result)
        self.assertNotIn("custom_a", result)

    def test_only_dead_generated_aggregates_are_removed(self):
        source = """constant float4 _24 = {};
constant float4 _25 = {};
fragment float4 fs(float4 p [[position]]) {return _25 + p;}"""
        result = compact_texture_bindings(source, "fs", [])
        self.assertNotIn("_24", result)
        self.assertIn("constant float4 _25", result)

    def test_dropped_vertex_input_does_not_renumber_fragment(self):
        source = """vertex V vs(texture2d<float> n [[texture(2)]]) {return V(n.read(p));}
        fragment float4 fs(texture2d<float> shadow [[texture(2)]]) {return shadow.read(q);}"""
        names = ["colortex0", "colortex0", "noisetex"]
        result = compact_texture_bindings(source, "vs", names)
        self.assertEqual(names, ["noisetex"])
        self.assertIn("n [[texture(0)]]", result)
        self.assertIn("shadow [[texture(2)]]", result)


class StandardLightingTests(TestCase):
    def test_globals_read_vertex_outputs_after_evaluation(self):
        source = """float timeAngle = 0.5;
#ifdef LIGHTING
float visibility = dot(sunVec, upVec);
#endif
vec3 lightVec = sunVec;
void main() {
    float x = dot(sunVec,upVec);
}"""
        generated = _initialize_lifted_globals(source, {"sunVec", "upVec"})
        self.assertEqual(generated.count("#ifndef MRTX_VSH_INITIALIZED"), 2)
        self.assertLess(generated.index("timeAngle"), generated.index("_mrtx_vsh_ready"))
        self.assertLess(generated.index("_mrtx_vsh_ready"), generated.index("float visibility"))
        self.assertNotIn("_mrtx_vsh_ready", generated.split("void main()")[1])

    def test_exponential_preserves_negative_infinity_limit(self):
        # A sky ray can have a zero denominator in optical depth.
        for n in range(1, 5):
            for op in ("exp", "exp2"):
                self.assertIn(f"return {op}(_mrtx_clean{n}(clamp(x,", _SAFE_MATH_HELPERS_MSL)

    def test_actor_uses_local_light_and_original_skin_color(self):
        self.assertIn("MeshContext.xy / 240.0", TRIANGLE_INPUTS)
        self.assertNotIn("eyeBrightness", TRIANGLE_INPUTS)
        self.assertIn("unpackUnorm4x8(_mrtx_stream.words[self + 4u])", TRIANGLE_INPUTS)
