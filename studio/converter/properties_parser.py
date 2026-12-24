"""Parser for shaders.properties, en_US.lang, and recursive GLSL #define / const options.

v0.2 upgrades:
- Scans ALL .glsl, .fsh, .vsh, and .inc files under shaders/ (settings.glsl, include/,
  lib/, program/, world0/, etc.) for Iris/OptiFine options.
- Parses custom texture.<stage>.<sampler> LUT declarations from shaders.properties.
- Safely caps mapped runtime uniform slots at 32 (MRTXFrameUniforms.customParams[0..31])
  and function constants at 64 so giant packs like Photon never overflow MetalRTX limits.
  Unmapped options remain at their native GLSL defaults and are counted in metadata.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import re
from typing import Any

from .contract import (
    CANONICAL_PROFILE_ORDER,
    MAX_CONSTANT_SLOTS,
    MAX_UNIFORM_SLOTS,
    OPTIFINE_DEFAULT_CONSTANTS,
)

_PROFILE_CANON_MAP = {
    "LOW": "Low",
    "MEDIUM": "Medium",
    "HIGH": "High",
    "ULTRA": "Ultra",
    "POTATO": "Potato",
    "EXTREME": "Extreme",
    "DEFAULT": "Default",
    "VERY_LOW": "Very Low",
    "VERY_HIGH": "Very High",
}

_FORMAT_TO_MRTX: dict[str, tuple[str, str | None]] = {
    "RGBA16F": ("rgba16f", None),
    "RGBA16": ("rgba16f", "Normalized RGBA16 to rgba16f"),
    "RGBA32F": ("rgba16f", "Normalized RGBA32F to rgba16f for Apple Silicon TBDR efficiency"),
    "RGB16F": ("rgba16f", "Normalized RGB16F to rgba16f"),
    "RGB16": ("rgba16f", "Normalized RGB16 to rgba16f"),
    "R11F_G11F_B10F": ("rgba16f", "Normalized R11F_G11F_B10F to rgba16f"),
    "RGBA8": ("bgra8", "Mapped RGBA8 to bgra8"),
    "RGBA": ("bgra8", "Mapped RGBA to bgra8"),
    "RGB8": ("bgra8", "Mapped RGB8 to bgra8"),
    "RGB": ("bgra8", "Mapped RGB to bgra8"),
    "BGRA8": ("bgra8", None),
    "BGRA8UNORM": ("bgra8", None),
    "R16F": ("rgba16f", "Normalized R16F to rgba16f"),
    "RG16F": ("rgba16f", "Normalized RG16F to rgba16f"),
    "R32F": ("rgba16f", "Normalized R32F to rgba16f"),
    "RG32F": ("rgba16f", "Normalized RG32F to rgba16f"),
    "R8": ("bgra8", "Normalized R8 to bgra8"),
    "RG8": ("bgra8", "Normalized RG8 to bgra8"),
}

_DEFINE_OPT_RE = re.compile(
    r"^[ \t]*(?P<commented>//[ \t]*)?#[ \t]*define[ \t]+(?P<name>[A-Za-z_][A-Za-z0-9_]*)"
    r"(?:[ \t]+(?P<value>[^/\r\n]*?))?[ \t]*(?://[ \t]*(?P<comment>.*))?$"
)
_CONST_OPT_RE = re.compile(
    r"^[ \t]*const[ \t]+(?P<type>float|int|bool)[ \t]+(?P<name>[A-Za-z_][A-Za-z0-9_]*)"
    r"[ \t]*=[ \t]*(?P<value>[^;\r\n]+);[ \t]*(?://[ \t]*(?P<comment>.*))?$"
)
_CONST_FORMAT_RE = re.compile(
    r"^[ \t]*const[ \t]+int[ \t]+(?P<buf>colortex\d+|gcolor|gdepth|gnormal|composite)Format"
    r"[ \t]*=[ \t]*(?P<fmt>[A-Za-z0-9_]+)[ \t]*;"
)
_BRACKET_LIST_RE = re.compile(r"\[([^\]]+)\]")
_FLOAT_RE = re.compile(r"^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?[fF]?$")
_INT_RE = re.compile(r"^[+-]?\d+$")
_IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_SCAN_EXTS = (".glsl", ".fsh", ".vsh", ".inc")

# Keywords boosting sliders into the top 32 live uniform slots for real packs.
_PRIORITY_SLIDER_KEYWORDS = (
    "EXPOSURE",
    "BLOOM_INTENSITY",
    "BLOOM_STRENGTH",
    "CAS_INTENSITY",
    "VIGNETTE_INTENSITY",
    "VIGNETTE_AMOUNT",
    "FOG_INTENSITY",
    "FOG_STRENGTH",
    "GRADE_BRIGHTNESS",
    "GRADE_CONTRAST",
    "GRADE_SATURATION",
    "VIBRANCE",
    "WHITE_BALANCE",
    "SHARPEN",
    "PURKINJE",
    "SATURATION",
    "CONTRAST",
    "BRIGHTNESS",
    "SHADOW_PENUMBRA",
    "WATER_WAVE_STRENGTH",
    "WATER_SCATTERING",
    "EMISSION_STRENGTH",
    "SUN_I",
    "MOON_I",
    "SKYLIGHT_I",
    "BOUNCED_LIGHT_I",
    "CAVE_LIGHTING_I",
    "HANDHELD_LIGHTING_INTENSITY",
    "CLOUD_SHADOWS_INTENSITY",
    "SSS_INTENSITY",
    "SHADING_STRENGTH",
)


@dataclass
class RawOption:
    name: str
    source_kind: str  # "define" | "const" | "toggle"
    glsl_type: str  # "bool" | "int" | "float" | "enum"
    default_raw: Any
    allowed_raw: list[str] = field(default_factory=list)
    is_slider: bool = False
    is_const_decl: bool = False
    in_profile: bool = False


@dataclass
class ManifestOption:
    option_id: str
    label: str
    category: str
    opt_type: str  # "bool" | "float" | "int" | "enum"
    binding: str  # "uniform" | "constant"
    slot: int
    hidden: bool
    default_val: Any
    min_val: float | None = None
    max_val: float | None = None
    step_val: float | None = None
    enum_values: list[str] = field(default_factory=list)
    glsl_name: str = ""
    glsl_source_kind: str = "define"

    def to_manifest_dict(self) -> dict[str, Any]:
        d: dict[str, Any] = {
            "id": self.option_id,
            "label": self.label,
            "category": self.category,
            "type": self.opt_type,
            "binding": self.binding,
            "slot": self.slot,
            "hidden": self.hidden,
            "default": self.default_val,
        }
        if self.opt_type in ("float", "int") and self.min_val is not None and self.max_val is not None:
            d["min"] = self.min_val
            d["max"] = self.max_val
            d["step"] = self.step_val if self.step_val is not None else (0.01 if self.opt_type == "float" else 1)
        if self.opt_type == "enum":
            d["values"] = list(self.enum_values)
        return d


@dataclass
class ParsedPackConfig:
    pack_name: str
    author: str
    version: str
    profiles: dict[str, dict[str, Any]]
    profile_order: list[str]
    options: list[ManifestOption]
    option_by_glsl: dict[str, ManifestOption]
    total_options_discovered: int
    raw_sliders: list[str]
    colortex_formats: dict[str, str]
    custom_textures: dict[str, str]  # sampler_name -> asset path / descriptor from shaders.properties
    lut_metadata: list[dict[str, Any]]  # structured 2D/3D LUT entries for MetalRTX v0.5
    optifine_constants: dict[str, tuple[str, str]]  # pack-wide OptiFine directive constants
    lang_labels: dict[str, str]
    value_labels: dict[str, dict[str, str]]
    warnings: list[str] = field(default_factory=list)


def _join_continuations(text: str) -> list[str]:
    lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    joined: list[str] = []
    buf = ""
    for line in lines:
        stripped_right = line.rstrip()
        if stripped_right.endswith("\\"):
            buf += stripped_right[:-1] + " "
        else:
            buf += line
            joined.append(buf)
            buf = ""
    if buf:
        joined.append(buf)
    return joined


def parse_lang_file(lang_text: str) -> tuple[dict[str, str], dict[str, dict[str, str]], dict[str, str]]:
    """Parse shaders/lang/en_US.lang into option labels, value labels, and profile labels."""
    option_labels: dict[str, str] = {}
    value_labels: dict[str, dict[str, str]] = {}
    profile_labels: dict[str, str] = {}
    if not lang_text:
        return option_labels, value_labels, profile_labels

    for line in _join_continuations(lang_text):
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        key = k.strip()
        val = re.sub(r"§[0-9a-fk-orA-FK-OR]", "", v.strip())
        if key.startswith("option."):
            rest = key[len("option.") :]
            if rest.endswith(".comment"):
                continue
            option_labels[rest] = val
        elif key.startswith("value."):
            rest = key[len("value.") :]
            if "." in rest:
                opt_name, opt_val = rest.split(".", 1)
                value_labels.setdefault(opt_name, {})[opt_val] = val
        elif key.startswith("profile."):
            prof_name = key[len("profile.") :]
            if not prof_name.endswith(".comment"):
                profile_labels[prof_name] = val

    return option_labels, value_labels, profile_labels


def _parse_lut_descriptor(key: str, raw_val: str) -> dict[str, Any]:
    """Parse shaders.properties texture.<stage>.<sampler>[.<slot>] = <path> [TEXTURE_3D fmt w h d ...]."""
    parts = key.split(".")
    stage = parts[1].strip() if len(parts) >= 3 else "global"
    slot: int | None = None
    if len(parts) >= 4 and parts[-1].isdigit():
        sampler = parts[-2].strip()
        slot = int(parts[-1])
    elif len(parts) >= 3:
        sampler = parts[-1].strip()
    else:
        sampler = parts[-1].strip()

    tokens = raw_val.split()
    tex_path = tokens[0] if tokens else raw_val
    is_3d = any(t.upper() == "TEXTURE_3D" for t in tokens[1:])
    internal_fmt: str | None = None
    dims: list[int] = []
    pixel_fmt: str | None = None
    data_type: str | None = None

    if is_3d:
        try:
            idx_3d = next(i for i, t in enumerate(tokens) if t.upper() == "TEXTURE_3D")
            rest = tokens[idx_3d + 1 :]
            if rest:
                internal_fmt = rest[0]
            num_start = 1
            while num_start < len(rest) and len(dims) < 3 and rest[num_start].isdigit():
                dims.append(int(rest[num_start]))
                num_start += 1
            if num_start < len(rest):
                pixel_fmt = rest[num_start]
            if num_start + 1 < len(rest):
                data_type = rest[num_start + 1]
        except StopIteration:
            pass

    entry: dict[str, Any] = {
        "stage": stage,
        "sampler": sampler,
        "path": tex_path,
        "dimension": "3d" if is_3d else "2d",
    }
    if slot is not None:
        entry["slot"] = slot
    if internal_fmt:
        entry["internal_format"] = internal_fmt
    if len(dims) == 3:
        entry["width"], entry["height"], entry["depth"] = dims
    elif len(dims) == 2:
        entry["width"], entry["height"] = dims
    if pixel_fmt:
        entry["pixel_format"] = pixel_fmt
    if data_type:
        entry["data_type"] = data_type
    return entry


def parse_properties_file(
    properties_text: str,
) -> tuple[dict[str, str], dict[str, list[str]], list[str], dict[str, str], dict[str, str], list[dict[str, Any]], list[str]]:
    """Parse shaders.properties into kv, profiles, sliders, colortex formats, custom LUTs, LUT metadata, warnings."""
    kv: dict[str, str] = {}
    raw_profiles: dict[str, list[str]] = {}
    sliders: list[str] = []
    colortex_formats: dict[str, str] = {}
    custom_textures: dict[str, str] = {}
    lut_metadata: list[dict[str, Any]] = []
    warnings: list[str] = []

    if not properties_text:
        return kv, raw_profiles, sliders, colortex_formats, custom_textures, lut_metadata, warnings

    for line in _join_continuations(properties_text):
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        key = k.strip()
        val = v.strip()
        kv[key] = val

        if key.startswith("profile."):
            prof_name = key[len("profile.") :].strip()
            tokens = [tok.strip() for tok in val.split() if tok.strip()]
            raw_profiles[prof_name] = tokens
        elif key == "sliders":
            for tok in val.split():
                t = tok.strip()
                if t and t not in sliders:
                    sliders.append(t)
        elif key.startswith("colortex") and key.endswith("Format"):
            buf_name = key[: -len("Format")]
            fmt_upper = val.upper()
            if fmt_upper in _FORMAT_TO_MRTX:
                mapped, note = _FORMAT_TO_MRTX[fmt_upper]
                colortex_formats[buf_name] = mapped
                if note:
                    warnings.append(f"{buf_name}Format={val}: {note}")
            else:
                colortex_formats[buf_name] = "rgba16f"
                warnings.append(f"Unknown {buf_name}Format={val}; defaulting to rgba16f")
        elif key.startswith("texture."):
            entry = _parse_lut_descriptor(key, val)
            sampler_name = entry["sampler"]
            if sampler_name:
                custom_textures[sampler_name] = val
            lut_metadata.append(entry)

    return kv, raw_profiles, sliders, colortex_formats, custom_textures, lut_metadata, warnings


def _humanize_name(name: str) -> str:
    spaced = re.sub(r"[_\-]+", " ", name).strip()
    if not spaced:
        return name
    parts = []
    for p in spaced.split():
        if p.upper() in ("SSAO", "GTAO", "ACES", "FXAA", "TAA", "TAAU", "HDR", "DOF", "SSR", "AO", "PBR", "RGB", "CAS", "VL", "SSS", "POM", "VPS", "PCF"):
            parts.append(p.upper())
        elif p.isupper() and len(p) > 1:
            parts.append(p.capitalize())
        else:
            parts.append(p[:1].upper() + p[1:])
    return " ".join(parts)


def _infer_category(name: str) -> str:
    low = name.lower()
    if any(k in low for k in ("bloom", "fog", "haze", "ray", "godray", "cloud", "sky", "atmo", "vl", "mie", "rayleigh")):
        return "Atmosphere"
    if any(k in low for k in ("water", "wave", "ripple", "foam", "caustic", "snell")):
        return "Water"
    if any(k in low for k in ("shadow", "ao", "ssao", "gtao", "light", "sun", "moon", "torch", "gi", "sss", "emission")):
        return "Lighting"
    if any(k in low for k in ("expos", "tonemap", "vibran", "sat", "contrast", "gamma", "vignette", "color", "warm", "tint", "grade", "bright", "purkinje", "cas")):
        return "Color"
    return "Quality"


def _parse_scalar(val: str) -> tuple[str, Any]:
    s = val.strip()
    low = s.lower()
    if low in ("true", "false"):
        return "bool", (low == "true")
    if _INT_RE.match(s):
        return "int", int(s)
    if _FLOAT_RE.match(s):
        return "float", float(s.rstrip("fF"))
    return "enum", s


def _compute_step(values: list[float]) -> float:
    uniq = sorted(set(values))
    if len(uniq) < 2:
        return 0.05
    diffs = [round(uniq[i + 1] - uniq[i], 6) for i in range(len(uniq) - 1) if uniq[i + 1] - uniq[i] > 1e-6]
    if not diffs:
        return 0.05
    step = min(diffs)
    return step if step > 0 else 0.05


def _canonical_profile_name(raw_name: str) -> str:
    return _PROFILE_CANON_MAP.get(raw_name.upper(), raw_name.title())


def _resolve_profile_tokens(
    prof_name: str,
    raw_profiles: dict[str, list[str]],
    visiting: set[str] | None = None,
) -> dict[str, str]:
    if visiting is None:
        visiting = set()
    if prof_name in visiting:
        return {}
    visiting.add(prof_name)

    resolved: dict[str, str] = {}
    tokens = raw_profiles.get(prof_name, [])
    for tok in tokens:
        if tok.startswith("profile."):
            parent = tok[len("profile.") :]
            if parent in raw_profiles:
                resolved.update(_resolve_profile_tokens(parent, raw_profiles, visiting))
            else:
                for key in raw_profiles:
                    if key.lower() == parent.lower():
                        resolved.update(_resolve_profile_tokens(key, raw_profiles, visiting))
                        break
        elif tok.startswith("!"):
            resolved[tok[1:]] = "false"
        elif "=" in tok:
            k, v = tok.split("=", 1)
            resolved[k.strip()] = v.strip()
        else:
            resolved[tok] = "true"

    visiting.discard(prof_name)
    return resolved


def _iter_scan_sources(
    all_files: dict[str, str] | None,
    expanded_sources: list[str],
) -> list[str]:
    """Order sources so settings.glsl / headers are scanned before individual passes."""
    if not all_files:
        return list(expanded_sources)

    def _priority(rel: str) -> tuple[int, str]:
        low = rel.lower()
        if low == "settings.glsl":
            return (0, low)
        if low.startswith("include/"):
            return (1, low)
        if low.startswith("lib/"):
            return (2, low)
        if low.startswith("program/"):
            return (3, low)
        if low.startswith("world0/"):
            return (4, low)
        return (5, low)

    ordered_keys = [
        k for k in sorted(all_files.keys(), key=_priority)
        if k.lower().endswith(_SCAN_EXTS)
        and not k.lower().startswith("world-1/")
        and not k.lower().startswith("world1/")
    ]
    sources = [all_files[k] for k in ordered_keys]
    sources.extend(expanded_sources)
    return sources


def extract_options_and_formats(
    sources: list[str],
    sliders: list[str],
    referenced_in_profiles: set[str],
) -> tuple[dict[str, RawOption], dict[str, str], list[str]]:
    """Scan GLSL sources for #define / const options and colortex format consts."""
    slider_set = set(sliders)
    interesting = slider_set | referenced_in_profiles
    raw_opts: dict[str, RawOption] = {}
    const_formats: dict[str, str] = {}
    warnings: list[str] = []

    for src in sources:
        for line in src.replace("\r\n", "\n").split("\n"):
            if "Format" in line:
                fmt_m = _CONST_FORMAT_RE.match(line)
                if fmt_m:
                    buf_name = fmt_m.group("buf")
                    fmt_val = fmt_m.group("fmt").upper()
                    if fmt_val in _FORMAT_TO_MRTX:
                        mapped, note = _FORMAT_TO_MRTX[fmt_val]
                        const_formats[buf_name] = mapped
                        if note:
                            warnings.append(f"const {buf_name}Format={fmt_val}: {note}")
                    else:
                        const_formats[buf_name] = "rgba16f"
                    continue

            if "const " in line:
                cm = _CONST_OPT_RE.match(line)
                if cm:
                    name = cm.group("name")
                    comment = cm.group("comment") or ""
                    bm = _BRACKET_LIST_RE.search(comment)
                    if not bm and name not in interesting:
                        continue
                    if name in raw_opts:
                        continue
                    allowed = bm.group(1).split() if bm else []
                    ctype = cm.group("type")
                    _, parsed_default = _parse_scalar(cm.group("value"))
                    if ctype == "bool":
                        parsed_default = bool(parsed_default)
                    elif ctype == "int":
                        try:
                            parsed_default = int(parsed_default)
                        except (ValueError, TypeError):
                            parsed_default = 0
                    else:
                        try:
                            parsed_default = float(parsed_default)
                        except (ValueError, TypeError):
                            parsed_default = 0.0
                    raw_opts[name] = RawOption(
                        name=name,
                        source_kind="const",
                        glsl_type=ctype,
                        default_raw=parsed_default,
                        allowed_raw=allowed,
                        is_slider=(name in slider_set),
                        is_const_decl=True,
                        in_profile=(name in referenced_in_profiles),
                    )
                    continue

            if "#define" in line:
                dm = _DEFINE_OPT_RE.match(line)
                if dm:
                    name = dm.group("name")
                    if (
                        name.endswith("_GLSL")
                        or name.endswith("_INCLUDED")
                        or name.startswith("MRTX_")
                        or name.startswith("PROGRAM_")
                        or name.startswith("WORLD_")
                    ):
                        continue
                    value_str = (dm.group("value") or "").strip()
                    comment = dm.group("comment") or ""
                    is_commented = dm.group("commented") is not None
                    bm = _BRACKET_LIST_RE.search(comment)

                    if not bm and name not in interesting:
                        continue
                    if name in raw_opts:
                        continue

                    allowed = bm.group(1).split() if bm else []
                    if not value_str:
                        raw_opts[name] = RawOption(
                            name=name,
                            source_kind="toggle",
                            glsl_type="bool",
                            default_raw=(not is_commented),
                            allowed_raw=["false", "true"],
                            is_slider=(name in slider_set),
                            in_profile=(name in referenced_in_profiles),
                        )
                    else:
                        t, parsed_val = _parse_scalar(value_str)
                        if allowed:
                            all_types = {_parse_scalar(a)[0] for a in allowed} | {t}
                            if all_types == {"bool"}:
                                opt_t = "bool"
                            elif all_types == {"int"}:
                                opt_t = "int"
                            elif all_types <= {"int", "float"}:
                                opt_t = "float"
                            else:
                                # Skip enum entries with weird/non-identifier tokens if not needed.
                                opt_t = "enum"
                        else:
                            opt_t = t
                            # Ignore complex expression macros like (a + b) or string macros.
                            if opt_t == "enum" and not _IDENT_RE.match(str(parsed_val)):
                                continue
                        if opt_t == "float" and isinstance(parsed_val, int):
                            parsed_val = float(parsed_val)
                        raw_opts[name] = RawOption(
                            name=name,
                            source_kind="define",
                            glsl_type=opt_t,
                            default_raw=parsed_val,
                            allowed_raw=allowed,
                            is_slider=(name in slider_set),
                            in_profile=(name in referenced_in_profiles),
                        )

    return raw_opts, const_formats, warnings


def _slider_priority_key(ro: RawOption, sliders_index: dict[str, int]) -> tuple[int, int, str]:
    upper = ro.name.upper()
    kw_rank = len(_PRIORITY_SLIDER_KEYWORDS)
    for idx, kw in enumerate(_PRIORITY_SLIDER_KEYWORDS):
        if kw in upper:
            kw_rank = idx
            break
    is_numeric_slider = 0 if (ro.is_slider and ro.glsl_type in ("float", "int")) else 1
    prof_rank = 0 if ro.in_profile else 1
    return (is_numeric_slider, kw_rank, f"{prof_rank}:{sliders_index.get(ro.name, 99999):05d}:{ro.name}")


def _scan_optifine_constants(
    sources: list[str],
    kv: dict[str, str],
) -> dict[str, tuple[str, str]]:
    """Scan all shader sources and shaders.properties for OptiFine/Iris directive constants."""
    found: dict[str, tuple[str, str]] = {}
    const_re = re.compile(
        r"^[ \t]*const[ \t]+(int|float|bool)[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*([^;\r\n]+);"
    )
    for src in sources:
        for line in src.replace("\r\n", "\n").split("\n"):
            if "const " not in line:
                continue
            m = const_re.match(line)
            if not m:
                continue
            ctype, cname, cval = m.group(1), m.group(2), m.group(3).strip()
            if cname in OPTIFINE_DEFAULT_CONSTANTS and cname not in found:
                # Normalize GLSL float literal cleanly (strip trailing 'f'/'F').
                if ctype == "float" and _FLOAT_RE.match(cval):
                    cval = cval.rstrip("fF")
                if ctype in ("int", "float", "bool") and (
                    cval.lower() in ("true", "false") or _INT_RE.match(cval) or _FLOAT_RE.match(cval)
                ):
                    found[cname] = (ctype, cval)
    for k, v in kv.items():
        if k in OPTIFINE_DEFAULT_CONSTANTS and k not in found:
            def_t, _ = OPTIFINE_DEFAULT_CONSTANTS[k]
            vv = v.strip().rstrip("fF")
            if def_t == "bool" and vv.lower() in ("true", "false"):
                found[k] = ("bool", vv.lower())
            elif def_t == "int" and _INT_RE.match(vv):
                found[k] = ("int", vv)
            elif def_t == "float" and _FLOAT_RE.match(vv):
                found[k] = ("float", vv)
    return found


def build_pack_config(
    pack_title: str,
    properties_text: str,
    lang_text: str,
    expanded_sources: list[str],
    all_files: dict[str, str] | None = None,
    author_fallback: str = "Converted from Java Edition",
    version_fallback: str = "1.0.0",
    *,
    max_uniform_slots: int = MAX_UNIFORM_SLOTS,
    max_constant_slots: int = MAX_CONSTANT_SLOTS,
) -> ParsedPackConfig:
    """Combine shaders.properties, en_US.lang, and recursive GLSL options into manifest config."""
    option_labels, value_labels, _profile_labels = parse_lang_file(lang_text)
    kv, raw_profiles, sliders, prop_formats, custom_textures, lut_metadata, warnings = parse_properties_file(
        properties_text
    )

    expanded_profiles: dict[str, dict[str, str]] = {}
    referenced_in_profiles: set[str] = set()
    for raw_pname in raw_profiles:
        canon = _canonical_profile_name(raw_pname)
        resolved = _resolve_profile_tokens(raw_pname, raw_profiles)
        expanded_profiles[canon] = resolved
        referenced_in_profiles.update(resolved.keys())

    scan_sources = _iter_scan_sources(all_files, expanded_sources)
    raw_opts, const_formats, opt_warnings = extract_options_and_formats(
        scan_sources, sliders, referenced_in_profiles
    )
    optifine_constants = _scan_optifine_constants(scan_sources, kv)
    warnings.extend(opt_warnings)

    total_discovered = len(raw_opts)

    colortex_formats: dict[str, str] = {}
    colortex_formats.update(const_formats)
    colortex_formats.update(prop_formats)

    sliders_index = {name: i for i, name in enumerate(sliders)}
    # Select candidates in smart priority order without overflowing MetalRTX limits:
    # 1) Priority numeric sliders -> uniform slots [0..31]
    # 2) Profile-referenced bools/enums/ints -> function constant slots [0..63]
    # 3) Remaining sliders/toggles if slots remain
    numeric_candidates = sorted(
        (ro for ro in raw_opts.values() if ro.glsl_type in ("float", "int") and ro.source_kind != "toggle"),
        key=lambda ro: _slider_priority_key(ro, sliders_index),
    )
    const_candidates = sorted(
        (ro for ro in raw_opts.values() if ro.glsl_type in ("bool", "enum") or ro.source_kind == "toggle"),
        key=lambda ro: (0 if ro.in_profile else 1, 0 if ro.is_slider else 1, sliders_index.get(ro.name, 99999), ro.name),
    )

    # Reserve uniform slots first (up to max_uniform_slots = 32).
    selected_plan: list[tuple[RawOption, str]] = []
    chosen_names: set[str] = set()

    # Keep numeric profile-driven options prioritized if pack is small; otherwise prioritize top sliders.
    if total_discovered <= max_uniform_slots + max_constant_slots:
        for name in [n for n in sliders if n in raw_opts] + sorted(n for n in raw_opts if n not in sliders):
            ro = raw_opts[name]
            if ro.glsl_type in ("float", "int") and ro.source_kind != "toggle" and sum(1 for _, b in selected_plan if b == "uniform") < max_uniform_slots:
                selected_plan.append((ro, "uniform"))
                chosen_names.add(name)
            elif sum(1 for _, b in selected_plan if b == "constant") < max_constant_slots:
                selected_plan.append((ro, "constant"))
                chosen_names.add(name)
    else:
        for ro in numeric_candidates:
            if not (ro.is_slider or ro.in_profile):
                continue
            if sum(1 for _, b in selected_plan if b == "uniform") >= max_uniform_slots:
                break
            selected_plan.append((ro, "uniform"))
            chosen_names.add(ro.name)
        for ro in const_candidates:
            if ro.name in chosen_names:
                continue
            if not (ro.in_profile or ro.is_slider):
                continue
            if sum(1 for _, b in selected_plan if b == "constant") >= max_constant_slots:
                break
            selected_plan.append((ro, "constant"))
            chosen_names.add(ro.name)
        warnings.append(
            f"Discovered {total_discovered} shader options; mapped {len(selected_plan)} priority options "
            f"(up to {max_uniform_slots} live uniforms + {max_constant_slots} function constants) "
            "to stay within MRTXPackManager limits. Remaining options retain their pack defaults."
        )

    options: list[ManifestOption] = []
    option_by_glsl: dict[str, ManifestOption] = {}
    uniform_slot = 0
    constant_slot = 0
    used_ids: set[str] = set()

    for ro, binding in selected_plan:
        name = ro.name
        opt_id = re.sub(r"[^a-z0-9_]+", "_", name.lower()).strip("_") or f"opt_{len(options)}"
        base_id = opt_id
        suffix = 2
        while opt_id in used_ids:
            opt_id = f"{base_id}_{suffix}"
            suffix += 1
        used_ids.add(opt_id)

        label = option_labels.get(name, _humanize_name(name))
        category = _infer_category(name)

        if binding == "uniform":
            slot = uniform_slot
            uniform_slot += 1
            hidden = not ro.is_slider
        else:
            slot = constant_slot
            constant_slot += 1
            hidden = (not ro.is_slider) and (not ro.in_profile)

        min_val: float | None = None
        max_val: float | None = None
        step_val: float | None = None
        enum_values: list[str] = []
        default_val: Any = ro.default_raw

        if ro.glsl_type == "float":
            if ro.allowed_raw:
                nums = [float(a.rstrip("fF")) for a in ro.allowed_raw]
                default_val = float(ro.default_raw)
                # Strip extreme Easter-egg outliers (e.g. Complementary BLOOM_STRENGTH 10.00 above 0.32)
                # so mix(color, blur, bloomStrength) stays safely within [0, 1].
                if "BLOOM" in name.upper() and "STRENGTH" in name.upper() and default_val <= 1.0:
                    safe_nums = [n for n in nums if n <= 1.0]
                    if len(safe_nums) >= 2:
                        nums = safe_nums
                min_val = min(nums)
                max_val = max(nums)
                step_val = _compute_step(nums)
            else:
                dv = float(ro.default_raw)
                min_val = 0.0 if dv >= 0 else round(dv * 2.0, 4)
                max_val = max(1.0, round(abs(dv) * 2.0, 4))
                step_val = 0.01
                default_val = dv
            if min_val == max_val:
                max_val = min_val + 1.0
        elif ro.glsl_type == "int":
            if ro.allowed_raw:
                ints = [int(float(a)) for a in ro.allowed_raw]
                min_val = min(ints)
                max_val = max(ints)
                step_val = max(1, int(round(_compute_step([float(i) for i in ints]))))
                default_val = int(ro.default_raw)
            else:
                di = int(ro.default_raw)
                min_val = min(0, di)
                max_val = max(1, di * 2)
                step_val = 1
                default_val = di
            if min_val == max_val:
                max_val = min_val + 1
        elif ro.glsl_type == "bool":
            default_val = bool(ro.default_raw)
        else:
            enum_values = list(ro.allowed_raw) if ro.allowed_raw else [str(ro.default_raw)]
            raw_str = str(ro.default_raw)
            default_val = enum_values.index(raw_str) if raw_str in enum_values else 0

        mo = ManifestOption(
            option_id=opt_id,
            label=label,
            category=category,
            opt_type=ro.glsl_type,
            binding=binding,
            slot=slot,
            hidden=hidden,
            default_val=default_val,
            min_val=min_val,
            max_val=max_val,
            step_val=step_val,
            enum_values=enum_values,
            glsl_name=name,
            glsl_source_kind=ro.source_kind,
        )
        options.append(mo)
        option_by_glsl[name] = mo

    # Coerce profile dictionaries into typed manifest option_id -> value dicts.
    profiles: dict[str, dict[str, Any]] = {}
    for prof_name, kv_map in expanded_profiles.items():
        typed_map: dict[str, Any] = {}
        for opt_name, raw_val in kv_map.items():
            mo = option_by_glsl.get(opt_name)
            if not mo:
                continue
            if mo.opt_type == "bool":
                typed_map[mo.option_id] = raw_val.lower() in ("true", "1", "yes", "on")
            elif mo.opt_type == "int":
                try:
                    typed_map[mo.option_id] = int(float(raw_val.rstrip("fF")))
                except ValueError:
                    typed_map[mo.option_id] = mo.default_val
            elif mo.opt_type == "float":
                try:
                    typed_map[mo.option_id] = float(raw_val.rstrip("fF"))
                except ValueError:
                    typed_map[mo.option_id] = mo.default_val
            elif mo.opt_type == "enum":
                if raw_val in mo.enum_values:
                    typed_map[mo.option_id] = mo.enum_values.index(raw_val)
                else:
                    try:
                        idx = int(raw_val)
                        typed_map[mo.option_id] = max(0, min(idx, len(mo.enum_values) - 1))
                    except ValueError:
                        typed_map[mo.option_id] = mo.default_val
        profiles[prof_name] = typed_map

    profile_order: list[str] = [p for p in CANONICAL_PROFILE_ORDER if p in profiles]
    profile_order.extend(sorted(p for p in profiles if p not in profile_order))

    if not profiles:
        profiles["High"] = {o.option_id: o.default_val for o in options}
        profile_order = ["High"]

    pack_name = kv.get("pack.name", "").strip() or pack_title
    author = kv.get("pack.author", "").strip() or author_fallback
    version = kv.get("pack.version", "").strip() or version_fallback

    return ParsedPackConfig(
        pack_name=pack_name,
        author=author,
        version=version,
        profiles=profiles,
        profile_order=profile_order,
        options=options,
        option_by_glsl=option_by_glsl,
        total_options_discovered=total_discovered,
        raw_sliders=sliders,
        colortex_formats=colortex_formats,
        custom_textures=custom_textures,
        lut_metadata=lut_metadata,
        optifine_constants=optifine_constants,
        lang_labels=option_labels,
        value_labels=value_labels,
        warnings=warnings,
    )
