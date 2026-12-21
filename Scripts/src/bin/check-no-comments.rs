use anyhow::{Context, Result};
use regex::Regex;
use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
    process::{Command, ExitCode},
    sync::LazyLock,
};
use walkdir::WalkDir;

const C_STYLE_EXTS: &[&str] = &[
    "c", "cc", "cjs", "cpp", "css", "cts", "cxx", "dart", "go", "h", "hh", "hpp", "java", "js",
    "jsonc", "jsx", "kt", "kts", "less", "m", "mjs", "mm", "mts", "rs", "scss", "swift", "ts",
    "tsx", "zig",
];
const HASH_EXTS: &[&str] = &[
    "bash",
    "cfg",
    "conf",
    "editorconfig",
    "env",
    "gitattributes",
    "gitignore",
    "ini",
    "pl",
    "r",
    "rb",
    "sh",
    "toml",
    "yaml",
    "yml",
    "zsh",
];
const HASH_FILENAMES: &[&str] = &[
    ".editorconfig",
    ".gitattributes",
    ".gitignore",
    "Dockerfile",
    "Makefile",
    "Procfile",
];
const XML_EXTS: &[&str] = &[
    "htm",
    "html",
    "plist",
    "storyboard",
    "svg",
    "xcscheme",
    "xib",
    "xml",
];
static DIRECTIVE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"@ts-expect-error\b|@ts-ignore\b|@ts-nocheck\b|\beslint-disable\b|\beslint-enable\b|\bprettier-ignore\b|\bswiftlint:|\bswift-tools-version:|#pragma\b|#\s*noqa\b|#\s*type:\s*ignore\b|#\s*pyright:|#\s*mypy:|#\s*pylint:|#\s*ruff:|#\s*fmt:|#\s*isort:|#\s*pragma:|#\s*shellcheck\b|#\s*yamllint\b|\bclang-format\s+(on|off)\b|\bNOLINT(NEXTLINE)?\b").unwrap()
});
static LICENSE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)(SPDX-License-Identifier|Copyright\s+(\(c\)|©|\d{4})|Licensed under the |Permission is hereby granted)").unwrap()
});

#[derive(Default)]
struct Findings(Vec<(usize, String)>);

impl Findings {
    fn comment(&mut self, line: usize, text: &str) {
        if line == 1 && text.starts_with("#!")
            || line <= 15 && LICENSE.is_match(text)
            || DIRECTIVE.is_match(text)
        {
            return;
        }
        self.0.push((
            line,
            text.lines().next().unwrap_or_default().trim().to_owned(),
        ));
    }

    fn python(&mut self, source: &str) {
        let mut parser = tree_sitter::Parser::new();
        parser
            .set_language(&tree_sitter_python::LANGUAGE.into())
            .unwrap();
        let tree = parser.parse(source, None).unwrap();
        let mut cursor = tree.walk();
        loop {
            let node = cursor.node();
            let line = node.start_position().row + 1;
            let text = &source[node.byte_range()];
            match node.kind() {
                "comment" => self.comment(line, text),
                "expression_statement" if is_docstring(node, source) => {
                    self.0.push((
                        line,
                        format!("doc comment: {}", text.lines().next().unwrap_or_default()),
                    ));
                }
                _ if node.is_error() || node.is_missing() => {
                    self.0.push((line, "Python syntax error".into()))
                }
                _ => {}
            }
            if cursor.goto_first_child() {
                continue;
            }
            while !cursor.goto_next_sibling() {
                if !cursor.goto_parent() {
                    return;
                }
            }
        }
    }

    fn hash(&mut self, source: &str, yaml: bool) {
        let header: Vec<_> = source
            .lines()
            .skip(1)
            .take_while(|s| s.trim_start().starts_with('#'))
            .collect();
        let help = source.starts_with("#!")
            && header
                .iter()
                .any(|s| s.to_lowercase().contains("usage:") || s.contains("--help"));
        for (index, line) in source.lines().enumerate() {
            if help && index <= header.len() {
                continue;
            }
            let mut input = line;
            while !input.is_empty() {
                if input.starts_with('#')
                    && (!yaml
                        || line.len() == input.len()
                        || line[..line.len() - input.len()].ends_with(char::is_whitespace))
                {
                    self.comment(index + 1, input);
                    break;
                }
                let n = match input.as_bytes()[0] {
                    b'"' | b'\'' => quoted(input, &input[..1], false),
                    _ => first(input),
                };
                input = &input[n..];
            }
        }
    }

    fn code(&mut self, source: &str, ext: &str) {
        let xml = XML_EXTS.contains(&ext);
        let sql = ext == "sql";
        let nested = matches!(ext, "rs" | "swift");
        let js = matches!(
            ext,
            "js" | "jsx" | "ts" | "tsx" | "mjs" | "cjs" | "mts" | "cts"
        );
        let mut input = source;
        let mut line = 1;
        let mut in_tag = false;
        while !input.is_empty() {
            let head = input.as_bytes()[0];
            let mut comment = false;
            let n = if xml && input.starts_with("<!--") {
                comment = true;
                through(input, 4, "-->")
            } else if xml && input.starts_with("<![CDATA[") {
                through(input, 9, "]]>")
            } else if xml && !(in_tag && matches!(head, b'"' | b'\'')) {
                if head == b'<' {
                    in_tag = true
                }
                if head == b'>' {
                    in_tag = false
                }
                first(input)
            } else if input.starts_with(if sql { "--" } else { "//" }) {
                comment = true;
                input.find('\n').unwrap_or(input.len())
            } else if input.starts_with("/*") {
                comment = true;
                block(input, nested)
            } else if let Some(n) = raw_string(input, ext) {
                n
            } else if input.starts_with("\"\"\"")
                && matches!(ext, "swift" | "kt" | "kts" | "java" | "dart")
            {
                quoted(input, "\"\"\"", true)
            } else if head == b'\'' && ext == "rs" && lifetime(input) {
                1
            } else if matches!(head, b'"' | b'\'') || head == b'`' && (js || ext == "go") {
                quoted(input, &input[..1], head == b'`' || sql || ext == "rs")
            } else if head == b'/' && (js || ext == "swift") {
                regex_length(&source[..source.len() - input.len()], input).unwrap_or(1)
            } else {
                first(input)
            };
            let span = &input[..n];
            if comment {
                self.comment(line, span)
            }
            line += span.bytes().filter(|b| *b == b'\n').count();
            input = &input[n..];
        }
    }
}

fn is_docstring(node: tree_sitter::Node, source: &str) -> bool {
    let Some(parent) = node.parent() else {
        return false;
    };
    if parent.kind() != "module"
        && !(parent.kind() == "block"
            && parent
                .parent()
                .is_some_and(|n| matches!(n.kind(), "function_definition" | "class_definition")))
    {
        return false;
    }
    let mut prior = node.prev_named_sibling();
    while let Some(sibling) = prior {
        if sibling.kind() != "comment" {
            return false;
        }
        prior = sibling.prev_named_sibling();
    }
    let mut expr = node.named_child(0);
    while let Some(n) = expr {
        if n.kind() == "parenthesized_expression" {
            expr = n.named_child(0);
            continue;
        }
        let prefix = source[n.byte_range()]
            .split(['\'', '"'])
            .next()
            .unwrap_or_default();
        return matches!(n.kind(), "string" | "concatenated_string")
            && !prefix.contains(['b', 'B', 'f', 'F']);
    }
    false
}

fn first(s: &str) -> usize {
    s.chars().next().unwrap().len_utf8()
}

fn through(s: &str, start: usize, marker: &str) -> usize {
    s[start..]
        .find(marker)
        .map_or(s.len(), |i| start + i + marker.len())
}

fn quoted(s: &str, delimiter: &str, multiline: bool) -> usize {
    let mut chars = s[delimiter.len()..].char_indices();
    while let Some((offset, c)) = chars.next() {
        let i = offset + delimiter.len();
        if c == '\\' {
            chars.next();
            continue;
        }
        if !multiline && c == '\n' {
            return i + 1;
        }
        if s[i..].starts_with(delimiter) {
            return i + delimiter.len();
        }
    }
    s.len()
}

fn lifetime(s: &str) -> bool {
    let mut chars = s[1..].chars();
    chars.next().is_some_and(|c| c == '_' || c.is_alphabetic()) && chars.next() != Some('\'')
}

fn raw_string(s: &str, ext: &str) -> Option<usize> {
    if s.starts_with("R\"") && matches!(ext, "cpp" | "cc" | "cxx" | "hh" | "hpp" | "mm" | "h" | "c")
    {
        let (delimiter, _) = s[2..].split_once('(')?;
        if delimiter.len() <= 16 && !delimiter.contains([' ', '\n', '\t', ')', '\\']) {
            return Some(through(s, 3 + delimiter.len(), &format!("){delimiter}\"")));
        }
    }
    let body = match ext {
        "rs" => s.strip_prefix('r')?,
        "swift" if s.starts_with('#') => s,
        _ => return None,
    };
    let after = body.trim_start_matches('#');
    let hashes = &body[..body.len() - after.len()];
    let quote = if ext == "swift" && after.starts_with("\"\"\"") {
        "\"\"\""
    } else if after.starts_with('"') {
        "\""
    } else if ext == "swift" && after.starts_with('/') {
        "/"
    } else {
        return None;
    };
    Some(through(
        s,
        s.len() - after.len() + quote.len(),
        &format!("{quote}{hashes}"),
    ))
}

fn block(s: &str, nested: bool) -> usize {
    let mut depth = 1;
    let mut i = 2;
    while i < s.len() {
        if nested && s[i..].starts_with("/*") {
            depth += 1;
            i += 2
        } else if s[i..].starts_with("*/") {
            depth -= 1;
            i += 2;
            if depth == 0 {
                break;
            }
        } else {
            i += first(&s[i..])
        }
    }
    i
}

fn regex_length(before: &str, s: &str) -> Option<usize> {
    if before
        .trim_end_matches([' ', '\t'])
        .chars()
        .next_back()
        .is_some_and(|c| c.is_alphanumeric() || ")]}\"'\x60_".contains(c))
        || s[1..].starts_with(char::is_whitespace)
    {
        return None;
    }
    let mut class = false;
    let mut chars = s[1..].lines().next()?.char_indices();
    while let Some((i, ch)) = chars.next() {
        match ch {
            '\\' => {
                chars.next();
            }
            '[' => class = true,
            ']' => class = false,
            '/' if !class => return Some(i + 2),
            _ => {}
        }
    }
    None
}

fn scan(path: &Path, source: &str) -> Findings {
    let mut result = Findings::default();
    let filename = path.file_name().unwrap_or_default().to_string_lossy();
    let ext = path
        .extension()
        .unwrap_or_default()
        .to_string_lossy()
        .to_lowercase();
    let ext = ext.as_str();
    let shebang = source.starts_with("#!");
    if matches!(ext, "py" | "pyi") || shebang && source.lines().next().unwrap().contains("python") {
        result.python(source)
    } else if C_STYLE_EXTS.contains(&ext) || XML_EXTS.contains(&ext) || ext == "sql" {
        result.code(source, ext)
    } else if HASH_EXTS.contains(&ext)
        || HASH_FILENAMES.contains(&filename.as_ref())
        || filename.starts_with("requirements") && ext == "txt"
        || shebang
    {
        result.hash(source, matches!(ext, "yaml" | "yml"))
    }
    result
}

fn targets(mut paths: Vec<PathBuf>) -> Result<BTreeSet<PathBuf>> {
    if paths.is_empty() {
        if let Ok(output) = Command::new("git")
            .args([
                "ls-files",
                "-z",
                "--cached",
                "--others",
                "--exclude-standard",
            ])
            .output()
            && output.status.success()
        {
            return Ok(String::from_utf8(output.stdout)?
                .split_terminator('\0')
                .map(PathBuf::from)
                .collect());
        }
        paths.push(".".into());
    }
    let mut files = BTreeSet::new();
    for path in paths {
        for entry in WalkDir::new(path).into_iter().filter_entry(|e| {
            e.depth() == 0
                || !e.file_type().is_dir()
                || !e.file_name().to_string_lossy().starts_with(['.'])
                    && !matches!(e.file_name().to_str(), Some("target" | "DerivedData"))
        }) {
            let entry = entry?;
            if entry.file_type().is_file() {
                files.insert(entry.into_path());
            }
        }
    }
    Ok(files)
}

fn main() -> Result<ExitCode> {
    let paths: Vec<_> = std::env::args_os().skip(1).map(PathBuf::from).collect();
    if paths
        .iter()
        .any(|p| p == Path::new("--help") || p == Path::new("-h"))
    {
        println!("Usage: check-no-comments [FILE_OR_DIRECTORY ...]");
        return Ok(ExitCode::SUCCESS);
    }
    let mut status = ExitCode::SUCCESS;
    for path in targets(paths)? {
        if !path.is_file()
            || matches!(
                path.extension().and_then(|e| e.to_str()),
                Some(
                    "md" | "png"
                        | "jpg"
                        | "jpeg"
                        | "gif"
                        | "webp"
                        | "ico"
                        | "icns"
                        | "pdf"
                        | "sqlite"
                        | "pyc"
                        | "pbxproj"
                )
            )
        {
            continue;
        }
        let bytes = fs::read(&path).with_context(|| path.display().to_string())?;
        if bytes.iter().take(8192).any(|b| *b == 0) {
            continue;
        }
        for (line, text) in scan(&path, &String::from_utf8_lossy(&bytes)).0 {
            println!("{}:{line}: {text}", path.display());
            status = ExitCode::FAILURE;
        }
    }
    Ok(status)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lines(filename: &str, content: &str) -> Vec<usize> {
        scan(Path::new(filename), content)
            .0
            .into_iter()
            .map(|v| v.0)
            .collect()
    }

    #[test]
    fn avoids_literals_and_lifetimes() {
        assert_eq!(
            lines(
                "a.rs",
                r##"fn f<'a>(s:&'a str){let s=r#"x" //"#;} // note"##
            ),
            [1]
        );
        assert_eq!(
            lines(
                "a.swift",
                "let url = #\"http://a\"#\n/* a /* nested */\n */\n// b"
            ),
            [2, 4]
        );
        assert_eq!(lines("a.cpp", "R\"abc(//)abc\" /* note */"), [1]);
        assert_eq!(lines("a.js", "let x = /[//]/; // note"), [1]);
        assert_eq!(lines("a.sql", "SELECT 'x''--'; -- a\n/* b */"), [1, 2]);
        assert_eq!(lines("a.xml", "<![CDATA[<!-- -->]]>\n<!-- x -->"), [2]);
    }

    #[test]
    fn respects_directives() {
        assert_eq!(
            lines("a.sh", "#!/bin/sh\n# Usage: a\n# --help\necho \"#\"\n# bad"),
            [5]
        );
        assert_eq!(lines("a.yml", "key: value#fragment\nother: '#' # bad"), [2]);
        assert_eq!(
            lines(
                "a.swift",
                "// Copyright 2026\n// swiftlint:disable all\n/// doc"
            ),
            [3]
        );
        assert_eq!(
            lines(
                "a.py",
                "#!/usr/bin/python\n# noqa\nclass T:\n    'doc'\n    def f(self):\n        \"\"\"text\"\"\"\n        return '#' # note"
            ),
            [4, 6, 7]
        );
        assert!(!lines("a.py", "def invalid(:").is_empty());
    }
}
