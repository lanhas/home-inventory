"""Compatibility entry point for the TypeScript release tool (Node >=22.18)."""
from pathlib import Path
import subprocess
import sys

if __name__ == "__main__":
    sys.exit(subprocess.call(["node", "--experimental-strip-types",
                             str(Path(__file__).resolve().with_suffix(".ts")), *sys.argv[1:]]))
