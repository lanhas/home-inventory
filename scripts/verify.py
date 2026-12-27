"""Compatibility launcher for the TypeScript verification pipeline."""
import os
from pathlib import Path
import subprocess
import sys

if __name__ == "__main__":
    command = ["node", "--experimental-strip-types", str(Path(__file__).with_suffix(".ts").resolve())]
    sys.exit(subprocess.call([*command, *sys.argv[1:]], env=dict(os.environ, JIAYOU_PYTHON=sys.executable)))
