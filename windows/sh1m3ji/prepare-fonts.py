import argparse
import glob
from pathlib import Path
import zipfile

FONT_EXTENSIONS = {".ttf", ".otf", ".ttc"}
EXTRA_FONT_GLOBS = (
    "/nix/store/*-nerd-fonts-fantasque-sans-mono-*/share/fonts/truetype/NerdFonts/FantasqueSansM/*",
    "/nix/store/*-fantasque-sans-mono-*/share/fonts/**/*",
)


def main():
    parser = argparse.ArgumentParser(description="Bundle installable Windows fonts into a ZIP archive for the ISO.")
    parser.add_argument(
        "source",
        nargs="?",
        type=Path,
        default=Path("/home/rin/Documents/Media/fonts"),
        help="Directory containing font files (default: /home/rin/Documents/Media/fonts)",
    )
    parser.add_argument(
        "output",
        nargs="?",
        type=Path,
        default=Path("artifacts/windows/inputs/rin-fonts.zip"),
        help="Output ZIP archive path (default: artifacts/windows/inputs/rin-fonts.zip)",
    )
    args = parser.parse_args()
    source = args.source.resolve(strict=True)
    if not source.is_dir():
        parser.error(f"{source} is not a directory.")

    files = sorted(
        p for p in source.rglob("*")
        if p.is_file() and p.suffix.lower() in FONT_EXTENSIONS
    )
    for pattern in EXTRA_FONT_GLOBS:
        for match in sorted(glob.glob(pattern, recursive=True)):
            path = Path(match)
            if path.is_file() and path.suffix.lower() in FONT_EXTENSIONS:
                files.append(path)

    if not files:
        parser.error(f"No .ttf, .otf, or .ttc fonts found in {source}.")

    args.output.parent.mkdir(parents=True, exist_ok=True)
    seen_names = set()
    with zipfile.ZipFile(args.output, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for path in files:
            name = path.name
            key = name.casefold()
            if key in seen_names:
                continue
            seen_names.add(key)
            archive.writestr(zipfile.ZipInfo(name), path.read_bytes())

    print(f"Packed {len(seen_names)} fonts (including FantasqueSansM Nerd Font) into {args.output}")


if __name__ == "__main__":
    main()
