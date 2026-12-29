"""Specialize declaration-level GLSL options before either stage is patched."""
import re
from pathlib import Path
from tempfile import TemporaryDirectory

# Only replace actual option declarations. Keep conditional #undef and derived
# expressions in the pack. A Metal function constant can't add/remove varyings.
_OPTION = re.compile(
    r"^([ \t]*)(?://[ \t]*)?#[ \t]*define[ \t]+(\w+)"
    r"(?:[ \t]+(-?\d+(?:\.\d+)?))?[ \t]*(?://([^\n]*))?$", re.M)
_TIERS = ("minimum", "low", "medium", "high", "ultra")


def specialize(source, settings, profile):
    tier = _TIERS.index(profile.lower()) if profile.lower() in _TIERS else None

    def substitute(match):
        indent, name, number, comment = match.groups()
        value = settings.get(name.lower())
        if number is None:
            # Prefer a pack's native procedural celestial renderer when offered.
            if name == "SHADER_SUN_MOON" and value is None:
                value = True
            if name == "WATER_PARALLAX" and value is None and tier in (0, 1):
                value = False
            if not isinstance(value, bool):
                return match[0]
            return indent + ("#define " if value else "//#define ") + name
        choices = re.search(r"\[([^\]]+)\]", comment or "")
        if not choices or match[0].lstrip().startswith("//"):
            return match[0]
        # Respect explicit profile choices and the pack's declared legal range.
        if value is None and tier is not None:
            levels = {"CLOUDS": (0, 1, 1, 2, 2), "REFLECTION": (0, 1, 1, 2, 2),
                      "REFRACTION": (0, 0, 1, 1, 2)}
            if name in levels:
                value = levels[name][tier]
        if value is None or str(value) not in choices[1].split():
            return match[0]
        return f"{indent}#define {name} {value} //{comment}"

    return _OPTION.sub(substitute, source.replace("\r\n", "\n"))


def _presentation(source):
    """Fold the universal presentation shoulder into the final fragment."""
    prefix = "    FullscreenOut in [[stage_in]],"
    output = re.compile(r"return _mrtx_finite4\((out\.\w+)\);")
    if prefix not in source or "[[buffer(3)]]" in source or len(output.findall(source)) != 1:
        return None
    source = source.replace(prefix, prefix + "\n    constant float2& _mrtx_present [[buffer(3)]],", 1)
    return output.sub(r"""float3 displayRGB = max(_mrtx_finite4(\1).rgb, 0.0f) * max(_mrtx_present.x, 0.005f);
    float peak = max(displayRGB.r, max(displayRGB.g, displayRGB.b));
    if (_mrtx_present.y > 0.5f && peak > 0.85f)
        displayRGB *= (1.0f - 0.0225f / (peak - 0.70f)) / peak;
    return float4(displayRGB, 1.0f);""", source)


def prune_entry_arguments(metal):
    """Drop unused compatibility buffers/samplers without renumbering live ABI slots."""
    entry = re.compile(r"\b(?:vertex|fragment)\s+\w+\s+\w+\s*\((.*?)\)\s*\{", re.S)
    binding = re.compile(r"\b(\w+)\s*\[\[(?:buffer|sampler)\(\d+\)\]\]")

    def strip(match):
        depth = 1
        end = match.end()
        for brace in re.finditer(r"[{}]", metal[end:]):
            depth += 1 if brace[0] == "{" else -1
            if not depth:
                body = metal[end:end + brace.start()]
                break
        else:
            return match[0]
        args = []
        for line in match[1].splitlines():
            param = binding.search(line)
            if param and line.count("[[") == 1 and not re.search(r"\b" + param[1] + r"\b", body):
                continue
            args.append(line)
        signature = "\n".join(args).rstrip().rstrip(",") + "\n"
        return match[0].replace(match[1], signature, 1) if match[1].strip() else match[0]

    return entry.sub(strip, metal)


def optimize_graph(passes, directory, profile, clears, mipmaps):
    """Elide only an exact same-size RGB identity, with no observable alpha."""
    alias = {}
    kept = []
    for p in passes:
        p["inputs"] = [alias.get(key, key) for key in p["inputs"]]
        targets = p["output_targets"]
        if p["is_final"] and p["pixel_format"] == "bgra8" and not p.get("fused_present"):
            shader = directory / p["shader_file"]
            fused = _presentation(shader.read_text(encoding="utf8"))
            if fused:
                shader.write_text(fused, encoding="utf8")
                p["fused_present"] = True
        if (p["stage"] == "composite" and not p["is_final"] and len(targets) == 1
                and p["scale"] == 1 and not p["blend"]["enabled"]
                and not p["alpha_test"]["enabled"] and not p["flip_buffers"]
                and not p["no_flip_buffers"] and clears.get(targets[0], True)):
            target = targets[0]
            metal = (directory / p["shader_file"]).read_text(encoding="utf8")
            body = "".join(metal.split("fragment ")[-1].split("{", 1)[-1].split())
            copy = ("main0_outout={};out.mrtx_fragData_0=float4(_mrtx_tex_" + target +
                    ".sample(_mrtx_lin_samp,in.uv,level(0.0)).xyz,1.0);"
                    "return_mrtx_finite4(out.mrtx_fragData_0);}")
            # Mips are generated on demand on the live side of the pool, so
            # aliasing a level-zero identity also preserves the dirty mip flag.
            if (body == copy and p["pixel_format"] == "r11f_g11f_b10f"
                    and len(p["inputs"]) == 1 and p["inputs"][0].startswith(target + "_")):
                alias[p["output"]] = p["inputs"][0]
                continue
            # Multi-level gather atlas with normalized readers. Keep dither and
            # pixel offsets in full-screen units. Never resize a history.
            consumers = [q for q in passes if p["output"] in q["inputs"]]

            def normalized_reads(q):
                text = (directory / q["shader_file"]).read_text(encoding="utf8")
                calls = [line for line in text.splitlines() if f"_mrtx_tex_{target}." in line]
                forbidden = (".read(", ".get_", "gradient2d(", "bias(", ".gather(")
                if mipmaps.get(target):
                    forbidden += ("level(",)
                return calls and all(".sample(" in line and not any(op in line for op in forbidden)
                                     for line in calls)
            if (profile.lower() in _TIERS and len(p["inputs"]) == 1
                    and not p["inputs"][0].startswith(target) and body.count(".sample(") >= 4
                    and body.count("for(") >= 8 and ".read(" not in body
                    and "discard_fragment" not in body and consumers
                    and all(normalized_reads(q) for q in consumers)):
                p["scale"] = 0.25 if profile.lower() in _TIERS[:2] else 0.5
                p["transient_output"] = True
                metal = metal.replace("float4 gl_FragCoord = in.position;",
                                      f"float4 gl_FragCoord = in.position * float4({1/p['scale']}, {1/p['scale']}, 1.0, 1.0);")
                (directory / p["shader_file"]).write_text(metal, encoding="utf8")
        kept.append(p)
    for path in {directory / p["shader_file"] for p in kept}:
        source = path.read_text(encoding="utf8")
        pruned = prune_entry_arguments(source)
        if pruned != source:
            path.write_text(pruned, encoding="utf8")
    return kept


def bundle_variants(manifest, directory, active, build):
    """Compile in isolation and share identical files across profile variants."""
    variants = {}
    with TemporaryDirectory() as tmp:
        for i, (name, settings) in enumerate(manifest["profiles"].items()):
            modes = [None] + ([not settings["taa"]] if isinstance(settings.get("taa"), bool) else [])
            for override in modes:
                if name == active and override is None:
                    continue
                result = build(tmp, name, override)
                if not result.success:
                    errors = [p for p in result.report["passes"] if p["status"] == "failed"]
                    raise ValueError(f"Profile {name} (taa={override}) failed: {str(errors)[:1200]} {result.validation}")
                entries = result.manifest["passes"]
                for entry in entries:
                    path = entry["shader_file"]
                    data = (Path(result.output_dir) / path).read_bytes()
                    original = directory / path
                    if not original.exists() or original.read_bytes() != data:
                        path = f"shaders/v{i}_{int(override is not None)}_{original.name}"
                        (directory / path).write_bytes(data)
                        entry["shader_file"] = path
                key = name if override is None else f"{name}/taa={int(override)}"
                variants[key] = {"passes": entries, "stats": result.report["summary"]}
    manifest["profile_variants"] = variants
    manifest["compiled_profile"] = active
