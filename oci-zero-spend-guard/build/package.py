#!/usr/bin/env python3
"""Package the kill-switch as an OCI Functions code-only archive (no Docker).

Produces build/function.zip with the layout the managed python312.ol9 runtime
expects:
    function/func.py      the handler (func.handler)
    python/...            vendored Linux x86_64 dependencies (OCI SDK)
The Python FDK is provided by the runtime, so it is not packaged.

The zip is deterministic (fixed timestamps, sorted entries), so Terraform only
redeploys the function when the code or dependencies actually change.

Usage:  python build/package.py [--pip-python <python with pip>]
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
FUNCTION_DIR = os.path.join(HERE, "..", "function")
OUT = os.path.join(HERE, "function.zip")
EPOCH = (1980, 1, 1, 0, 0, 0)


def add_tree(zf, src_dir, arc_root):
    for root, dirs, files in os.walk(src_dir):
        dirs[:] = sorted(d for d in dirs if d not in ("__pycache__", "bin"))
        for f in sorted(files):
            if f.endswith((".pyc", ".pyo")):
                continue
            path = os.path.join(root, f)
            arc = arc_root + "/" + os.path.relpath(path, src_dir).replace(os.sep, "/")
            info = zipfile.ZipInfo(arc, EPOCH)
            info.external_attr = 0o644 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            with open(path, "rb") as fh:
                zf.writestr(info, fh.read())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pip-python", default=sys.executable, help="a local python that has pip")
    ap.add_argument("--python-version", default="3.12", help="must match the managed runtime")
    ap.add_argument("--platform", default="manylinux2014_x86_64", help="GENERIC_X86 application shape")
    args = ap.parse_args()

    work = tempfile.mkdtemp(prefix="zsg-pkg-")
    try:
        deps = os.path.join(work, "python")
        subprocess.run([
            args.pip_python, "-m", "pip", "install", "--quiet", "--disable-pip-version-check",
            "--target", deps, "--platform", args.platform, "--implementation", "cp",
            "--python-version", args.python_version, "--only-binary=:all:",
            "-r", os.path.join(FUNCTION_DIR, "requirements.txt"),
        ], check=True)

        fn_dir = os.path.join(work, "function")
        os.makedirs(fn_dir)
        shutil.copy(os.path.join(FUNCTION_DIR, "func.py"), fn_dir)

        with zipfile.ZipFile(OUT, "w") as zf:
            add_tree(zf, fn_dir, "function")
            add_tree(zf, deps, "python")
        print(f"wrote {OUT} ({os.path.getsize(OUT) / 1e6:.1f} MB)")
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
