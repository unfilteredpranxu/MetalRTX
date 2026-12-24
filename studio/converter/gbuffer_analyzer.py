"""Static G-buffer channel contract analyzer for Iris/OptiFine shader packs (Studio v0.5.0).

Inspects Overworld gbuffers_terrain / gbuffers_all_solid / solid_blocks_fragment
along with early deferred/composite passes and final.fsh to emit a structured
`gbufferContract` object inside `manifest.json` so MetalRTX v0.6.0's synthetic
G-buffer pre-pass populates the exact slots and channels each pack expects.
"""

from __future__ import annotations

import re
from typing import Any

from .preprocessor import expand_includes


def _strip_comments(text: str) -> str:
    return re.sub(r"//.*?$|/\*.*?\*/", "", text, flags=re.MULTILINE | re.DOTALL)


def _find_best_file(files: dict[str, Any], candidates: tuple[str, ...]) -> tuple[str, str]:
    """Return (rel_path, expanded_text) for the first matching shader file."""
    lower_map = {k.lower().replace("\\", "/"): k for k in files}
    for cand in candidates:
        cand_l = cand.lower()
        for rel_l, orig_rel in lower_map.items():
            if rel_l == cand_l or rel_l.endswith("/" + cand_l):
                if "world-1/" in rel_l or "world1/" in rel_l:
                    continue
                try:
                    raw_val = files[orig_rel]
                    raw = raw_val.decode("utf-8", errors="replace") if isinstance(raw_val, (bytes, bytearray)) else str(raw_val)
                except Exception:
                    continue
                exp = expand_includes(orig_rel, raw, files).source
                return orig_rel, exp
    return "", ""


def _parse_drawbuffers(text: str) -> list[int]:
    m = re.search(r"/\*\s*RENDERTARGETS\s*:\s*([0-9,\s]+)\*/", text)
    if m:
        out: list[int] = []
        for tok in m.group(1).split(","):
            tok = tok.strip()
            if tok.isdigit():
                out.append(int(tok))
        if out:
            return out
    m2 = re.search(r"/\*\s*DRAWBUFFERS\s*:\s*([0-9A-F]+)\s*\*/", text, re.IGNORECASE)
    if m2:
        return [int(ch, 16) for ch in m2.group(1)]
    return []


def _parse_first_primary_scene_color_slot(expanded_by_pass: dict[str, Any]) -> int:
    """Detect packs like MakeUp-UltraFast where deferred/composite reads colortex1 instead of colortex0."""
    for pname in ("deferred", "deferred1", "composite"):
        exp = expanded_by_pass.get(pname)
        if exp is None:
            continue
        src = _strip_comments(exp.source)
        reads_c0 = bool(re.search(r"\b(?:colortex0|gcolor)\b", src))
        reads_c1 = bool(re.search(r"\b(?:colortex1|gdepth)\b", src))
        writes_c1_color = bool(
            re.search(r"/\*\s*(?:DRAWBUFFERS\s*:\s*1|RENDERTARGETS\s*:\s*1)\b", exp.source)
            and re.search(r"\bblockColor\b", src)
        )
        if reads_c1 and (not reads_c0) and writes_c1_color:
            return 1
        if reads_c1 and not reads_c0 and pname == "deferred":
            return 1
    return 0


def analyze_gbuffer_contract(
    files: dict[str, bytes],
    expanded_by_pass: dict[str, Any],
) -> dict[str, Any]:
    """Analyze a shader pack statically and return its `gbufferContract` dictionary."""
    scene_color_slot = _parse_first_primary_scene_color_slot(expanded_by_pass)
    normal_slot = 2
    normal_encoding = "view_01"
    lightmap_slot = 1
    lightmap_channels = "rg"
    material_slot = -1
    recommended_exposure = 1.0
    prefer_soft_tonemap = True

    gb_path, gb_text = _find_best_file(
        files,
        (
            "world0/gbuffers_terrain.fsh",
            "gbuffers_terrain.fsh",
            "program/gbuffers_terrain.glsl",
            "program/gbuffers_all_solid.fsh",
            "common/solid_blocks_fragment.glsl",
        ),
    )
    gb_clean = _strip_comments(gb_text) if gb_text else ""

    # Collect DRAWBUFFERS / RENDERTARGETS written by gbuffers_terrain.
    gb_targets = _parse_drawbuffers(gb_text) if gb_text else []
    # Also handle conditional DRAWBUFFERS:064 overriding DRAWBUFFERS:06 (Complementary).
    all_db_lists = [
        [int(ch, 16) for ch in m.group(1)]
        for m in re.finditer(r"/\*\s*DRAWBUFFERS\s*:\s*([0-9A-F]+)\s*\*/", gb_text, re.IGNORECASE)
    ]
    if all_db_lists:
        gb_targets = max(all_db_lists, key=len)

    # Check early composite/deferred passes for clues (e.g. GetSkylight, DecodeNormal, encode_unit_vector).
    comp_parts: list[str] = []
    for pname in ("deferred", "deferred1", "deferred4", "composite", "composite1", "composite2"):
        exp = expanded_by_pass.get(pname)
        if exp is not None:
            comp_parts.append(exp.source)
    comp_text = "\n".join(comp_parts)
    comp_clean = _strip_comments(comp_text)

    if scene_color_slot == 1:
        # MakeUp-UltraFast style: colortex1 = scene color, colortex2 = mask/normal, colortex0 = aux/bloom.
        normal_slot = 2
        lightmap_slot = 0
        lightmap_channels = "rg"
        normal_encoding = "view_01"
    elif "gbuffer_data_0" in gb_clean and "encode_unit_vector" in gb_clean:
        # Photon style: RENDERTARGETS: 1,2 packed octahedrally encoded normals + packed light levels.
        scene_color_slot = 0
        normal_slot = 1
        lightmap_slot = 2
        lightmap_channels = "rg"
        normal_encoding = "octahedral"
    else:
        # Inspect explicit gl_FragData[N] assignments in gbuffers_terrain.
        frag_writes: dict[int, str] = {}
        for m in re.finditer(r"\bgl_FragData\s*\[\s*(\d+)\s*\]\s*=\s*([^;]+);", gb_clean):
            slot_i = int(m.group(1))
            if slot_i < len(gb_targets):
                frag_writes[gb_targets[slot_i]] = m.group(2).strip()

        for buf_idx, expr in frag_writes.items():
            low = expr.lower()
            if buf_idx == 0 and any(k in low for k in ("albedo", "color")):
                scene_color_slot = 0
            if any(k in low for k in ("skylightfactor", "mclightmap", "lightmap", "lmcoord")):
                lightmap_slot = buf_idx
                # Detect exact channel positions inside vec4(c0, c1, c2, c3).
                vm = re.search(r"vec4\s*\((.*)\)", expr)
                if vm:
                    args = [a.strip().lower() for a in vm.group(1).split(",")]
                    lm_pos = [
                        i for i, a in enumerate(args[:4])
                        if any(k in a for k in ("skylight", "lightmap", "mclightmap", "lmcoord"))
                    ]
                    if 1 in lm_pos and 2 in lm_pos:
                        lightmap_channels = "gb"
                    elif 2 in lm_pos:
                        lightmap_channels = "ba"
                    elif lm_pos == [3]:
                        lightmap_channels = "a"
                    else:
                        lightmap_channels = "rg"
            if any(k in low for k in ("normalenc", "normalm", "gbuffer_normal", "frag2")):
                normal_slot = buf_idx
                if "gbufferModelViewInverse" in expr:
                    normal_encoding = "world_01"
                elif "normalenc" in low or "encodenormal" in low or "encode_unit_vector" in low:
                    normal_encoding = "octahedral"
                else:
                    normal_encoding = "view_01"
            if any(k in low for k in ("materialids", "materialmask", "mats_1")):
                material_slot = buf_idx

        # Refine normal/skylight encoding from composite helper functions.
        if re.search(r"GetSkylight\s*\([^)]*\)\s*\{[^}]*(?:gdepth|colortex1)[^}]*\.g\b", comp_clean, re.DOTALL):
            lightmap_slot = 1
            lightmap_channels = "rg"
        if re.search(r"DecodeNormal\s*\([^)]*(?:gnormal|colortex2)", comp_clean):
            normal_slot = 2
            # Distinguish SEUS-Renewed spheremap encoding (p = sqrt(z*8+8); n.xy/p + 0.5)
            # from true octahedral encoding (abs(n.x)+abs(n.y)+abs(n.z)).
            is_spheremap = bool(
                re.search(r"normal\.z\s*\*\s*8\.0\s*\+\s*8\.0|fenc\s*=\s*enc\s*\*\s*4\.0\s*-\s*2\.0", comp_clean)
                or re.search(r"normal\.z\s*\*\s*8\.0\s*\+\s*8\.0|fenc\s*=\s*enc\s*\*\s*4\.0\s*-\s*2\.0", gb_clean)
            )
            normal_encoding = "seus_spheremap" if is_spheremap else "octahedral"
        if re.search(r"GetMaterialIDs\s*\([^)]*\)\s*\{[^}]*colortex3", comp_clean, re.DOTALL) or (
            3 in frag_writes and material_slot == -1
        ):
            material_slot = 3

    # Detect hardcoded extreme desktop HDR gain inside final.fsh (e.g. SEUS-v11).
    final_exp = expanded_by_pass.get("final")
    if final_exp is not None:
        f_clean = _strip_comments(final_exp.source)
        if re.search(r"CalculateExposure", f_clean) and re.search(r"\*=?\s*50\.0", f_clean):
            recommended_exposure = 0.90
            prefer_soft_tonemap = True

    return {
        "sceneColorSlot": int(scene_color_slot),
        "normalSlot": int(normal_slot),
        "normalEncoding": normal_encoding,
        "lightmapSlot": int(lightmap_slot),
        "lightmapChannels": lightmap_channels,
        "materialSlot": int(material_slot),
        "recommendedExposure": float(recommended_exposure),
        "preferSoftTonemap": bool(prefer_soft_tonemap),
        "sourceHint": gb_path or "heuristic",
    }
