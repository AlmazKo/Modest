#!/usr/bin/env python3
"""Open disposable large files, edit the final record and check every saved byte."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "build/integration/Build/Products/Release/Modest.app/Contents/MacOS/Modest"


def fixture(path, size):
    prefix, row, last, suffix = {
        "json": (b"[\n", b'{"value":"sample","a":[1,2],"b":"%s"},\n', b'{"value":"sample"}\n', b"]\n"),
        "jsonl": (b"", b'{"value":"sample","a":[1,2],"b":"%s"}\n', b'{"value":"sample"}\n', b""),
        "yaml": (b"records:\n", b'  - value: "sample %s"\n', b'  - value: "sample"\n', b""),
        "xml": (b"<records>\n", b'  <record value="sample">%s</record>\n', b'  <record value="sample"/>\n', b"</records>\n"),
    }[path.suffix[1:]]
    width = 250
    record = row % (b"a" * (width - len(row) + 2))
    count, extra = divmod(size - len(prefix + last + suffix), width)
    last = last[:-1] + b" " * extra + b"\n"
    expected = hashlib.sha256()
    with path.open("wb") as file:
        file.write(prefix)
        expected.update(prefix)
        batch = record * 4096
        for _ in range(count // 4096):
            file.write(batch)
            expected.update(batch)
        tail = record * (count % 4096)
        file.write(tail + last + suffix)
        expected.update(tail + last.replace(b"sample", b"Xsample") + suffix)
    assert path.stat().st_size == size
    return count + prefix.count(b"\n") + 1, last.index(b"sample") + 1, expected.digest()


def run(app, folder, ext, size, wait):
    path = folder / f"large.{ext}"
    line, column, expected = fixture(path, size)
    env = {k: v for k, v in os.environ.items() if not k.startswith("MODEST_")}
    env.update(MODEST_AUTOSAVE="0.15", MODEST_STATE=str(folder / "state.json"), MODEST_TRACE="1",
               MODEST_SNAPSHOT=str(folder / "frame.png"),
               MODEST_DO=f"wait:{wait},profile,goto:{line}:{column},type:X,profile,wait:3000,profile")
    result = subprocess.run([app, path, "-autosave", "YES", "-fullJSONParsing", "NO", "-softWrap", "NO"],
                            cwd=folder, env=env, capture_output=True, timeout=wait / 1000 + 40)
    trace = result.stderr.decode(errors="replace")
    matches = re.findall(r"([\d.]+) ms  profile open (\S+) \d+ (\d+) (\d+) (\d+)", trace)
    assert result.returncode == 0 and len(matches) == 3, trace[-2000:]
    _, mode, rows, settled, _ = matches[0]
    assert mode == ("json" if ext == "jsonl" else ext) + "-light", mode
    ready = re.search(r"([\d.]+) ms  light indexed " + rows + " lines", trace)
    assert ready and float(ready[1]) <= float(matches[0][0]), trace[-2000:]
    assert "autosave commit end" in trace, trace[-2000:]
    saved = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            saved.update(chunk)
    assert saved.digest() == expected, f"{ext} save differs"
    first = re.search(r"([\d.]+) ms  first frame presented", trace)
    peak = int(matches[-1][4])
    print(f"{ext},{size},{rows},{first[1]},{ready[1]},{int(settled)/2**20:.1f},{peak/2**20:.1f},OK", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=APP)
    parser.add_argument("--mb", type=int, nargs="+", default=[500, 1000])
    parser.add_argument("--formats", nargs="+", choices=["json", "jsonl", "yaml", "xml"], default=["json", "jsonl", "yaml", "xml"])
    parser.add_argument("--wait", type=int, default=5000, help="milliseconds to allow for indexing")
    args = parser.parse_args()
    print("format,bytes,lines,first_frame_ms,index_ready_ms,open_MiB,peak_MiB,sha256", flush=True)
    for mb in args.mb:
        if mb < 8:
            parser.error("Use sizes of at least 8 MB for the large-file modes")
        for fmt in args.formats:
            with tempfile.TemporaryDirectory() as work:
                run(args.app.resolve(), Path(work), fmt, mb * 1000000, args.wait)
