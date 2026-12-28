"""Lower the stateless Iris shaders.properties expression language to GLSL.

Only declared property uniforms are exposed. Variables form a dependency graph,
and expressions can only reference known uniforms, constants and shader options.
"""
from __future__ import annotations

import re

from .contract import IRIS_UNIFORM_MAP_V08, UniformMapping

_KEY = re.compile(r"(uniform|variable)\.(float|int|bool|vec[234])\.(\w+)$")
_TOKEN = re.compile(
    r"\d+(?:\.\d*)?(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?|"
    r"[a-zA-Z_]\w*(?:\.\w+)*|<=|>=|!=|==|&&|\|\||[+\-*/%<>()!,]"
)
_PRECEDENCE = {"||": 1, "&&": 2, "==": 3, "!=": 3, ">": 4, ">=": 4, "<": 4, "<=": 4,
               "+": 5, "-": 5, "*": 6, "/": 6, "%": 6}
_UNARY = set("sin cos tan asin acos atan abs sign floor ceil round fract sqrt exp log radians degrees".split())


def _number(arg: str) -> str:
    return f"float({arg})"


def _call(name: str, args: list[str]) -> str:
    n = len(args)
    if name == "if" and n >= 3 and n % 2:
        result = args[-1]
        for i in range(n - 3, -1, -2):
            result = f"({args[i]} ? {args[i+1]} : {result})"
        return result
    if name in ("min", "max") and n >= 2:
        result = args[0]
        for arg in args[1:]:
            result = f"{name}({result}, {arg})"
        return result
    if name == "between" and n == 3:
        return f"({args[0]} >= {args[1]} && {args[0]} <= {args[2]})"
    if name == "equals" and n == 3:
        return f"(abs({args[0]} - {args[1]}) <= {args[2]})"
    if name == "in" and n > 1:
        return "(" + " || ".join(f"{args[0]} == {a}" for a in args[1:]) + ")"
    if name == "fmod" and n == 2:
        return f"({args[0]} - {args[1]} * trunc({args[0]} / {args[1]}))"
    name = {"atan2": "atan", "torad": "radians", "todeg": "degrees", "frac": "fract"}.get(name, name)
    if ((name in _UNARY and n == 1) or (name in {"pow", "mod", "atan"} and n == 2)
            or (name in {"clamp", "mix", "smoothstep"} and n == 3)
            or (name in {"vec2", "vec3", "vec4"} and n in {1, int(name[-1])})):
        return f"{name}({', '.join(args)})"
    raise ValueError(f"unsupported function {name}/{n}")


class _Parser:
    def __init__(self, expression, symbol):
        self.tokens = _TOKEN.findall(expression)
        if "".join(self.tokens) != re.sub(r"\s+", "", expression) or len(self.tokens) > 512:
            raise ValueError("invalid or oversized expression")
        self.i = 0
        self.symbol = symbol

    def peek(self):
        return self.tokens[self.i] if self.i < len(self.tokens) else ""

    def take(self, expected=None):
        token = self.peek()
        if not token or (expected and token != expected):
            raise ValueError(f"expected {expected or 'operand'}")
        self.i += 1
        return token

    def expr(self, minimum=1):
        token = self.take()
        if token == "(":
            lhs = self.expr()
            self.take(")")
        elif token in {"+", "-", "!"}:
            lhs = f"({token}{self.expr(7)})"
        elif token[0].isdigit() or token[0] == ".":
            lhs = token + ".0" if token.isdecimal() else token
        elif self.peek() == "(":
            self.take("(")
            args = []
            if self.peek() != ")":
                args.append(self.expr())
                while self.peek() == ",":
                    self.take(",")
                    args.append(self.expr())
            self.take(")")
            lhs = _call(token, args)
        else:
            lhs = self.symbol(token)
        while _PRECEDENCE.get(self.peek(), 0) >= minimum:
            op = self.take()
            rhs = self.expr(_PRECEDENCE[op] + 1)
            lhs = f"mod({lhs}, {rhs})" if op == "%" else f"({lhs} {op} {rhs})"
            if len(lhs) > 32768:
                raise ValueError("expression too large")
        return lhs


def property_uniforms(kv: dict[str, str], options: dict, warnings: list[str]) -> dict[str, UniformMapping]:
    definitions = {}
    for key, value in kv.items():
        match = _KEY.fullmatch(key)
        if match:
            kind, dtype, name = match.groups()
            definitions[name] = kind, dtype, value.split("//")[0].strip()
    resolved = {}
    active = set()

    def resolve(name):
        if name in resolved:
            return resolved[name]
        if name in active or len(active) >= 32:
            raise ValueError(f"cyclic or deep dependency at {name}")
        active.add(name)
        try:
            _, dtype, value = definitions[name]
            parser = _Parser(value, symbol)
            result = parser.expr()
            if parser.peek() or len(result) > 32768:
                raise ValueError("trailing tokens or oversized result")
            resolved[name] = f"{dtype}({result})"
            return resolved[name]
        finally:
            active.remove(name)

    def symbol(ref):
        name, *fields = ref.split(".")
        if name in {"true", "false", "pi"}:
            return "3.141592653589793" if name == "pi" else name
        if name in definitions:
            expr, dtype = resolve(name), definitions[name][1]
        elif name in IRIS_UNIFORM_MAP_V08:
            mapping = IRIS_UNIFORM_MAP_V08[name]
            expr, dtype = mapping.expr, mapping.glsl_type
        elif name in options:
            opt = options[name]
            dtype = opt.opt_type
            if opt.binding == "uniform":
                expr = f"mrtx_u.customParamsVec[{opt.slot // 4}].{'xyzw'[opt.slot % 4]}"
            else:
                expr = name
        else:
            raise ValueError(f"unknown input {name}")
        if len(fields) == 2 and dtype == "mat4" and all(x in "0123" and len(x) == 1 for x in fields):
            return f"({expr})[{fields[1]}][{fields[0]}]"
        if fields:
            if len(fields) != 1 or len(fields[0]) != 1 or fields[0] not in "xyzwrgbastpq0123":
                raise ValueError(f"invalid field {ref}")
            field = fields[0]
            return _number(f"({expr})[{field}]" if field.isdigit() else f"({expr}).{field}")
        return _number(expr) if dtype in {"int", "enum"} else f"({expr})"

    result = {}
    for name, (kind, dtype, _) in definitions.items():
        if kind != "uniform":
            continue
        try:
            result[name] = UniformMapping(name, dtype, resolve(name))
        except (ValueError, RecursionError) as error:
            warnings.append(f"Cannot lower property uniform {name}: {error}")
    return result
