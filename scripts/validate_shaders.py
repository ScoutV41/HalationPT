"""Validate photonPT shader includes and GLSL structure.

Default mode checks every shader include graph, preprocessor structure, and
targeted active-world dependencies without requiring a GPU or a GLSL compiler.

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
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SHADER_SUFFIXES = {".glsl", ".fsh", ".vsh", ".csh"}
INCLUDE_RE = re.compile(r'^\s*#include\s+["<]([^">]+)[">]', re.MULTILINE)
UNIFORM_RE = re.compile(r"(?m)^[ \t]*uniform\s+[^;]+;")
UNIFORM_NAME_RE = re.compile(r"([A-Za-z_]\w*)\s*(?:\[[^\]]*\])?\s*;")
DIRECTIVE_RE = re.compile(r"^\s*#\s*(if|ifdef|ifndef|elif|else|endif)\b(.*)$")
WORLD_BRANCH_INCLUDE_REQUIREMENTS = {
    ("include/sky/sky.glsl", "WORLD_END"): (
        "/include/sky/atmosphere.glsl",
        "/include/sky/stars.glsl",
    ),
}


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


def extract_world_branch(text: str, macro: str, path: Path) -> str:
    """Extract a simple defined-macro branch while respecting nested conditionals."""
    source_lines = text.splitlines()
    masked_lines = mask_non_code(text).splitlines()
    branch_re = re.compile(
        rf"^\s*defined\s*\(?\s*{re.escape(macro)}\s*\)?\s*$"
    )
    start = None
    for index, masked_line in enumerate(masked_lines):
        match = DIRECTIVE_RE.match(masked_line)
        if (
            match
            and match.group(1) in {"if", "elif"}
            and branch_re.match(match.group(2))
        ):
            start = index
            break
    if start is None:
        raise ValidationError(f"{path}: could not find {macro} branch")

    depth = 0
    branch = [source_lines[start]]
    for index in range(start + 1, len(source_lines)):
        match = DIRECTIVE_RE.match(masked_lines[index])
        if match:
            directive = match.group(1)
            if directive in {"if", "ifdef", "ifndef"}:
                depth += 1
            elif directive == "endif":
                if depth == 0:
                    return "\n".join(branch)
                depth -= 1
            elif depth == 0 and directive in {"elif", "else"}:
                return "\n".join(branch)
        branch.append(source_lines[index])
    raise ValidationError(f"{path}: unterminated {macro} branch")


def world_branch_includes(text: str, macro: str, path: Path) -> set[str]:
    """Return active-looking includes in a world branch, excluding comments."""
    branch = extract_world_branch(text, macro, path)
    masked_branch = mask_non_code(branch)
    includes = set()
    for match in INCLUDE_RE.finditer(branch):
        masked_directive = masked_branch[match.start() : match.end()]
        if "#include" in masked_directive:
            includes.add(match.group(1))
    return includes


def check_world_branch_dependencies(shaders_dir: Path) -> int:
    """Check includes required by specific active-world shader branches."""
    checks = 0
    for (relative_path, macro), required in WORLD_BRANCH_INCLUDE_REQUIREMENTS.items():
        path = shaders_dir / relative_path
        if not path.is_file():
            continue
        includes = world_branch_includes(
            path.read_text(encoding="utf-8-sig"), macro, path
        )
        missing = [include for include in required if include not in includes]
        if missing:
            raise ValidationError(
                f"{path}: {macro} branch missing required includes: "
                + ", ".join(missing)
            )
        for include in required:
            resolve_include(include, path, shaders_dir)
        checks += 1
    return checks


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
    parser.add_argument(
        "--compile", action="store_true", help="also run glslangValidator"
    )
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

    world_checks = 0
    try:
        world_checks = check_world_branch_dependencies(shaders_dir)
    except (OSError, ValidationError) as exc:
        failures.append(str(exc))

    if failures:
        print("Shader validation failed:", file=sys.stderr)
        for failure in failures:
            print(f"  {failure}", file=sys.stderr)
        return 1
    print(f"Validated {len(files)} shader files (include structure)")
    print(f"Static world-branch checks passed: {world_checks}")
    if not args.compile:
        print("Compiler validation not run (optional --compile mode)")
        return 0

    compiler = shutil.which(args.glslang)
    if compiler is None:
        print(
            f"Compiler validation not run: executable not found: {args.glslang}",
            file=sys.stderr,
        )
        return 1
    try:
        version = subprocess.run(
            [compiler, "--version"],
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        print(
            f"Compiler validation not run: could not execute {args.glslang}: {exc}",
            file=sys.stderr,
        )
        return 1
    if version.returncode:
        detail = (version.stdout + version.stderr).strip()
        print(
            f"Compiler validation not run: {args.glslang} --version failed: {detail}",
            file=sys.stderr,
        )
        return 1

    compiler_failures: list[str] = []
    compiled_count = 0
    all_uniforms = collect_uniforms(files)
    for path in files:
        if (
            path not in expanded_files
            or path.parent.name in {"program", "include"}
            or path.suffix not in {".vsh", ".fsh", ".csh"}
        ):
            continue
        compiled_count += 1
        try:
            error = compile_shader(
                path, expanded_files[path], shaders_dir, all_uniforms, compiler
            )
        except OSError as exc:
            error = str(exc)
        if error:
            compiler_failures.append(f"{path.relative_to(shaders_dir)}: {error}")

    if compiler_failures:
        print("Compiler validation failed:", file=sys.stderr)
        for failure in compiler_failures:
            print(f"  {failure}", file=sys.stderr)
        return 1
    if compiled_count == 0:
        print("Compiler validation not run: no entry points found", file=sys.stderr)
        return 1
    print(
        f"Compiler validation passed for {compiled_count} entry points; "
        "Iris runtime validation is still required"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
