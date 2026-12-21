#!/usr/bin/env python3
import os
from pathlib import Path
import sys

manifest = Path(__file__).resolve().with_name("Cargo.toml")
os.execvp("cargo", ["cargo", "run", "--locked", "--quiet", "--release", "--manifest-path", str(manifest), "--bin", "check-no-comments", "--", *sys.argv[1:]])
