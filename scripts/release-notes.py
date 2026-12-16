"""Check the Pixora tag against the project and print the matching README notes."""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent


def release_notes(tag, project, readme):
    match = re.fullmatch(r"v(\d+\.\d+\.\d+)(-rc\.[1-9]\d*)?", tag, re.ASCII)
    if not match:
        raise ValueError("版本标签应为 vX.Y.Z 或 vX.Y.Z-rc.N")
    version, candidate = match.groups()
    versions = re.findall(r"^\s*MARKETING_VERSION:\s*(\S+)\s*$", project, re.MULTILINE)
    if versions != [version]:
        raise ValueError("标签与 Native/project.yml 中的 MARKETING_VERSION 不一致")

    title = f"## {version} 更新说明"
    sections = re.split(r"(?=^## )", readme, flags=re.MULTILINE)
    section = next((s for s in sections if s.startswith(title + "\n")), "")
    changes = [line for line in section.splitlines() if line.startswith("- ")]
    if not changes:
        raise ValueError(f"请在 README.md 的「{title}」下列出本版更新")

    status = ("**测试版** · 使用 ad-hoc 签名，未经 Apple 公证，macOS 可能阻止启动。"
              if candidate else "已通过 Developer ID 签名和 Apple 公证。")
    return "\n".join([
        status, "", "## 本版更新", "", *changes, "", "## 安装", "",
        "适用于 macOS 14 及以上版本，支持 Apple 芯片和 Intel。"
        "升级前请使用「文件 → 备份资料库…」，原片与 XMP 边车请单独备份。",
        "", "下载 DMG 和同目录的 SHA-256 文件，在下载目录执行以下命令。",
        "", "```sh", f"shasum -a 256 -c Pixora-{version}.dmg.sha256", "```", "",
        "确认校验通过后打开 DMG，将 Pixora 拖入「应用程序」。",
    ])


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/release-notes.py vX.Y.Z[-rc.N]")
    try:
        print(release_notes(sys.argv[1], (root / "Native/project.yml").read_text(),
                            (root / "README.md").read_text()))
    except ValueError as error:
        sys.exit(str(error))
