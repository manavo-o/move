No comments in code. Never write comments (//, /* */, #, <!-- -->, doc comments) in any source, script, or config file. Name things so code reads itself and put the "why" in the commit message. Only tool-read directives stay: shebangs, license headers, compiler/linter/type directives (@ts-expect-error, eslint-disable, #pragma, swiftlint:, # noqa), and a script's --help header.

Run `python3 Scripts/check_no_comments.py` to verify there are no disallowed comments before committing.
