"""Export a macOS archive and audit the signatures in the resulting App Store PKG."""

import argparse
import hashlib
import os
import plistlib
import shutil
import subprocess
import tempfile
from pathlib import Path


def output(*command):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE).stdout


def profile_info(path):
    return plistlib.loads(output("/usr/bin/security", "cms", "-D", "-i", path))


def signed_entitlements(app):
    der = output("/usr/bin/codesign", "-d", "--entitlements", "-", "--der", app)
    xml = subprocess.run(["/usr/bin/derq", "query", "-x"], input=der,
                         stdout=subprocess.PIPE, check=True).stdout
    return plistlib.loads(xml)


def nested_code(app):
    # SwiftPM also signs resource-only bundles. Checking just the Mach-O files misses them.
    items = [p for p in app.rglob("*") if not p.is_symlink()
             and (p.suffix in {".bundle", ".framework"} and p.is_dir()
                  or p.suffix == ".dylib" and p.is_file())]
    return sorted(items, key=lambda p: (-len(p.parts), str(p)))


def leaf_certificate(item, work):
    with tempfile.TemporaryDirectory(dir=work) as directory:
        prefix = Path(directory) / "cert-"
        output("/usr/bin/codesign", "-d", "--extract-certificates=" + str(prefix), item)
        return (prefix.parent / "cert-0").read_bytes()


def verify_app(app, work):
    profile = profile_info(app / "Contents/embedded.provisionprofile")
    leaf = leaf_certificate(app, work)
    if leaf not in profile["DeveloperCertificates"]:
        raise ValueError("The application signing certificate is absent from the embedded profile")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    mismatched = []
    for item in nested_code(app):
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", item], check=True)
        if leaf_certificate(item, work) != leaf:
            mismatched.append(str(item.relative_to(app)))
        else:
            print("Verified", item.relative_to(app), flush=True)
    if mismatched:
        raise ValueError("Nested signing certificate differs from the app: " + ", ".join(mismatched))
    print("Application and nested code match profile", profile["UUID"],
          "with leaf SHA-256", hashlib.sha256(leaf).hexdigest(), flush=True)


def export(archive, profile_path, identity, installer, destination, work):
    archive_info = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
    source = archive / "Products" / archive_info["ApplicationPath"]
    app = work / source.name
    output("/usr/bin/ditto", source, app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    bundle_id = info["CFBundleIdentifier"]
    profile = profile_info(profile_path)
    team = profile["TeamIdentifier"][0]
    app_id = f"{team}.{bundle_id}"
    if ("OSX" not in profile["Platform"] or "ProvisionedDevices" in profile
            or profile.get("ProvisionsAllDevices")
            or profile["Entitlements"].get("com.apple.application-identifier") != app_id):
        raise ValueError(f"Expected a Mac App Store profile for {bundle_id}")
    if info["CFBundleVersion"] != archive_info["CFBundleVersion"]:
        raise ValueError("The archive and its application have different build numbers")

    entitlements = signed_entitlements(app)
    for debug in ("com.apple.security.get-task-allow", "get-task-allow"):
        entitlements.pop(debug, None)
    entitlements["com.apple.application-identifier"] = app_id
    entitlements["com.apple.developer.team-identifier"] = team
    entitlements_file = work / "entitlements.plist"
    entitlements_file.write_bytes(plistlib.dumps(entitlements))
    shutil.copyfile(profile_path, app / "Contents/embedded.provisionprofile")

    sign = ["/usr/bin/codesign", "--force", "--sign", identity, "--timestamp"]
    for item in nested_code(app):
        subprocess.run([*sign, item], check=True)
    subprocess.run([*sign, "--preserve-metadata=flags,runtime", "--entitlements", entitlements_file, app], check=True)

    architectures = output("/usr/bin/lipo", "-archs", app / "Contents/MacOS" / info["CFBundleExecutable"]).decode().split()
    requirements = work / "requirements.plist"
    requirements.write_bytes(plistlib.dumps({"arch": architectures, "os": [info["LSMinimumSystemVersion"]]}))
    candidate = work / "signed.pkg"
    subprocess.run(["/usr/bin/productbuild", "--product", requirements, "--component", app,
                    "/Applications", "--sign", installer, "--timestamp", candidate], check=True)
    signature = output("/usr/sbin/pkgutil", "--check-signature", candidate).decode()
    if not any(f"({team})" in line and ("3rd Party Mac Developer Installer:" in line
               or "Mac Installer Distribution:" in line) for line in signature.splitlines()):
        raise ValueError("Expected an App Store installer certificate from the app's team")

    expanded = work / "expanded"
    output("/usr/sbin/pkgutil", "--expand-full", candidate, expanded)
    packed_app, = expanded.glob("*/Payload/" + app.name)
    verify_app(packed_app, work)
    packed_info = plistlib.loads((packed_app / "Contents/Info.plist").read_bytes())
    if packed_info != info:
        raise ValueError("The packaged application Info.plist differs from the archive")
    if signed_entitlements(packed_app) != entitlements:
        raise ValueError("The packaged application has unexpected distribution entitlements")
    # The package only appears at its release path after verification, including on retries.
    os.link(candidate, destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--profile", type=Path, required=True)
    parser.add_argument("--app-identity", required=True)
    parser.add_argument("--installer-identity", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    destination = args.output.resolve()
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists():
        parser.error(f"Output already exists: {destination}")
    with tempfile.TemporaryDirectory(prefix=".app-store-", dir=destination.parent) as temp:
        export(args.archive.resolve(), args.profile.resolve(), args.app_identity, args.installer_identity,
               destination, Path(temp))
    print(destination)
