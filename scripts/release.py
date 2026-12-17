"""Create and verify release manifests and print a publication plan."""
import argparse
from datetime import date
import hashlib
import json
from pathlib import Path
import re
import shlex
import subprocess

if __package__:
    from .configure import ROOT, VERSION
else:
    from configure import ROOT, VERSION


def require(condition, message):
    if not condition:
        raise ValueError(message)


def urls(repo, version):
    base = f"https://github.com/{repo}/releases"
    tag = f"v{version}"
    filename = f"HushType-{version}.dmg"
    return f"{base}/tag/{tag}", f"{base}/download/{tag}/{filename}", filename


def size_mb(size):
    return (size + 500_000) // 1_000_000


def validate(data):
    require(isinstance(data, dict) and type(data.get("schemaVersion")) is int
            and data["schemaVersion"] == 1, "expected manifest schemaVersion 1")
    version, repo, commit = (data.get(key) for key in ("version", "repo", "commit"))
    require(isinstance(version, str) and re.fullmatch(VERSION, version), "invalid version")
    require(data.get("tag") == f"v{version}", "tag must match version")
    require(isinstance(repo, str) and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*", repo),
            "repo must be a GitHub owner/repository")
    require(isinstance(commit, str) and re.fullmatch(r"[a-f0-9]{7,40}", commit), "invalid commit hash")
    release_date = data.get("releaseDate")
    require(isinstance(release_date, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", release_date),
            "releaseDate must use YYYY-MM-DD")
    try:
        date.fromisoformat(release_date)
    except ValueError:
        raise ValueError("releaseDate is not a valid calendar date") from None
    release_url, download_url, filename = urls(repo, version)
    require(data.get("releaseUrl") == release_url, "releaseUrl must match repo and tag")
    mac = data.get("mac")
    require(isinstance(mac, dict) and mac.get("filename") == filename
            and mac.get("downloadUrl") == download_url, "Mac filename and downloadUrl must match repo and tag")
    size = mac.get("bytes")
    require(type(size) is int and size > 0, "Mac bytes must be a positive integer")
    require(type(mac.get("sizeMB")) is int and mac["sizeMB"] == size_mb(size), "Mac sizeMB must match bytes")
    sha = mac.get("sha256")
    require(isinstance(sha, str) and re.fullmatch(r"[a-f0-9]{64}", sha), "invalid Mac SHA-256")
    require(type(mac.get("notarized")) is bool, "Mac notarized must be a boolean")
    iphone = data.get("iphone")
    require(isinstance(iphone, dict) and "testflightUrl" in iphone, "expected iPhone status and testflightUrl")
    status, link = iphone.get("status"), iphone["testflightUrl"]
    require(status in ("preparing", "testflight"), "invalid iPhone status")
    if status == "testflight":
        require(isinstance(link, str) and re.fullmatch(r"https://testflight\.apple\.com/join/[A-Za-z0-9]+", link),
                "TestFlight URL must be an Apple HTTPS invitation link")
    else:
        require(link is None, "preparing requires a null testflightUrl")
    return data


def read_manifest(path):
    return validate(json.loads(path.read_text(encoding="utf-8")))


def fingerprint(path):
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            size += len(block)
            digest.update(block)
    return size, digest.hexdigest()


def verify_file(data, dmg):
    mac = data["mac"]
    require(dmg.name == mac["filename"], "DMG filename does not match manifest")
    require(fingerprint(dmg) == (mac["bytes"], mac["sha256"]), "DMG size or SHA-256 does not match manifest")


def verify_notarized_dmg(dmg):
    path = str(dmg.resolve())
    checks = (
        ("codesign", "--verify", "--deep", "--strict", path),
        ("xcrun", "stapler", "validate", path),
        ("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", path),
    )
    for command in checks:
        try:
            subprocess.run(list(command), check=True, capture_output=True)
        except (OSError, subprocess.CalledProcessError):
            raise ValueError(f"DMG notarization verification failed ({command[0]})") from None


def make_manifest(args):
    release_url, download_url, filename = urls(args.repo, args.version)
    require(args.dmg.name == filename, "DMG filename must match version")
    notarized = False
    if args.notary:
        receipt = json.loads(args.notary.read_text(encoding="utf-8"))
        if isinstance(receipt, dict) and receipt.get("status") == "Accepted":
            submission_id = receipt.get("id")
            require(isinstance(submission_id, str) and submission_id.strip(),
                    "Accepted notarization receipt must contain a nonempty submission id")
            verify_notarized_dmg(args.dmg)
            notarized = True
    require(notarized or args.allow_unnotarized,
            "notarization status must be Accepted (or use --allow-unnotarized for a local rehearsal)")
    size, sha = fingerprint(args.dmg)
    data = validate({
        "schemaVersion": 1, "version": args.version, "tag": f"v{args.version}",
        "commit": args.commit, "repo": args.repo, "releaseDate": args.date, "releaseUrl": release_url,
        "mac": {"filename": filename, "downloadUrl": download_url, "bytes": size,
                "sizeMB": size_mb(size), "sha256": sha, "notarized": notarized},
        "iphone": {"status": args.iphone_status, "testflightUrl": args.testflight_url},
    })
    outputs = [path.resolve() for path in (args.out, args.status_md) if path is not None]
    inputs = {path.resolve() for path in (args.dmg, args.notary) if path is not None}
    require(len(set(outputs)) == len(outputs) and not inputs.intersection(outputs),
            "manifest and status outputs must be distinct from each other and from inputs")
    args.out.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    if args.status_md:
        iphone = args.testflight_url or "TestFlight 尚未开放"
        notary = "Accepted" if notarized else "本地演练"
        args.status_md.write_text(
            f"# 轻声 {args.version} 发布记录草稿\n\n"
            f"- 日期 {args.date}\n- 提交 `{args.commit}`\n- 标签 `{data['tag']}`\n"
            f"- Mac [{filename}]({download_url})，{size:,} 字节，约 {size_mb(size)} MB\n"
            f"- SHA-256 `{sha}`\n- 公证 {notary}\n- iPhone {iphone}\n", encoding="utf-8",
        )


def publish_plan(data, dmg):
    tag, repo, commit = (data[key] for key in ("tag", "repo", "commit"))
    require(tag != "v1.0.0", "v1.0.0 is protected")
    existing = subprocess.run(["git", "tag", "--list", tag], cwd=ROOT, check=True, capture_output=True, text=True)
    require(not existing.stdout.strip(), "tag already exists")
    require(data["mac"]["notarized"], "publication requires an Accepted notarization")
    subprocess.run(["git", "rev-parse", "--verify", f"{commit}^{{commit}}"], cwd=ROOT, check=True, capture_output=True)
    verify_file(data, dmg)
    verify_notarized_dmg(dmg)
    mac = data["mac"]
    commands = [
        ["git", "tag", "-a", tag, commit, "-m", tag],
        ["git", "push", f"https://github.com/{repo}.git", f"refs/tags/{tag}:refs/tags/{tag}"],
        ["gh", "release", "create", tag, str(dmg.resolve()), "--repo", repo, "--draft", "--verify-tag", "--title", tag],
        ["gh", "release", "download", tag, "--repo", repo, "--pattern", mac["filename"], "--dir", "release-download"],
    ]
    print("Dry run. Review the tag, draft assets and downloaded checksum before publication.")
    for command in commands:
        print(shlex.join(command))
    checksum = shlex.quote(f"{mac['sha256']}  release-download/{mac['filename']}")
    print(f"printf '%s\\n' {checksum} | shasum -a 256 -c -")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="command", required=True)
    manifest = subcommands.add_parser("manifest")
    for key in ("version", "commit", "repo"):
        manifest.add_argument(f"--{key}", required=True)
    manifest.add_argument("--dmg", type=Path, required=True)
    manifest.add_argument("--notary", type=Path)
    manifest.add_argument("--allow-unnotarized", action="store_true")
    manifest.add_argument("--iphone-status", choices=("preparing", "testflight"), required=True)
    manifest.add_argument("--testflight-url")
    manifest.add_argument("--date", default=date.today().isoformat(), help="Release date, YYYY-MM-DD")
    manifest.add_argument("--out", type=Path, required=True)
    manifest.add_argument("--status-md", type=Path)
    for name in ("verify-manifest", "publish-plan"):
        command = subcommands.add_parser(name)
        command.add_argument("--manifest", type=Path, required=True)
        command.add_argument("--dmg", type=Path, help="Defaults to the named DMG beside the manifest")
        if name == "publish-plan":
            command.add_argument("--dry-run", action="store_true", default=True, help="Print the plan (default)")
    args = parser.parse_args()
    try:
        if args.command == "manifest":
            make_manifest(args)
            print("Release manifest created.")
        else:
            data = read_manifest(args.manifest)
            dmg = args.dmg or args.manifest.with_name(data["mac"]["filename"])
            if args.command == "verify-manifest":
                verify_file(data, dmg)
                print("Release manifest and DMG verified.")
            else:
                publish_plan(data, dmg)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
