"""Pinned Sparkle distribution, sandbox settings and the release trust root."""
import base64
import hashlib
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = "2.11.1"
DIGEST = "d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98"


def add_sparkle(contents):
    cache = ROOT / ".build/sparkle"
    cache.mkdir(parents=True, exist_ok=True)
    archive = cache / f"Sparkle-{VERSION}.tar.xz"
    if not archive.is_file():
        url = f"https://github.com/sparkle-project/Sparkle/releases/download/{VERSION}/{archive.name}"
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            partial = Path(tmp) / "download"
            subprocess.run(["curl", "--fail", "--location", "--proto", "=https",
                            "--retry", "2", "--max-time", "180", "-o", partial, url], check=True)
            if hashlib.sha256(partial.read_bytes()).hexdigest() != DIGEST:
                raise RuntimeError("Sparkle download checksum failed")
            partial.replace(archive)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != DIGEST:
        raise RuntimeError(f"Unexpected Sparkle archive in {cache}")
    # Always extract from the authenticated archive, never reuse a mutable
    # framework from a previous build. Preserve the signed XPC services.
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        subprocess.run(["tar", "-xJf", archive, "-C", tmp, "Sparkle.framework", "LICENSE"], check=True)
        framework = contents / "Frameworks/Sparkle.framework"
        shutil.copytree(Path(tmp) / "Sparkle.framework", framework, symlinks=True)
        shutil.copy2(Path(tmp) / "LICENSE", contents / "Resources/Sparkle-LICENSE.txt")
        subprocess.run(["codesign", "--verify", "--deep", "--strict", framework], check=True)


def metadata():
    public = (ROOT / "release/public-key.txt").read_text(encoding="ascii").strip()
    if len(base64.b64decode(public, validate=True)) != 32:
        raise RuntimeError("Invalid update signing public key")
    return dict(SUPublicEDKey=public, SUEnableInstallerLauncherService=True,
                SUEnableAutomaticChecks=False, SUAllowsAutomaticUpdates=False,
                SUVerifyUpdateBeforeExtraction=True, SUAllowsKeyRotationBeforeExtraction=False,
                NSAppTransportSecurity=dict(NSAllowsLocalNetworking=True))


def sandbox(identifier):
    source = ROOT / "apps/client/macos/Runner/Release.entitlements"
    permissions = plistlib.loads(source.read_bytes())
    # Only the standalone CLT build uses a short-lived loopback listener and
    # Sparkle's sandbox installer. Standard Xcode targets remain unchanged.
    permissions["com.apple.security.network.server"] = True
    permissions["com.apple.security.temporary-exception.mach-lookup.global-name"] = [
        f"{identifier}-spks", f"{identifier}-spki"
    ]
    return permissions
