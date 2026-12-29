from unittest import TestCase

from studio.converter.msl_compiler import compact_texture_bindings


class TextureBindingTests(TestCase):
    def test_geometry_fragment_preserves_reserved_indices(self):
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
        result = compact_texture_bindings(source, "water", names, reserved=2)
        self.assertEqual(names, ["lightmap", "gtexture", "colortex0_deferred"])
        self.assertIn("scene [[texture(2)]]", result)
        self.assertIn("scene.read(q)", result)
        self.assertNotIn("alias", result)
        self.assertNotIn("custom_a", result)

    def test_dropped_vertex_input_does_not_renumber_fragment(self):
        source = """vertex V vs(texture2d<float> n [[texture(2)]]) {return V(n.read(p));}
        fragment float4 fs(texture2d<float> shadow [[texture(2)]]) {return shadow.read(q);}"""
        names = ["colortex0", "colortex0", "noisetex"]
        result = compact_texture_bindings(source, "vs", names)
        self.assertEqual(names, ["noisetex"])
        self.assertIn("n [[texture(0)]]", result)
        self.assertIn("shadow [[texture(2)]]", result)
