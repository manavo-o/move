#!/usr/bin/env python3
import argparse
import ast
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import tokenize

C_STYLE_EXTS = {
    ".c",
    ".cc",
    ".cpp",
    ".cxx",
    ".h",
    ".hh",
    ".hpp",
    ".m",
    ".mm",
    ".swift",
    ".js",
    ".jsx",
    ".mjs",
    ".cjs",
    ".ts",
    ".tsx",
    ".mts",
    ".cts",
    ".java",
    ".kt",
    ".kts",
    ".rs",
    ".go",
    ".css",
    ".scss",
    ".less",
    ".jsonc",
    ".dart",
    ".zig",
}

PYTHON_EXTS = {".py", ".pyi"}

HASH_EXTS = {
    ".sh",
    ".bash",
    ".zsh",
    ".yml",
    ".yaml",
    ".toml",
    ".ini",
    ".cfg",
    ".conf",
    ".env",
    ".gitignore",
    ".gitattributes",
    ".editorconfig",
    ".rb",
    ".pl",
    ".r",
}

HASH_FILENAMES = {
    ".gitignore",
    ".gitattributes",
    ".editorconfig",
    "Makefile",
    "Dockerfile",
    "Procfile",
}

XML_EXTS = {
    ".xml",
    ".html",
    ".htm",
    ".svg",
    ".plist",
    ".xcscheme",
    ".xib",
    ".storyboard",
}

SQL_EXTS = {".sql"}

SKIP_FILENAMES = {"project.pbxproj", "AGENTS.md"}
SKIP_EXTS = {".md", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".icns", ".pdf", ".sqlite", ".pyc"}

DIRECTIVE_PATTERNS = [
    re.compile(r"@ts-expect-error\b"),
    re.compile(r"@ts-ignore\b"),
    re.compile(r"@ts-nocheck\b"),
    re.compile(r"\beslint-disable\b"),
    re.compile(r"\beslint-enable\b"),
    re.compile(r"\bprettier-ignore\b"),
    re.compile(r"\bswiftlint:"),
    re.compile(r"\bswift-tools-version:"),
    re.compile(r"#pragma\b"),
    re.compile(r"#\s*noqa\b"),
    re.compile(r"#\s*type:\s*ignore\b"),
    re.compile(r"#\s*pyright:"),
    re.compile(r"#\s*mypy:"),
    re.compile(r"#\s*pylint:"),
    re.compile(r"#\s*ruff:"),
    re.compile(r"#\s*fmt:"),
    re.compile(r"#\s*isort:"),
    re.compile(r"#\s*pragma:"),
    re.compile(r"#\s*shellcheck\b"),
    re.compile(r"#\s*yamllint\b"),
    re.compile(r"\bclang-format\s+(on|off)\b"),
    re.compile(r"\bNOLINT(NEXTLINE)?\b"),
]

LICENSE_PATTERN = re.compile(
    r"(SPDX-License-Identifier|Copyright\s+(\(c\)|©|\d{4})|Licensed under the |Permission is hereby granted)",
    re.IGNORECASE,
)


def is_allowed_directive(text: str, line_number: int) -> bool:
    stripped = text.strip()
    if line_number == 1 and stripped.startswith("#!"):
        return True
    if any(pattern.search(stripped) for pattern in DIRECTIVE_PATTERNS):
        return True
    if line_number <= 15 and LICENSE_PATTERN.search(stripped):
        return True
    return False


def is_binary_file(path: Path) -> bool:
    try:
        chunk = path.read_bytes()[:8192]
    except OSError:
        return True
    return b"\x00" in chunk


def is_requirements_file(path: Path) -> bool:
    return path.name.startswith("requirements") and path.suffix == ".txt"


def scan_python(path: Path, source: str) -> list[tuple[int, str]]:
    violations: list[tuple[int, str]] = []
    try:
        for token in tokenize.generate_tokens(io.StringIO(source).readline):
            if token.type == tokenize.COMMENT:
                line_no = token.start[0]
                if not is_allowed_directive(token.string, line_no):
                    violations.append((line_no, token.string.strip()))
    except tokenize.TokenError as exc:
        violations.append((1, f"tokenize error: {exc}"))

    try:
        tree = ast.parse(source, filename=str(path))
    except SyntaxError as exc:
        violations.append((exc.lineno or 1, f"syntax error: {exc.msg}"))
        return violations

    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            if node.body:
                first = node.body[0]
                if (
                    isinstance(first, ast.Expr)
                    and isinstance(first.value, ast.Constant)
                    and isinstance(first.value.value, str)
                ):
                    excerpt = first.value.value.strip().splitlines()[0] if first.value.value.strip() else '""'
                    violations.append((first.lineno, f"doc comment: {excerpt}"))
    return violations


def match_cpp_raw_string(source: str, index: int) -> int | None:
    if source[index : index + 2] != 'R"':
        return None
    paren = source.find("(", index + 2)
    if paren == -1 or paren - (index + 2) > 16:
        return None
    delimiter = source[index + 2 : paren]
    if any(ch in delimiter for ch in " \t\r\n()\\"):
        return None
    end_marker = ")" + delimiter + '"'
    end = source.find(end_marker, paren + 1)
    return len(source) if end == -1 else end + len(end_marker)


def match_swift_extended_string(source: str, index: int) -> int | None:
    hashes = 0
    while index + hashes < len(source) and source[index + hashes] == "#":
        hashes += 1
    if hashes == 0 or index + hashes >= len(source):
        return None
    rest_index = index + hashes
    if source[rest_index : rest_index + 3] == '"""':
        quote = '"""'
    elif source[rest_index] == '"':
        quote = '"'
    else:
        return None
    pos = rest_index + len(quote)
    closing = quote + ("#" * hashes)
    while pos < len(source):
        if source.startswith(closing, pos):
            return pos + len(closing)
        if source[pos] == "\\" and source[pos + 1 : pos + 1 + hashes] == "#" * hashes:
            pos += 1 + hashes
            continue
        pos += 1
    return len(source)


def match_swift_extended_regex(source: str, index: int) -> int | None:
    hashes = 0
    while index + hashes < len(source) and source[index + hashes] == "#":
        hashes += 1
    if hashes == 0 or index + hashes >= len(source) or source[index + hashes] != "/":
        return None
    closing = "/" + ("#" * hashes)
    pos = index + hashes + 1
    while pos < len(source):
        if source.startswith(closing, pos):
            return pos + len(closing)
        pos += 1
    return len(source)


def looks_like_regex_start(source: str, index: int) -> bool:
    if index + 1 >= len(source):
        return False
    nxt = source[index + 1]
    if nxt in ("/", "*", " ", "\t", "\n", "\r"):
        return False
    prev_idx = index - 1
    while prev_idx >= 0 and source[prev_idx] in (" ", "\t"):
        prev_idx -= 1
    if prev_idx < 0:
        return True
    prev_ch = source[prev_idx]
    if prev_ch.isalnum() or prev_ch in (")", "]", "}", '"', "'", "`", "_"):
        return False
    return True


def find_same_line_regex_end(source: str, index: int) -> int | None:
    pos = index + 1
    escaped = False
    in_class = False
    while pos < len(source) and source[pos] not in ("\n", "\r"):
        ch = source[pos]
        if escaped:
            escaped = False
        elif ch == "\\":
            escaped = True
        elif ch == "[":
            in_class = True
        elif ch == "]" and in_class:
            in_class = False
        elif ch == "/" and not in_class:
            return pos + 1
        pos += 1
    return None


def scan_quoted(source: str, index: int, quote: str) -> int:
    pos = index + len(quote)
    escaped = False
    while pos < len(source):
        if len(quote) == 3:
            if source.startswith(quote, pos) and not escaped:
                return pos + 3
        else:
            if source[pos] == quote and not escaped:
                return pos + 1
            if quote != "`" and source[pos] in ("\n", "\r") and not escaped:
                return pos + 1
        if source[pos] == "\\" and not escaped:
            escaped = True
        else:
            escaped = False
        pos += 1
    return len(source)


def scan_c_style(path: Path, source: str) -> list[tuple[int, str]]:
    violations: list[tuple[int, str]] = []
    ext = path.suffix.lower()
    nested_block = ext in {".swift", ".rs"}
    supports_triple = ext in {".swift", ".kt", ".kts", ".java", ".dart"}
    supports_backtick = ext in {".js", ".jsx", ".mjs", ".cjs", ".ts", ".tsx", ".mts", ".cts", ".go"}
    supports_regex = ext in {".swift", ".js", ".jsx", ".mjs", ".cjs", ".ts", ".tsx", ".mts", ".cts"}

    line = 1
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        if ch == "\n":
            line += 1
            i += 1
            continue

        if ext in {".c", ".cc", ".cpp", ".cxx", ".h", ".hh", ".hpp", ".mm"} and ch == "R":
            end = match_cpp_raw_string(source, i)
            if end is not None:
                line += source[i:end].count("\n")
                i = end
                continue

        if ext == ".swift" and ch == "#":
            end = match_swift_extended_string(source, i) or match_swift_extended_regex(source, i)
            if end is not None:
                line += source[i:end].count("\n")
                i = end
                continue

        if supports_triple and source.startswith('"""', i):
            end = scan_quoted(source, i, '"""')
            line += source[i:end].count("\n")
            i = end
            continue

        if ch in ('"', "'") or (supports_backtick and ch == "`"):
            end = scan_quoted(source, i, ch)
            line += source[i:end].count("\n")
            i = end
            continue

        if source.startswith("//", i):
            newline = source.find("\n", i)
            end = n if newline == -1 else newline
            comment = source[i:end].strip()
            if not is_allowed_directive(comment, line):
                violations.append((line, comment))
            i = end
            continue

        if source.startswith("/*", i):
            start_line = line
            depth = 1
            pos = i + 2
            while pos < n and depth > 0:
                if nested_block and source.startswith("/*", pos):
                    depth += 1
                    pos += 2
                elif source.startswith("*/", pos):
                    depth -= 1
                    pos += 2
                else:
                    if source[pos] == "\n":
                        line += 1
                    pos += 1
            block_text = source[i:pos]
            if not is_allowed_directive(block_text, start_line):
                first_line = block_text.strip().splitlines()[0]
                violations.append((start_line, first_line))
            i = pos
            continue

        if supports_regex and ch == "/" and looks_like_regex_start(source, i):
            end = find_same_line_regex_end(source, i)
            if end is not None:
                i = end
                continue

        i += 1
    return violations


def is_shell_help_header(lines: list[str], index: int) -> bool:
    if index == 0 or not lines[0].startswith("#!"):
        return False
    block_start = 1
    if index < block_start:
        return False
    pos = block_start
    block_lines: list[str] = []
    while pos < len(lines) and lines[pos].lstrip().startswith("#"):
        block_lines.append(lines[pos].lstrip())
        pos += 1
    if index >= pos:
        return False
    joined = "\n".join(block_lines).lower()
    return "usage:" in joined or "--help" in joined


def scan_hash(path: Path, source: str) -> list[tuple[int, str]]:
    violations: list[tuple[int, str]] = []
    lines = source.splitlines()
    is_yaml = path.suffix.lower() in {".yml", ".yaml"}
    is_shell = path.suffix.lower() in {".sh", ".bash", ".zsh"} or (
        bool(lines) and lines[0].startswith("#!")
    )

    for line_no, raw_line in enumerate(lines, 1):
        in_single = False
        in_double = False
        escaped = False
        for idx, ch in enumerate(raw_line):
            if escaped:
                escaped = False
                continue
            if ch == "\\" and in_double:
                escaped = True
                continue
            if ch == "'" and not in_double:
                in_single = not in_single
                continue
            if ch == '"' and not in_single:
                in_double = not in_double
                continue
            if ch == "#" and not in_single and not in_double:
                if is_yaml and idx > 0 and not raw_line[idx - 1].isspace():
                    continue
                comment = raw_line[idx:].strip()
                if is_allowed_directive(comment, line_no):
                    break
                if is_shell and is_shell_help_header(lines, line_no - 1):
                    break
                violations.append((line_no, comment))
                break
    return violations


def scan_xml(source: str) -> list[tuple[int, str]]:
    violations: list[tuple[int, str]] = []
    line = 1
    i = 0
    n = len(source)
    quote: str | None = None
    in_tag = False
    while i < n:
        ch = source[i]
        if ch == "\n":
            line += 1
            i += 1
            continue
        if source.startswith("<![CDATA[", i) and quote is None:
            end = source.find("]]>", i + 9)
            end = n if end == -1 else end + 3
            line += source[i:end].count("\n")
            i = end
            continue
        if source.startswith("<!--", i) and quote is None:
            start_line = line
            end = source.find("-->", i + 4)
            end = n if end == -1 else end + 3
            text = source[i:end]
            line += text.count("\n")
            if not is_allowed_directive(text, start_line):
                violations.append((start_line, text.strip().splitlines()[0]))
            i = end
            continue
        if ch == "<" and quote is None:
            in_tag = True
        elif ch == ">" and quote is None:
            in_tag = False
        elif in_tag and ch in ('"', "'"):
            if quote is None:
                quote = ch
            elif quote == ch:
                quote = None
        i += 1
    return violations


def scan_sql(source: str) -> list[tuple[int, str]]:
    violations: list[tuple[int, str]] = []
    line = 1
    i = 0
    n = len(source)
    in_string = False
    while i < n:
        ch = source[i]
        if ch == "\n":
            line += 1
            i += 1
            continue
        if ch == "'":
            if in_string and i + 1 < n and source[i + 1] == "'":
                i += 2
                continue
            in_string = not in_string
            i += 1
            continue
        if not in_string:
            if source.startswith("--", i):
                newline = source.find("\n", i)
                end = n if newline == -1 else newline
                comment = source[i:end].strip()
                if not is_allowed_directive(comment, line):
                    violations.append((line, comment))
                i = end
                continue
            if source.startswith("/*", i):
                start_line = line
                end = source.find("*/", i + 2)
                end = n if end == -1 else end + 2
                text = source[i:end]
                line += text.count("\n")
                if not is_allowed_directive(text, start_line):
                    violations.append((start_line, text.strip().splitlines()[0]))
                i = end
                continue
        i += 1
    return violations


def check_file(path: Path) -> list[tuple[int, str]]:
    if not path.is_file() or path.name in SKIP_FILENAMES or path.suffix.lower() in SKIP_EXTS:
        return []
    if is_binary_file(path):
        return []
    try:
        source = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return []

    ext = path.suffix.lower()
    if ext in PYTHON_EXTS:
        return scan_python(path, source)
    if ext in C_STYLE_EXTS:
        return scan_c_style(path, source)
    if ext in XML_EXTS:
        return scan_xml(source)
    if ext in SQL_EXTS:
        return scan_sql(source)
    if ext in HASH_EXTS or path.name in HASH_FILENAMES or is_requirements_file(path):
        return scan_hash(path, source)
    if source.startswith("#!"):
        if "python" in source.splitlines()[0]:
            return scan_python(path, source)
        return scan_hash(path, source)
    return []


def collect_repo_files(root: Path) -> list[Path]:
    result = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard"],
        cwd=root,
        capture_output=True,
        text=True,
    )
    if result.returncode == 0:
        return [root / line for line in result.stdout.splitlines() if line]
    files: list[Path] = []
    for current, dirs, names in os.walk(root):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        for name in names:
            files.append(Path(current) / name)
    return files


def resolve_targets(paths: list[str]) -> list[Path]:
    if not paths:
        return collect_repo_files(Path.cwd())
    targets: list[Path] = []
    for raw in paths:
        target = Path(raw)
        if target.is_dir():
            for current, dirs, names in os.walk(target):
                dirs[:] = [d for d in dirs if not d.startswith(".")]
                for name in names:
                    targets.append(Path(current) / name)
        elif target.exists():
            targets.append(target)
    return targets


def main() -> int:
    parser = argparse.ArgumentParser(description="Enforce no comments in source, script, and config files.")
    parser.add_argument("paths", nargs="*", help="Files or directories to check (defaults to repository files).")
    args = parser.parse_args()

    failures = 0
    for path in sorted(set(resolve_targets(args.paths))):
        for line_no, excerpt in check_file(path):
            print(f"{path}:{line_no}: {excerpt}")
            failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
