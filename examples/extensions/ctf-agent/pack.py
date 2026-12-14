"""仅使用 Python 标准库，把示例打包为 BaoCode 可导入的 VSIX。"""

import argparse
import json
from pathlib import Path
import xml.etree.ElementTree as ET
from zipfile import ZIP_DEFLATED, ZipFile


PACKAGE_FILES = (
    "package.json",
    "package.nls.json",
    "package.nls.zh-cn.json",
    "prompts/ctf.md",
    "prompts/reverse.md",
)


def build(output: Path) -> Path:
    source = Path(__file__).resolve().parent
    manifest = json.loads((source / "package.json").read_text(encoding="utf-8"))
    nls = json.loads((source / "package.nls.json").read_text(encoding="utf-8"))
    package = ET.Element("PackageManifest", {
        "Version": "2.0.0",
        "xmlns": "http://schemas.microsoft.com/developer/vsx-schema/2011",
    })
    metadata = ET.SubElement(package, "Metadata")
    ET.SubElement(metadata, "Identity", {
        "Language": "en-US", "Id": manifest["name"],
        "Publisher": manifest["publisher"], "Version": manifest["version"],
    })
    ET.SubElement(metadata, "DisplayName").text = nls["displayName"]
    ET.SubElement(metadata, "Description").text = nls["description"]
    properties = ET.SubElement(metadata, "Properties")
    ET.SubElement(properties, "Property", {
        "Id": "Microsoft.VisualStudio.Code.Engine",
        "Value": manifest["engines"]["vscode"],
    })
    targets = ET.SubElement(package, "Installation")
    ET.SubElement(targets, "InstallationTarget", {"Id": "Microsoft.VisualStudio.Code"})
    assets = ET.SubElement(package, "Assets")
    ET.SubElement(assets, "Asset", {
        "Type": "Microsoft.VisualStudio.Code.Manifest", "Path": "extension/package.json",
    })
    types = ET.Element("Types", {
        "xmlns": "http://schemas.openxmlformats.org/package/2006/content-types",
    })
    for extension, mime in [("json", "application/json"), ("md", "text/markdown"), ("vsixmanifest", "text/xml")]:
        ET.SubElement(types, "Default", {"Extension": extension, "ContentType": mime})
    # 先读取全部输入，避免缺文件时留下看似成功的半包。
    files = {name: (source / name).read_bytes() for name in PACKAGE_FILES}
    output.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(output, "w", compression=ZIP_DEFLATED) as archive:
        archive.writestr("extension.vsixmanifest", ET.tostring(package, encoding="utf-8", xml_declaration=True))
        archive.writestr("[Content_Types].xml", ET.tostring(types, encoding="utf-8", xml_declaration=True))
        for name, content in files.items():
            archive.writestr(f"extension/{name}", content)
    return output


def main() -> None:
    root = Path(__file__).resolve().parents[3]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=root / ".tmp/ctf-agent/baocode-examples.ctf-agent-1.0.0.vsix")
    args = parser.parse_args()
    temporary = root / ".tmp"
    temporary.mkdir(exist_ok=True)
    ignore = temporary / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")
    print(build(args.output).resolve())


if __name__ == "__main__":
    main()
