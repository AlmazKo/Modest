"""Generate a local JSONL workload ending on the first complete record at the target size."""


def resize_session(source, path, mib):
    if not source.stat().st_size:
        raise ValueError('Empty session fixture')
    with path.open('wb') as out:
        while out.tell() < mib << 20:
            with source.open('rb') as records:
                for line in records:
                    out.write(line)
                    if out.tell() >= mib << 20:
                        return
