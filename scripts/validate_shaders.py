"""Validate photonPT shader includes and GLSL structure.

Default mode checks every shader include graph and preprocessor structure
without requiring a GPU or a GLSL compiler.

Optional compiler mode:
    python scripts/validate_shaders.py --compile

Set GLSLANG_VALIDATOR to override the compiler executable. Compiler mode is
intentionally informational because Iris injects runtime uniforms and macros.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SHADER_SUFFIXES = {".glsl", ".fsh", ".vsh", ".csh"}
INCLUDE_RE = re.compile(r'^\s*#include\s+["<]([^">]+)[">]', re.MULTILINE)
UNIFORM_RE = re.compile(r"(?m)^[ \t]*uniform\s+[^;]+;")
UNIFORM_NAME_RE = re.compile(r"([A-Za-z_]\w*)\s*(?:\[[^\]]*\])?\s*;")


class ValidationError(Exception):
    pass


def mask_non_code(text: str) -> str:
    """Blank comments and string contents while preserving offsets/newlines."""
    chars = list(text)
    result = list(text)
    i = 0
    state = "code"
    while i < len(chars):
        c = chars[i]
        n = chars[i + 1] if i + 1 < len(chars) else ""
        if state == "code":
            if c == "/" and n == "/":
                result[i] = result[i + 1] = " "
                i += 2
                state = "line_comment"
                continue
            if c == "/" and n == "*":
                result[i] = result[i + 1] = " "
                i += 2
                state = "block_comment"
                continue
            if c == '"':
                result[i] = " "
                state = "string"
            elif c == "'":
                result[i] = " "
                state = "char"
        elif state == "line_comment":
            if c == "\n":
                state = "code"
            else:
                result[i] = " "
        elif state == "block_comment":
            if c == "*" and n == "/":
                result[i] = result[i + 1] = " "
                i += 2
                state = "code"
                continue
            if c != "\n":
                result[i] = " "
        elif state in {"string", "char"}:
            quote = '"' if state == "string" else "'"
            if c == "\\" and n:
                result[i] = " "
                if n != "\n":
                    result[i + 1] = " "
                i += 2
                continue
            if c == quote:
                result[i] = " "
                state = "code"
            elif c != "\n":
                result[i] = " "
        i += 1
    return "".join(result)


def resolve_include(include: str, current: Path, shaders_dir: Path) -> Path:
    if include.startswith("/"):
        candidate = shaders_dir / include.lstrip("/")
    else:
        candidate = current.parent / include
    candidate = candidate.resolve()
    try:
        candidate.relative_to(shaders_dir.resolve())
    except ValueError as exc:
        raise ValidationError(f"include escapes shaders directory: {include}") from exc
    if not candidate.is_file():
        raise ValidationError(f"missing include {include} referenced by {current}")
    return candidate


def expand_includes(path: Path, shaders_dir: Path, stack: tuple[Path, ...] = ()) -> str:
    path = path.resolve()
    if path in stack:
        chain = " -> ".join(str(p.relative_to(shaders_dir)) for p in (*stack, path))
        raise ValidationError(f"include cycle: {chain}")
    text = path.read_text(encoding="utf-8-sig")

    def replace(match: re.Match[str]) -> str:
        included = resolve_include(match.group(1), path, shaders_dir)
        return expand_includes(included, shaders_dir, (*stack, path))

    return INCLUDE_RE.sub(replace, text)


def check_structure(text: str, path: Path) -> None:
    """Check preprocessor nesting without evaluating inactive GLSL branches."""
    masked = mask_non_code(text)
    directives: list[str] = []
    for line_number, source_line in enumerate(masked.splitlines(), 1):
        match = re.match(r"\s*#\s*(if|ifdef|ifndef|elif|else|endif)\b", source_line)
        if not match:
            continue
        directive = match.group(1)
        if directive in {"if", "ifdef", "ifndef"}:
            directives.append(directive)
        elif directive in {"elif", "else"}:
            if not directives:
                raise ValidationError(f"{path}:{line_number}: {directive} without #if")
        else:
            if not directives:
                raise ValidationError(f"{path}:{line_number}: #endif without #if")
            directives.pop()
    if directives:
        raise ValidationError(f"{path}: unterminated preprocessor conditional")


def shader_files(shaders_dir: Path) -> list[Path]:
    return sorted(
        p for p in shaders_dir.rglob("*")
        if p.is_file() and p.suffix in SHADER_SUFFIXES
    )


def collect_uniforms(files: list[Path]) -> dict[str, str]:
    declarations: dict[str, str] = {}
    for path in files:
        masked = mask_non_code(path.read_text(encoding="utf-8-sig"))
        for match in UNIFORM_RE.finditer(masked):
            declaration = match.group(0).strip()
            name_match = UNIFORM_NAME_RE.search(declaration)
            if name_match:
                declarations.setdefault(name_match.group(1), declaration)
    return declarations


def declared_uniform_names(text: str) -> set[str]:
    masked = mask_non_code(text)
    names: set[str] = set()
    for match in UNIFORM_RE.finditer(masked):
        name_match = UNIFORM_NAME_RE.search(match.group(0))
        if name_match:
            names.add(name_match.group(1))
    return names


def compile_shader(
    path: Path,
    expanded: str,
    shaders_dir: Path,
    all_uniforms: dict[str, str],
    compiler: str,
) -> str | None:
    stage = {".vsh": "vert", ".fsh": "frag", ".csh": "comp"}.get(path.suffix)
    if stage is None:
        return None
    relative = path.relative_to(shaders_dir)
    version = "#version 430" if stage == "comp" else "#version 330 compatibility"
    defines = [
        "#define MC_VERSION 12111",
        "#define IS_IRIS",
        "#define MC_SHADOW_QUALITY 1.0",
        "#define MC_RENDER_QUALITY 1.0",
        "#define MC_NORMAL_MAP",
        "#define MC_SPECULAR_MAP",
    ]
    if "world-1" in relative.parts:
        defines.append("#define WORLD_NETHER")
    elif "world1" in relative.parts:
        defines.append("#define WORLD_END")
    else:
        defines.append("#define WORLD_OVERWORLD")

    extensions = re.findall(r"(?m)^\s*#extension[^\n]*", expanded)
    body = re.sub(r"(?m)^\s*#version[^\n]*", "", expanded)
    body = re.sub(r"(?m)^\s*#extension[^\n]*", "", body)
    present = declared_uniform_names(body)
    missing = [declaration for name, declaration in all_uniforms.items() if name not in present]
    header = "\n".join([version, *extensions, *defines, *missing])
    source = header + "\n" + body

    with tempfile.TemporaryDirectory(prefix="photonpt-glsl-") as temp_dir:
        temp_path = Path(temp_dir) / path.name
        temp_path.write_text(source, encoding="utf-8")
        result = subprocess.run(
            [compiler, "-S", stage, str(temp_path)],
            capture_output=True,
            text=True,
            check=False,
        )
    if result.returncode:
        return (result.stdout + result.stderr).strip()
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--shaders-dir", type=Path, default=ROOT / "shaders")
    parser.add_argument("--compile", action="store_true", help="also run glslangValidator")
    parser.add_argument(
        "--glslang",
        default=os.environ.get("GLSLANG_VALIDATOR", "glslangValidator"),
        help="glslangValidator executable",
    )
    args = parser.parse_args()
    shaders_dir = args.shaders_dir.resolve()
    files = shader_files(shaders_dir)
    if not files:
        print(f"No shader files found in {shaders_dir}", file=sys.stderr)
        return 2

    failures: list[str] = []
    expanded_files: dict[Path, str] = {}
    for path in files:
        try:
            expanded = expand_includes(path, shaders_dir)
            expanded_files[path] = expanded
            check_structure(expanded, path)
        except (OSError, ValidationError) as exc:
            failures.append(str(exc))

    if args.compile:
        all_uniforms = collect_uniforms(files)
        for path in files:
            if path not in expanded_files or path.parent.name in {"program", "include"}:
                continue
            try:
                error = compile_shader(path, expanded_files[path], shaders_dir, all_uniforms, args.glslang)
            except OSError as exc:
                error = str(exc)
            if error:
                failures.append(f"{path.relative_to(shaders_dir)}: {error}")

    if failures:
        print("Shader validation failed:", file=sys.stderr)
        for failure in failures:
            print(f"  {failure}", file=sys.stderr)
        return 1
    print(f"Validated {len(files)} shader files")
    if args.compile:
        print("Compiler mode completed; Iris runtime validation is still required")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
