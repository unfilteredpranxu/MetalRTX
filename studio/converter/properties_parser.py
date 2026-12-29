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
    LEGACY_COLORTEX_ALIAS_TO_NAME,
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
    "R8": ("r8", None),
    "R8_UNORM": ("r8", None),
    "R8UNORM": ("r8", None),
    "RG8": ("rg8", None),
    "RG8_UNORM": ("rg8", None),
    "RG8UNORM": ("rg8", None),
    "RGBA8": ("rgba8", None),
    "RGBA": ("rgba8", None),
    "RGBA8_UNORM": ("rgba8", None),
    "RGBA8UNORM": ("rgba8", None),
    "RGB8": ("rgba8", "Expanded RGB8 to rgba8"),
    "RGB": ("rgba8", "Expanded RGB to rgba8"),
    "RGBA8_SNORM": ("rgba8_snorm", None),
    "RGBA8SNORM": ("rgba8_snorm", None),
    "RGB8_SNORM": ("rgba8_snorm", "Expanded RGB8_SNORM to rgba8_snorm"),
    "BGRA8": ("bgra8", None),
    "BGRA8UNORM": ("bgra8", None),
    "BGRA8_UNORM": ("bgra8", None),
    "R16F": ("r16f", None),
    "R16": ("r16f", "Normalized R16 to r16f"),
    "RG16F": ("rg16f", None),
    "RG16": ("rg16f", "Normalized RG16 to rg16f"),
    "RGBA16F": ("rgba16f", None),
    "RGBA16": ("rgba16f", "Normalized RGBA16 to rgba16f"),
    "RGB16F": ("rgba16f", "Expanded RGB16F to rgba16f"),
    "RGB16": ("rgba16f", "Normalized RGB16 to rgba16f"),
    "R32F": ("r32f", None),
    "RG32F": ("rg32f", None),
    "RGBA32F": ("rgba32f", None),
    "RGB32F": ("rgba32f", "Expanded RGB32F to rgba32f"),
    "RGB10_A2": ("rgb10_a2", None),
    "RGB10A2": ("rgb10_a2", None),
    "R11F_G11F_B10F": ("r11f_g11f_b10f", None),
    "RG11B10F": ("r11f_g11f_b10f", None),
}

_COLORTEX_TOKEN = r"(?:colortex\d+|gcolor|gdepth|gnormal|composite|gaux[1-4])"
_DEFINE_OPT_RE = re.compile(
    r"^[ \t]*(?P<commented>//[ \t]*)?#[ \t]*define[ \t]+(?P<name>[A-Za-z_][A-Za-z0-9_]*)"
    r"(?:[ \t]+(?P<value>[^/\r\n]*?))?[ \t]*(?://[ \t]*(?P<comment>.*))?$"
)
_CONST_OPT_RE = re.compile(
    r"^[ \t]*const[ \t]+(?P<type>float|int|bool)[ \t]+(?P<name>[A-Za-z_][A-Za-z0-9_]*)"
    r"[ \t]*=[ \t]*(?P<value>[^;\r\n]+);[ \t]*(?://[ \t]*(?P<comment>.*))?$"
)
_CONST_FORMAT_RE = re.compile(
    rf"^[ \t]*const[ \t]+int[ \t]+(?P<buf>{_COLORTEX_TOKEN})Format"
    r"[ \t]*=[ \t]*(?P<fmt>[A-Za-z0-9_]+)[ \t]*;[ \t]*(?://.*|/\*.*\*/[ \t]*)?$"
)
_CONST_CLEAR_RE = re.compile(
    rf"^[ \t]*const[ \t]+bool[ \t]+(?P<buf>{_COLORTEX_TOKEN})Clear"
    r"[ \t]*=[ \t]*(?P<val>true|false)[ \t]*;[ \t]*(?://.*|/\*.*\*/[ \t]*)?$",
    re.IGNORECASE,
)
_CONST_CLEAR_COLOR_RE = re.compile(
    rf"^[ \t]*const[ \t]+vec4[ \t]+(?P<buf>{_COLORTEX_TOKEN})ClearColor"
    r"[ \t]*=[ \t]*vec4[ \t]*\((?P<vals>[^)]+)\)[ \t]*;[ \t]*(?://.*|/\*.*\*/[ \t]*)?$",
    re.IGNORECASE,
)
_CONST_MIPMAP_RE = re.compile(
    rf"^[ \t]*const[ \t]+bool[ \t]+(?P<buf>{_COLORTEX_TOKEN})MipmapEnabled"
    r"[ \t]*=[ \t]*(?P<val>true|false)[ \t]*;[ \t]*(?://.*|/\*.*\*/[ \t]*)?$",
    re.IGNORECASE,
)
_COMMENT_FORMAT_RE = re.compile(
    rf"(?://|/\*)[ \t]*(?P<buf>{_COLORTEX_TOKEN})Format[ \t]*[:=][ \t]*(?P<fmt>[A-Za-z0-9_]+)",
    re.IGNORECASE,
)
_COMMENT_CLEAR_RE = re.compile(
    rf"(?://|/\*)[ \t]*(?P<buf>{_COLORTEX_TOKEN})(?:\.clear|Clear)[ \t]*[:=][ \t]*(?P<val>true|false)",
    re.IGNORECASE,
)
_COMMENT_MIPMAP_RE = re.compile(
    rf"(?://|/\*)[ \t]*(?P<buf>{_COLORTEX_TOKEN})(?:\.mipmap|MipmapEnabled)[ \t]*[:=][ \t]*(?P<val>true|false)",
    re.IGNORECASE,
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
    colortex_clear: dict[str, bool] = field(default_factory=dict)
    colortex_clear_colors: dict[str, list[float]] = field(default_factory=dict)
    colortex_mipmaps: dict[str, bool] = field(default_factory=dict)
    flip_buffers_by_pass: dict[str, list[str]] = field(default_factory=dict)
    no_flip_buffers_by_pass: dict[str, list[str]] = field(default_factory=dict)
    property_values: dict[str, str] = field(default_factory=dict)
    blend_by_pass: dict[str, dict[str, Any]] = field(default_factory=dict)
    alpha_test_by_pass: dict[str, dict[str, Any]] = field(default_factory=dict)
    depth_write_by_pass: dict[str, bool] = field(default_factory=dict)
    culling_by_pass: dict[str, str] = field(default_factory=dict)
    shadow_config: dict[str, Any] = field(default_factory=dict)
    warnings: list[str] = field(default_factory=list)


def canonicalize_colortex_name(raw_name: str) -> str | None:
    """Normalize colortex<N> and legacy aliases (gcolor..gaux4) -> canonical colortex0..colortex15."""
    low = raw_name.strip().lower()
    if low in LEGACY_COLORTEX_ALIAS_TO_NAME:
        return LEGACY_COLORTEX_ALIAS_TO_NAME[low]
    if low.startswith("colortex") and low[8:].isdigit():
        idx = int(low[8:])
        if 0 <= idx < 16:
            return f"colortex{idx}"
    return None


def _parse_bool_token(val: str) -> bool | None:
    low = val.strip().lower()
    if low in ("true", "1", "on", "yes"):
        return True
    if low in ("false", "0", "off", "no"):
        return False
    return None


def _parse_clear_color(val: str) -> list[float] | None:
    cleaned = val.strip()
    vm = re.match(r"^vec4\s*\(([^)]+)\)$", cleaned, re.IGNORECASE)
    if vm:
        cleaned = vm.group(1)
    tokens = [t.strip().rstrip("fF") for t in re.split(r"[\s,]+", cleaned) if t.strip()]
    if not tokens:
        return None
    nums: list[float] = []
    for tok in tokens:
        try:
            nums.append(float(tok))
        except ValueError:
            return None
    if len(nums) == 1:
        return [nums[0], nums[0], nums[0], 1.0]
    if len(nums) == 3:
        return [nums[0], nums[1], nums[2], 1.0]
    if len(nums) >= 4:
        return nums[:4]
    return None


def _parse_blend_directive(val: str) -> dict[str, Any] | None:
    tokens = [t.strip() for t in val.split() if t.strip()]
    if not tokens:
        return None
    if len(tokens) == 1 and tokens[0].lower() in ("off", "false", "none", "0"):
        return {"enabled": False}
    if len(tokens) == 2:
        return {
            "enabled": True,
            "src_rgb": tokens[0],
            "dst_rgb": tokens[1],
            "src_alpha": tokens[0],
            "dst_alpha": tokens[1],
        }
    if len(tokens) >= 4:
        return {
            "enabled": True,
            "src_rgb": tokens[0],
            "dst_rgb": tokens[1],
            "src_alpha": tokens[2],
            "dst_alpha": tokens[3],
        }
    return None


def _parse_alpha_test_directive(val: str) -> dict[str, Any] | None:
    tokens = [t.strip() for t in val.split() if t.strip()]
    if not tokens:
        return None
    if len(tokens) == 1 and tokens[0].lower() in ("off", "false", "none", "always"):
        return {"enabled": False, "func": "always", "ref": 0.0}
    if len(tokens) >= 2:
        func = tokens[0].lower()
        try:
            ref = float(tokens[1].rstrip("fF"))
        except ValueError:
            return None
        return {"enabled": func != "always", "func": func, "ref": ref}
    return None


def _parse_culling_directive(val: str) -> str | None:
    low = val.strip().lower()
    if low in ("true", "1", "on", "back"):
        return "back"
    if low in ("false", "0", "off", "none"):
        return "none"
    if low in ("front",):
        return "front"
    return None


def _normalize_pass_key(raw_pass: str) -> str:
    return raw_pass.strip().lower()


def _parse_format_token(fmt_raw: str, label: str, warnings: list[str]) -> str:
    fmt_upper = fmt_raw.strip().upper()
    if fmt_upper in _FORMAT_TO_MRTX:
        mapped, note = _FORMAT_TO_MRTX[fmt_upper]
        if note:
            warnings.append(f"{label}={fmt_raw}: {note}")
        return mapped
    warnings.append(f"Unknown {label}={fmt_raw}; defaulting to rgba16f")
    return "rgba16f"


def _strip_program_suffix(pass_token: str) -> str:
    return _normalize_pass_key(pass_token)


def parse_pipeline_directives(
    kv: dict[str, str],
    sources: list[str],
    optifine_constants: dict[str, tuple[str, str]],
) -> dict[str, Any]:
    """Parse colortex clear/clearColor/mipmap, flip, blend, alphaTest, depthWrite, culling, and shadow directives."""
    colortex_clear: dict[str, bool] = {}
    colortex_clear_colors: dict[str, list[float]] = {}
    colortex_mipmaps: dict[str, bool] = {}
    flip_buffers_by_pass: dict[str, list[str]] = {}
    blend_by_pass: dict[str, dict[str, Any]] = {}
    alpha_test_by_pass: dict[str, dict[str, Any]] = {}
    depth_write_by_pass: dict[str, bool] = {}
    culling_by_pass: dict[str, str] = {}
    warnings: list[str] = []

    # 1. Source const & comment directives (lower precedence than shaders.properties).
    for src in sources:
        for line in src.replace("\r\n", "\n").split("\n"):
            if "ClearColor" in line:
                m_cc = _CONST_CLEAR_COLOR_RE.match(line)
                if m_cc:
                    canon = canonicalize_colortex_name(m_cc.group("buf"))
                    parsed_cc = _parse_clear_color(m_cc.group("vals"))
                    if canon and parsed_cc is not None:
                        colortex_clear_colors.setdefault(canon, parsed_cc)
                    continue
            if "Clear" in line or ".clear" in line.lower():
                m_cl = _CONST_CLEAR_RE.match(line) or _COMMENT_CLEAR_RE.search(line)
                if m_cl:
                    canon = canonicalize_colortex_name(m_cl.group("buf"))
                    parsed_b = _parse_bool_token(m_cl.group("val"))
                    if canon and parsed_b is not None:
                        colortex_clear.setdefault(canon, parsed_b)
                    continue
            if "MipmapEnabled" in line or ".mipmap" in line.lower():
                m_mp = _CONST_MIPMAP_RE.match(line) or _COMMENT_MIPMAP_RE.search(line)
                if m_mp:
                    canon = canonicalize_colortex_name(m_mp.group("buf"))
                    parsed_b = _parse_bool_token(m_mp.group("val"))
                    if canon and parsed_b is not None:
                        colortex_mipmaps.setdefault(canon, parsed_b)

    # 2. shaders.properties directives (authoritative override).
    flip_state: dict[str, dict[str, bool]] = {}
    for key, val in kv.items():
        low_k = key.lower()
        # colortex<N>.clear / gaux<N>.clear / colortex<N>Clear
        m_clear = re.match(rf"^({_COLORTEX_TOKEN})(?:\.clear|clear)$", low_k)
        if m_clear:
            canon = canonicalize_colortex_name(m_clear.group(1))
            parsed_b = _parse_bool_token(val)
            if canon and parsed_b is not None:
                colortex_clear[canon] = parsed_b
            continue

        # colortex<N>.clearColor / colortex<N>ClearColor
        m_cc = re.match(rf"^({_COLORTEX_TOKEN})(?:\.clearcolor|clearcolor)$", low_k)
        if m_cc:
            canon = canonicalize_colortex_name(m_cc.group(1))
            parsed_cc = _parse_clear_color(val)
            if canon and parsed_cc is not None:
                colortex_clear_colors[canon] = parsed_cc
            else:
                warnings.append(f"Invalid clearColor directive '{key}={val}'")
            continue

        # colortex<N>.mipmap / colortex<N>MipmapEnabled
        m_mip = re.match(rf"^({_COLORTEX_TOKEN})(?:\.mipmap|mipmapenabled)$", low_k)
        if m_mip:
            canon = canonicalize_colortex_name(m_mip.group(1))
            parsed_b = _parse_bool_token(val)
            if canon and parsed_b is not None:
                colortex_mipmaps[canon] = parsed_b
            continue

        # flip.<pass>.colortex<N> = true/false
        if low_k.startswith("flip."):
            parts = key.split(".")
            if len(parts) == 3:
                pkey = _strip_program_suffix(parts[1])
                canon = canonicalize_colortex_name(parts[2])
                parsed_b = _parse_bool_token(val)
                if pkey and canon and parsed_b is not None:
                    flip_state.setdefault(pkey, {})[canon] = parsed_b
            continue

        # blend.<pass> or blend.<pass>.<buf>
        if low_k.startswith("blend."):
            parts = key.split(".")
            if len(parts) >= 2:
                pkey = _strip_program_suffix(parts[1])
                bval = _parse_blend_directive(val)
                if bval is None:
                    warnings.append(f"Invalid blend directive '{key}={val}'")
                elif len(parts) == 2:
                    existing = blend_by_pass.get(pkey)
                    if existing and "buffers" in existing:
                        bval["buffers"] = existing["buffers"]
                    blend_by_pass[pkey] = bval
                elif len(parts) == 3:
                    canon = canonicalize_colortex_name(parts[2])
                    if canon:
                        entry = blend_by_pass.setdefault(pkey, {"enabled": bval["enabled"]})
                        entry.setdefault("buffers", {})[canon] = bval
            continue

        # alphaTest.<pass> = off | <func> <ref>
        if low_k.startswith("alphatest."):
            parts = key.split(".", 1)
            pkey = _strip_program_suffix(parts[1])
            aval = _parse_alpha_test_directive(val)
            if aval is not None:
                alpha_test_by_pass[pkey] = aval
            else:
                warnings.append(f"Invalid alphaTest directive '{key}={val}'")
            continue

        # depthWrite.<pass> = true/false
        if low_k.startswith("depthwrite."):
            parts = key.split(".", 1)
            pkey = _strip_program_suffix(parts[1])
            parsed_b = _parse_bool_token(val)
            if parsed_b is not None:
                depth_write_by_pass[pkey] = parsed_b
            continue

        # culling.<pass> = true/false/back/front/none/off
        if low_k.startswith("culling."):
            parts = key.split(".", 1)
            pkey = _strip_program_suffix(parts[1])
            cval = _parse_culling_directive(val)
            if cval is not None:
                culling_by_pass[pkey] = cval
            continue

    for pkey, bmap in flip_state.items():
        flipped = sorted(buf for buf, enabled in bmap.items() if enabled)
        if flipped:
            flip_buffers_by_pass[pkey] = flipped

    # 3. Shadow configuration (shaders.properties overrides consts overrides OptiFine defaults).
    def _const_int(name: str, default: int) -> int:
        raw = kv.get(name)
        if raw is not None and _INT_RE.match(raw.strip()):
            return int(raw.strip())
        if name in optifine_constants:
            try:
                return int(float(optifine_constants[name][1]))
            except ValueError:
                pass
        return default

    def _const_float(name: str, default: float) -> float:
        raw = kv.get(name)
        if raw is not None:
            cand = raw.strip().rstrip("fF")
            if _FLOAT_RE.match(cand) or _INT_RE.match(cand):
                return float(cand)
        if name in optifine_constants:
            try:
                return float(optifine_constants[name][1].rstrip("fF"))
            except ValueError:
                pass
        return default

    def _const_bool(name: str, default: bool) -> bool:
        raw = kv.get(name)
        if raw is not None:
            parsed = _parse_bool_token(raw)
            if parsed is not None:
                return parsed
        if name in optifine_constants:
            parsed = _parse_bool_token(optifine_constants[name][1])
            if parsed is not None:
                return parsed
        return default

    hw_default = _const_bool("shadowHardwareFiltering", False)
    hw0 = _const_bool("shadowHardwareFiltering0", hw_default)
    hw1 = _const_bool("shadowHardwareFiltering1", hw_default)
    shadow_config: dict[str, Any] = {
        "resolution": _const_int("shadowMapResolution", 2048),
        "distance": _const_float("shadowDistance", 120.0),
        "sun_path_rotation": _const_float("sunPathRotation", 0.0),
        "hardware_filtering": {
            "shadowtex0": hw0,
            "shadowtex1": hw1,
        },
    }

    return {
        "colortex_clear": colortex_clear,
        "colortex_clear_colors": colortex_clear_colors,
        "colortex_mipmaps": colortex_mipmaps,
        "flip_buffers_by_pass": flip_buffers_by_pass,
        "no_flip_buffers_by_pass": {
            p: sorted(b for b, enabled in state.items() if not enabled) for p, state in flip_state.items()
        },
        "blend_by_pass": blend_by_pass,
        "alpha_test_by_pass": alpha_test_by_pass,
        "depth_write_by_pass": depth_write_by_pass,
        "culling_by_pass": culling_by_pass,
        "shadow_config": shadow_config,
        "warnings": warnings,
    }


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
        elif key.lower().endswith("format"):
            base = key[: -len("Format")]
            canon = canonicalize_colortex_name(base)
            if canon is not None:
                colortex_formats[canon] = _parse_format_token(val, key, warnings)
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
            if "Format" in line or "format" in line:
                fmt_m = _CONST_FORMAT_RE.match(line) or _COMMENT_FORMAT_RE.search(line)
                if fmt_m:
                    raw_buf = fmt_m.group("buf")
                    canon_buf = canonicalize_colortex_name(raw_buf)
                    if canon_buf is None:
                        continue
                    fmt_val = fmt_m.group("fmt")
                    const_formats[canon_buf] = _parse_format_token(fmt_val, f"const {raw_buf}Format", warnings)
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

    directives = parse_pipeline_directives(kv, scan_sources, optifine_constants)
    warnings.extend(directives["warnings"])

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
        # Reserve continuously animated controls ahead of optional material features.
        live = {"WATER_SPEED", "WATER_BUMP", "WATER_WAVE_SPEED", "WATER_WAVE_HEIGHT",
                "WATER_OPACITY", "CLOUD_SPEED", "CLOUD_OPACITY", "CLOUD_THICKNESS"}
        for ro in sorted(numeric_candidates, key=lambda r: r.name not in live):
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
        colortex_clear=directives["colortex_clear"],
        colortex_clear_colors=directives["colortex_clear_colors"],
        colortex_mipmaps=directives["colortex_mipmaps"],
        flip_buffers_by_pass=directives["flip_buffers_by_pass"],
        no_flip_buffers_by_pass=directives["no_flip_buffers_by_pass"],
        property_values=kv,
        blend_by_pass=directives["blend_by_pass"],
        alpha_test_by_pass=directives["alpha_test_by_pass"],
        depth_write_by_pass=directives["depth_write_by_pass"],
        culling_by_pass=directives["culling_by_pass"],
        shadow_config=directives["shadow_config"],
        warnings=warnings,
    )
