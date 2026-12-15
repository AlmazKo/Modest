#!/usr/bin/env python3
"""Verify the frozen benchmark corpus, optionally extracting to a new directory."""
import argparse
import hashlib
from pathlib import Path
import tarfile
import tempfile

base = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('destination', nargs='?', type=Path, help='omit to verify only')
parser.add_argument('--private', action='store_true', help='use local session originals instead of generated records')
args = parser.parse_args()


def unpack(name, dest, omit_sessions=False):
    manifest = {}
    for line in (base / (name + '.sha256')).read_text().splitlines():
        digest, path = line.split('  ', 1)
        manifest[path] = digest
    count, total = 0, 0
    with tarfile.open(base / (name + '.tar.xz'), 'r|xz') as archive:
        for entry in archive:
            path = Path(entry.name)
            if path.is_absolute() or '..' in path.parts or not entry.isfile() or entry.name not in manifest:
                raise ValueError(f'Unexpected member: {entry.name}')
            expected = manifest.pop(entry.name)
            h = hashlib.sha256()
            target = dest / path if dest and not (omit_sessions and path.parts[0] == 'sessions') else None
            if target:
                target.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(entry) as src:
                with target.open('xb') if target else open('/dev/null', 'wb') as out:
                    for block in iter(lambda: src.read(1048576), b''):
                        h.update(block)
                        out.write(block)
            if h.hexdigest() != expected:
                raise ValueError(f'Checksum mismatch: {path}')
            count += 1
            total += entry.size
    if manifest:
        raise ValueError(f'Missing members: {list(manifest)}')
    print(f'{name}: verified {count} files, {total / 1048576:.1f} MiB')


def prepare(dest):
    unpack('editor-v1', dest, omit_sessions=args.private)
    if args.private:
        unpack('private/sessions-v1', dest)


if args.destination:
    dest = args.destination
    if dest.exists():
        parser.error('Choose an unused directory')
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        folder = Path(tmp) / 'verified'
        folder.mkdir(mode=0o700)
        prepare(folder)
        folder.rename(dest)
else:
    prepare(None)
