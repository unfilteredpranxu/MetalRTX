"""Vertex pulling for indexed Standard RenderChunk triangle lists.

The original layout contains neither normals nor tangents. Load the three
indexed corners directly on the GPU. A vertex shared by two faces can then
use each face's own basis. No host readback or expanded vertex buffer.
"""

TRIANGLE_INPUTS = """
layout(std430, set=2, binding=5) readonly buffer MRTXChunkStream {
    uint words[];
} _mrtx_stream;
layout(std430, set=2, binding=6) readonly buffer MRTXChunkIndices {
    uint16_t halves[];
} _mrtx_indices;
layout(std140, set=2, binding=7) uniform MRTXTriangleDraw {
    uvec4 rangeInfo; // first ushort, ushorts per index, signed base bits, vertex count
} _mrtx_draw;

vec4 a_color0;
vec3 a_position;
vec2 a_texcoord0;
vec2 a_texcoord1;
vec3 _mrtx_face;
vec4 _mrtx_tangent;

uint _mrtx_corner(uint corner) {
    uint j = _mrtx_draw.rangeInfo.x + corner * _mrtx_draw.rangeInfo.y;
    uint ix = uint(_mrtx_indices.halves[j]);
    if (_mrtx_draw.rangeInfo.y == 2u) ix |= uint(_mrtx_indices.halves[j+1u]) << 16;
    return min(ix + _mrtx_draw.rangeInfo.z, _mrtx_draw.rangeInfo.w - 1u) * 5u;
}

vec3 _mrtx_pos(uint word) {
    return vec3(unpackHalf2x16(_mrtx_stream.words[word]),
                unpackHalf2x16(_mrtx_stream.words[word + 1u]).x);
}

vec2 _mrtx_tile(uint word) {
    uint uv = _mrtx_stream.words[word + 3u];
    return vec2(uvec2(uv, uv >> 16) & uvec2(32767u)) / 32768.0;
}

void _mrtx_load_triangle() {
    uint corner = uint(gl_VertexIndex);
    uint first = corner - corner % 3u;
    uint a = _mrtx_corner(first);
    uint b = _mrtx_corner(first + 1u);
    uint c = _mrtx_corner(first + 2u);
    uint self = corner == first ? a : (corner == first + 1u ? b : c);
    a_position = _mrtx_pos(self);
    a_color0 = unpackUnorm4x8(_mrtx_stream.words[self + 2u]);
    a_texcoord0 = unpackUnorm2x16(_mrtx_stream.words[self + 3u]);
    a_texcoord1 = unpackUnorm2x16(_mrtx_stream.words[self + 4u]);

    vec3 p = _mrtx_pos(a);
    vec3 e1 = _mrtx_pos(b) - p, e2 = _mrtx_pos(c) - p;
    vec3 n = cross(e1, e2);
    float area2 = dot(n, n);
    n = area2 > 1e-20 ? n * inversesqrt(area2) : vec3(0.0, 1.0, 0.0);
    vec3 view = (_mrtx_rc.u_modelView * vec4(p, 1.0)).xyz;
    if (dot(mat3(_mrtx_rc.u_modelView) * n, -view) < 0.0) n = -n;
    _mrtx_face = n;
    vec2 st = _mrtx_tile(a);
    vec2 d1 = _mrtx_tile(b) - st, d2 = _mrtx_tile(c) - st;
    float detSign = d1.x*d2.y < d1.y*d2.x ? -1.0 : 1.0;
    vec3 t = (e1*d2.y - e2*d1.y) * detSign;
    vec3 bdir = (e2*d1.x - e1*d2.x) * detSign;
    if (dot(t,t) < 1e-20) t = cross(abs(n.y) < 0.99 ? vec3(0,1,0) : vec3(1,0,0), n);
    _mrtx_tangent = vec4(normalize(t), dot(cross(n,t), bdir) < 0.0 ? -1.0 : 1.0);
}
"""
