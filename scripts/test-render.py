#!/usr/bin/env python3
"""Compare offscreen Metal editor frames with the reviewed PNGs in Git."""
import argparse
import os
from pathlib import Path
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SUITE = ROOT / "scripts/render"
OUT = ROOT / "output/render-lab"
APP = Path(os.environ.get("MODEST_TEST_APP", ROOT / "build/integration/Build/Products/Release/Modest.app/Contents/MacOS/Modest")).resolve()

CODE = """// Filter active accounts by balance.
type Account = { name: string; balance: number; active: boolean };

function total(accounts: Account[]): number {
    return accounts
        .filter(a => a.active && a.balance >= 0)
        .reduce((sum, a) => sum + a.balance, 0);
}

const accounts = [
    { name: "Ada", balance: 42, active: true },
    { name: "Lin", balance: -7, active: false }
];
console.log(total(accounts));
"""
MARKDOWN = """# Release notes

A **bold** label, *emphasis*, ~~removed~~ and `inline code`.
[Read the guide](https://example.org/guide)

| Feature | Status | Count |
| :--- | :---: | ---: |
| Search | Ready | 12 |
| Tabs | Draft | 3 |

- [x] Test the renderer
- [ ] Review the screenshots

> A quote with **formatted text**.

```json
{"ok": true, "version": 3}
```
"""
UNICODE = """Heading\tValue\tUnits
Москва\tПривет, мир!
東京\t日本語と漢字
Café\tCafe\u0301  Ångström  naïve
Icons\t🚀  🌈  🙂  ❤️
Box\t┌──────┐
\t│  λπ  │
\t└──────┘

""" + "A long row of words that wraps across the viewport. " * 5
JSON = """{
  "palette": {
    "blue": "#3178c6",
    "green": "#32ab73"
  },
  "settings": {
    "enabled": true,
    "scale": 1.25
  },
  "items": [1, 2, 3],
  "invalid": ,
  "end": null
}
"""
TABLE = """id,name,km,notes
1,Eagle Ridge,12.4,"Steep, exposed"
2,Lakeside Loop,5.1,Good for kids
3,Granite Pass Traverse,28.75,
4,東山トレイル,9.3,紅葉 🍁
"""
CASES = {
    "code-light": ("ts", CODE, "goto:4:10,do:moveWordRightAndModifySelection:", {}),
    "code-dark": ("ts", CODE, "fold:4", {"appearance": "dark"}),
    # A Markdown file is shown as a page and a CSV file as a table: it is that view's frame that is compared.
    "markdown": ("md", MARKDOWN, "pageselect:3:2:5:6", {"_view": "page"}),
    "table": ("csv", TABLE, "tablesort:3,cellgo:2:2,cellgo:3:3:+", {"_view": "table"}),
    "unicode-wrap": ("txt", UNICODE, "carets:column:2:1:5:4", {"softWrap": "YES", "showInvisibles": "YES"}),
    "json-errors": ("json", JSON, "goto:6:15", {"appearance": "dark"}),
    "minimap": ("ts", CODE * 12, "scroll:45", {"minimap": "YES"}),
}

DEFAULTS = dict(windowFrame='"{{80, 80}, {760, 500}}"', toolbarInset=0, appearance="light", theme="IDEA",
                fontFamily="Menlo", fontFace="", fontBoldFace="", fontSize=13, lineSpacing=1.2,
                ligatures="NO", softWrap="NO", renderMarkdown="YES", minimap="NO", statusBar="NO",
                syntaxErrors="YES", foldImports="NO", foldComments="NO", showInvisibles="NO",
                whitespace="all", showLineEndings="YES", lineNumbers="YES", autosave="YES",
                AppleLanguages="(en)")


def capture(name, folder):
    ext, text, steps, settings = CASES[name]
    settings = dict(settings)
    view = settings.pop("_view", None)
    with tempfile.TemporaryDirectory() as work:
        source = Path(work) / f"sample.{ext}"
        source.write_text(text, encoding="utf-8")
        env = {k: v for k, v in os.environ.items() if not k.startswith("MODEST_")}
        env.update(MODEST_SNAPSHOT=str(folder / f"{name}.png"), MODEST_STATE=work + "/state",
                   MODEST_DO="wait:350," + steps, MODEST_FLASH="0.01", MODEST_AUTOSAVE="0.1")
        args = [arg for k, v in {**DEFAULTS, **settings}.items() for arg in ("-" + k, str(v))]
        subprocess.run([APP, source, *args], env=env, cwd=work, timeout=30, check=True)
    if view:
        (folder / f"{name}.png.{view}.png").replace(folder / f"{name}.png")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--record", action="store_true", help="Replace the selected reference frames")
    parser.add_argument("--cases", nargs="+", choices=CASES, default=list(CASES))
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as work:
        for name in args.cases:
            capture(name, Path(work))
        for name in args.cases:
            (Path(work) / f"{name}.png").replace(OUT / f"{name}.png")
    if args.record:
        for name in args.cases:
            with (OUT / f"{name}.png").open("rb") as png:
                width, height = struct.unpack(">II", png.read(24)[16:])
            if (width, height) != (1520, 920 if "_view" in CASES[name][3] else 1000):   # (a view stands under the tab strip)
                raise SystemExit(f"Refusing to record {width}×{height}. Use a 2× display.")
        for name in args.cases:
            (SUITE / "expected" / f"{name}.png").write_bytes((OUT / f"{name}.png").read_bytes())
            print("Recorded", name)
    else:
        raise SystemExit(subprocess.run(["xcrun", "swift", SUITE / "compare.swift", SUITE / "expected",
                                         OUT, *args.cases]).returncode)
