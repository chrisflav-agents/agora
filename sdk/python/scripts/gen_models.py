#!/usr/bin/env python3
"""Generates src/agora_sdk/models.py (TypedDicts and type aliases) from docs/openapi.yaml.

The document must be bundled to JSON first (the pinned Redocly CLI of tools/redocly does that):

    tools/redocly/node_modules/.bin/redocly bundle docs/openapi.yaml --ext json -o /tmp/openapi.json
    python3 sdk/python/scripts/gen_models.py --openapi /tmp/openapi.json           # write
    python3 sdk/python/scripts/gen_models.py --openapi /tmp/openapi.json --check   # CI: fail on drift

Mapping: component schemas become TypedDicts (objects) or aliases (scalars, enums, unions);
objects defined inline get the name of their parent plus the property (`Snapshot.world` →
`SnapshotWorld`); `allOf` of objects becomes inheritance; enums become `Literal`s. Optional
properties are `NotRequired`. Nothing is validated at run time: the models are for type checkers
and editors, and the server is the authority on what is valid.
"""

import argparse
import json
import os
import sys

TARGET = os.path.join(os.path.dirname(__file__), "..", "src", "agora_sdk", "models.py")
SCALARS = {"string": "str", "integer": "int", "number": "float", "boolean": "bool", "null": "None"}


def pascal(s):
    out = "".join(p[:1].upper() + p[1:] for p in s.replace(".", "_").replace("-", "_").split("_"))
    return out


def ref_name(ref):
    return ref.rsplit("/", 1)[1]


def first_paragraph(text):
    return " ".join(text.strip().split("\n\n")[0].split())


class Gen:
    def __init__(self, spec):
        self.spec = spec
        self.schemas = spec["components"]["schemas"]
        # name -> (kind, text, deps): kind "alias" (text = expression) or "class" (text = body)
        self.defs = {}

    def resolve(self, schema):
        while "$ref" in schema:
            schema = self.schemas[ref_name(schema["$ref"])]
        return schema

    def is_object(self, schema):
        s = self.resolve(schema)
        return s.get("type") == "object" and "properties" in s or (
            "allOf" in s and any(self.is_object(p) for p in s["allOf"]))

    def ty(self, schema, ctx):
        """The Python type expression of `schema`; inline objects are defined as `ctx`."""
        if schema is True or schema == {}:
            return "Any"
        if "$ref" in schema:
            return ref_name(schema["$ref"])
        if "const" in schema:
            return f"Literal[{schema['const']!r}]"
        if "enum" in schema:
            values = [v for v in schema["enum"] if v is not None]
            t = f"Literal[{', '.join(repr(v) for v in values)}]"
            return t + " | None" if None in schema["enum"] or self.nullable(schema) else t
        for key in ("oneOf", "anyOf"):
            if key in schema:
                parts = []
                inline = [sub for sub in schema[key] if sub.get("type") != "null"]
                for i, sub in enumerate(inline):
                    t = self.ty(sub, ctx if len(inline) == 1 else f"{ctx}{i + 1}")
                    if t not in parts:
                        parts.append(t)
                if len(inline) < len(schema[key]):
                    t = "None"
                    if t not in parts:
                        parts.append(t)
                parts.sort(key=lambda p: p == "None")
                return " | ".join(parts)
        if "allOf" in schema:
            objects = [p for p in schema["allOf"] if self.is_object(p) or "properties" in p]
            if len(objects) <= 1 and all("properties" not in p for p in schema["allOf"]):
                refs = [p for p in schema["allOf"] if "$ref" in p]
                if refs:
                    return ref_name(refs[0]["$ref"])
            self.define_class(ctx, schema)
            return ctx
        types = schema.get("type")
        if isinstance(types, list):
            parts = [self.ty(dict(schema, type=t), ctx) for t in types]
            parts.sort(key=lambda p: p == "None")
            return " | ".join(parts)
        if types == "object":
            if schema.get("properties"):
                self.define_class(ctx, schema)
                return ctx
            extra = schema.get("additionalProperties")
            if isinstance(extra, dict) and extra:
                return f"dict[str, {self.ty(extra, ctx + 'Value')}]"
            return "dict[str, Any]"
        if types == "array":
            items = schema.get("items")
            return f"list[{self.ty(items, ctx + 'Item') if isinstance(items, dict) else 'Any'}]"
        if types in SCALARS:
            return SCALARS[types]
        return "Any"

    @staticmethod
    def nullable(schema):
        t = schema.get("type")
        return isinstance(t, list) and "null" in t

    def define_class(self, name, schema):
        if name in self.defs:
            return
        self.defs[name] = None  # reserve against recursion
        bases, props, required = [], {}, set(schema.get("required", []))
        parts = schema.get("allOf", []) + [schema]
        for part in parts:
            if "$ref" in part:
                base = ref_name(part["$ref"])
                if self.is_object(part):
                    bases.append(base)
                    continue
            required |= set(part.get("required", []))
            for k, v in part.get("properties", {}).items():
                props[k] = v
        lines = []
        desc = schema.get("description")
        if desc:
            lines.append(f'    """{first_paragraph(desc)}"""')
        # properties that a base class declares are redeclared only to tighten them
        inherited = set()
        for b in bases:
            inherited |= self.class_fields(self.schemas[b])
        for k, v in props.items():
            t = self.ty(v, name + pascal(k))
            if k in inherited and k not in required:
                continue
            lines.append(f"    {k}: {t}" if k in required else f"    {k}: NotRequired[{t}]")
        if not lines:
            lines.append("    pass")
        deps = set(bases)
        header = f"class {name}({', '.join(bases) or 'TypedDict'}):"
        self.defs[name] = ("class", header + "\n" + "\n".join(lines), deps)

    def class_fields(self, schema):
        fields = set(schema.get("properties", {}))
        for p in schema.get("allOf", []):
            fields |= self.class_fields(self.resolve(p))
        return fields

    def define(self, name, schema):
        if name in self.defs:
            return
        if self.is_object(schema) and "oneOf" not in schema and "anyOf" not in schema:
            self.define_class(name, schema)
            return
        self.defs[name] = None
        expr = self.ty(schema, name + "Value")
        names = {n for n in self.schemas} | {n for n in self.defs}
        deps = {tok for tok in expr.replace("[", " ").replace("]", " ").replace("|", " ").replace(",", " ").split()
                if tok in names and tok != name}
        doc = first_paragraph(schema["description"]) if schema.get("description") else None
        self.defs[name] = ("alias", (expr, doc), deps)

    def render(self):
        for name, schema in self.schemas.items():
            self.define(name, schema)
        order, seen = [], set()

        def visit(n):
            if n in seen:
                return
            seen.add(n)
            for d in sorted(self.defs[n][2]):
                if d in self.defs:
                    visit(d)
            order.append(n)

        for n in sorted(self.defs, key=lambda n: (n not in self.schemas, n)):
            visit(n)
        out = [
            "# Generated from docs/openapi.yaml by sdk/python/scripts/gen_models.py. Do not edit.",
            '"""Typed models of the agora API (docs/openapi.yaml), as TypedDicts and type aliases.',
            "",
            "Responses are plain dicts; these types describe them for type checkers and editors.",
            "Fields marked *extensible* in the document may carry values not listed here (design §6.10).",
            '"""',
            "",
            "from __future__ import annotations",
            "",
            "from typing import Any, Literal, NotRequired, TypedDict",
            "",
            f"API_VERSION = {self.spec['info']['version']!r}",
            "",
            "#: The operations of the document: path template -> HTTP methods.",
            "PATHS: dict[str, tuple[str, ...]] = {",
        ]
        for path, item in self.spec["paths"].items():
            methods = tuple(m.upper() for m in item if m in ("get", "post", "put", "patch", "delete"))
            out.append(f"    {path!r}: {methods!r},")
        out.append("}")
        for n in order:
            kind, text, _ = self.defs[n]
            out.append("")
            if kind == "class":
                out.append("")
                out.append(text)
            else:
                expr, doc = text
                out.append(f"{n} = {expr}")
                if doc:
                    out.append(f'"""{doc}"""')
        out.append("")
        out.append("__all__ = [" + ", ".join(repr(n) for n in ["API_VERSION", "PATHS", *sorted(self.defs)]) + "]")
        return "\n".join(out) + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--openapi", required=True, help="docs/openapi.yaml bundled to JSON")
    ap.add_argument("--check", action="store_true", help="fail if models.py is not up to date")
    args = ap.parse_args()
    with open(args.openapi) as f:
        generated = Gen(json.load(f)).render()
    target = os.path.normpath(TARGET)
    if args.check:
        try:
            with open(target) as f:
                current = f.read()
        except FileNotFoundError:
            current = ""
        if current != generated:
            sys.exit(f"{target} does not match docs/openapi.yaml; run sdk/python/scripts/gen_models.py")
        print(f"{target} matches docs/openapi.yaml")
    else:
        with open(target, "w") as f:
            f.write(generated)
        print(f"wrote {target}")


if __name__ == "__main__":
    main()
