"""Apply a release manifest to a copy of the static HushType site."""
import argparse
from datetime import date
from html.parser import HTMLParser
import os
from pathlib import Path
import re
import tempfile
from urllib.parse import urlsplit

if __package__:
    from .release import VERSION, read_manifest, require
else:
    from release import VERSION, read_manifest, require

SITE_NAME = "qingsheng.skyliu.tech"
VOID_ELEMENTS = frozenset("area base br col embed hr img input link meta param source track wbr".split())


class SiteHTML(HTMLParser):
    def __init__(self, source):
        super().__init__()
        self.tags = []
        self.links = []
        self.feed(source)
        self.close()
        require(not self.tags and not self.rawdata, "unclosed HTML markup")

    def handle_starttag(self, tag, attrs):
        self.handle_startendtag(tag, attrs)
        if tag not in VOID_ELEMENTS:
            self.tags.append(tag)

    def handle_startendtag(self, tag, attrs):
        if tag == "a":
            self.links.extend(value for key, value in attrs if key == "href" and value)

    def handle_endtag(self, tag):
        require(self.tags and self.tags[-1] == tag, f"mismatched HTML closing tag </{tag}>")
        self.tags.pop()


def replace_one(source, pattern, replacement, name):
    result, count = re.subn(pattern, replacement, source)
    require(count == 1, f"expected one {name} in site HTML")
    return result


def update_index(source, data):
    mac, iphone = data["mac"], data["iphone"]
    version, release_link = data["version"], data["releaseUrl"]
    download = mac["downloadUrl"]
    href = r'https://github\.com/[^/"\s]+/[^/"\s]+/releases'
    dmg = rf'{href}/download/v{VERSION}/HushType-{VERSION}\.dmg'
    for style, label in (("primary", "下载 Mac 版"), ("text-action", f"下载 Mac 版 {version}")):
        source = replace_one(source,
                             rf'(<a class="{style}" href="){dmg}("(?: download)?>)下载 Mac 版(?: {VERSION})?(?= <svg)',
                             rf"\g<1>{download}\g<2>{label}", f"{style} Mac download")
    source = replace_one(source, rf'(<a href="){href}/tag/v{VERSION}">v{VERSION} 更新记录</a>',
                         rf'\g<1>{release_link}">v{version} 更新记录</a>', "release notes")
    notarized = "，已通过 Apple 公证" if mac["notarized"] else ""
    source = replace_one(source, r"安装包约 [0-9]+ MB(?:，已通过 Apple 公证)?(?=。)",
                         f"安装包约 {mac['sizeMB']} MB{notarized}", "installer size")
    ready = iphone["status"] == "testflight"
    link = f'<a href="{iphone["testflightUrl"]}">通过 TestFlight 安装</a>' if ready else None
    pending = "TestFlight 尚未开放，首个测试版本需通过 Apple 审核。"
    intro = "iPhone 版已开放 TestFlight 测试" if ready else "iPhone 版正在准备公开测试"
    faq = "iPhone 版已开放 TestFlight 测试" if ready else "iPhone 版的 TestFlight 邀请尚未开放"
    source = replace_one(source, r"(?<=Mac 版已可下载，)iPhone 版(?:正在准备公开测试|已开放 TestFlight 测试)(?=。)",
                         intro, "iPhone introduction")
    invite = r'<a href="https://testflight\.apple\.com/join/[A-Za-z0-9]+">通过 TestFlight 安装</a>'
    source = replace_one(source, rf"(?<=iOS 18 及以上。)(?:{pending}|{invite}。)",
                         f"{link}。" if ready else pending, "iPhone status")
    source = replace_one(source, r"(?:开放后|安装后)通过 TestFlight 安装，在主 App 核对服务域名并登录。|"
                         r"通过 TestFlight 安装后，在主 App 核对服务域名并登录。",
                         "通过 TestFlight 安装后，在主 App 核对服务域名并登录。" if ready else
                         "开放后通过 TestFlight 安装，在主 App 核对服务域名并登录。", "iPhone install step")
    source = replace_one(source, r"(?<=Mac 版可以直接安装，)iPhone 版(?:的 TestFlight 邀请尚未开放|已开放 TestFlight 测试)(?=。)",
                         faq, "iPhone FAQ status")
    links = SiteHTML(source).links
    require(links.count(download) == 2 and links.count(release_link) == 1, "unexpected release link count")
    for href in links:
        path = urlsplit(href).path
        if re.search(rf"/releases/(?:download|tag)/v{VERSION}(?:/|$)|(?:^|/)HushType-{VERSION}\.dmg$", path):
            require(href in (download, release_link), "obsolete or unexpected release link")
        if urlsplit(href).hostname == "testflight.apple.com":
            require(ready and href == iphone["testflightUrl"], "unexpected TestFlight link")
    return source


def update_privacy(source, data):
    version = data["version"]
    day = date.fromisoformat(data["releaseDate"])
    result = replace_one(source,
                         rf"适用于轻声 {VERSION} 的 Mac 下载版和 iPhone 公开版。更新于 [0-9]{{4}} 年 [0-9]{{1,2}} 月 [0-9]{{1,2}} 日。",
                         f"适用于轻声 {version} 的 Mac 下载版和 iPhone 公开版。更新于 {day.year} 年 {day.month} 月 {day.day} 日。",
                         "privacy version and date")
    SiteHTML(result)
    return result


def write_updates(site, changes):
    if not changes:
        return
    with tempfile.TemporaryDirectory(prefix=".site-update-", dir=site) as staging:
        staging = Path(staging)
        for path, (old, new) in changes.items():
            for suffix, content in (("old", old), ("new", new)):
                file = staging / f"{path.name}.{suffix}"
                file.write_bytes(content)
                file.chmod(path.stat().st_mode & 0o777)
        replaced = []
        try:
            for path in changes:
                os.replace(staging / f"{path.name}.new", path)
                replaced.append(path)
        except OSError:
            for path in reversed(replaced):
                os.replace(staging / f"{path.name}.old", path)
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--site-dir", type=Path, required=True)
    parser.add_argument("--check", action="store_true", help="Verify the current site without writing")
    parser.add_argument("--allow-unnotarized", action="store_true", help="Allow a local rehearsal on an isolated site copy")
    args = parser.parse_args()
    try:
        data = read_manifest(args.manifest)
        require(data["mac"]["notarized"] or args.allow_unnotarized,
                "site updates and checks require a notarized Mac release (or --allow-unnotarized for a local rehearsal)")
        require((args.site_dir / "CNAME").read_text(encoding="utf-8").strip() == SITE_NAME, "unexpected CNAME")
        changes = {}
        for name, update in (("index.html", update_index), ("privacy.html", update_privacy)):
            path = args.site_dir / name
            require(path.is_file() and not path.is_symlink(), f"expected a regular {name}")
            old = path.read_bytes()
            source = old.decode("utf-8")
            SiteHTML(source)
            new = update(source, data).encode("utf-8")
            if new != old:
                changes[path] = (old, new)
        if args.check:
            require(not changes, "site differs from manifest in " + ", ".join(path.name for path in changes))
        else:
            write_updates(args.site_dir, changes)
        print(f"Site matches {data['tag']}.")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
