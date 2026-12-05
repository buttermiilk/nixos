import argparse
import io
from pathlib import Path
import zipfile


def add_tree(archive, source, prefix=""):
    for path in sorted(source.rglob("*")):
        if not path.is_file() or "__pycache__" in path.parts:
            continue
        name = prefix + path.relative_to(source).as_posix()
        archive.writestr(zipfile.ZipInfo(name), path.read_bytes())


def main():
    parser = argparse.ArgumentParser(description="Package the flake's Blender Lab MCP build for Windows.")
    parser.add_argument("server", type=Path, help="Nix output for .#blender-mcp")
    parser.add_argument("extension", type=Path, help="Nix output for .#blender-mcp-extension")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    server, = args.server.glob("lib/python*/site-packages/blmcp")
    extension = args.extension / "system/mcp"
    if not (extension / "blender_manifest.toml").is_file():
        parser.error("The extension package does not contain its Blender manifest.")

    addon = io.BytesIO()
    with zipfile.ZipFile(addon, "w") as archive:
        add_tree(archive, extension)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(args.output, "w") as archive:
        add_tree(archive, server, "blmcp/")
        archive.writestr(zipfile.ZipInfo("blender-mcp-addon.zip"), addon.getvalue())
        archive.writestr(zipfile.ZipInfo("run-server.py"), "from blmcp import main\n\nmain()\n")


if __name__ == "__main__":
    main()
