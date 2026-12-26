"""Read-only report of what fills website/static/images.

It deletes nothing. It writes two lists next to the database dump you give it:
  unused_images.txt     - files whose name appears nowhere in the database dump
                          or in the site's code/templates (safe-delete candidates)
  duplicate_images.txt  - extra byte-identical copies that nothing references
                          (one copy of each group is always kept)

Usage on the server:
  python3 tools/image_report.py /var/www/wandershots /root/ws-backup/db-2026-12-26.sql
"""
import hashlib
import os
import sys
from collections import defaultdict


def gb(n):
    return f"{n / 1e9:.2f} GB"


def file_hash(path):
    h = hashlib.sha1()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    site, dump = sys.argv[1], sys.argv[2]
    images_dir = os.path.join(site, 'website', 'static', 'images')

    # Everything that can name an image: the database dump plus the site's code.
    corpus = [open(dump, encoding='utf-8', errors='ignore').read()]
    for root, _dirs, files in os.walk(os.path.join(site, 'website')):
        if os.path.abspath(root).startswith(os.path.abspath(images_dir)):
            continue
        for name in files:
            if name.endswith(('.py', '.html', '.js', '.css', '.json')):
                corpus.append(open(os.path.join(root, name), encoding='utf-8', errors='ignore').read())
    corpus = '\n'.join(corpus)
    if len(corpus) < 1000:
        sys.exit('The database dump looks empty; refusing to report (everything would look unused).')

    files = []
    for root, _dirs, names in os.walk(images_dir):
        for name in names:
            path = os.path.join(root, name)
            if os.path.isfile(path) and not os.path.islink(path):
                files.append((path, name, os.path.getsize(path)))

    used = {p for p, n, _s in files if n in corpus}
    total = sum(s for _p, _n, s in files)
    unused = [(p, s) for p, n, s in files if p not in used]

    # Duplicates: same size first, then same content.
    by_size = defaultdict(list)
    for p, _n, s in files:
        by_size[s].append(p)
    dup_extra = []
    for size, paths in by_size.items():
        if len(paths) < 2 or size == 0:
            continue
        by_hash = defaultdict(list)
        for p in paths:
            by_hash[file_hash(p)].append(p)
        for group in by_hash.values():
            if len(group) < 2:
                continue
            keep = next((p for p in group if p in used), group[0])
            dup_extra += [(p, size) for p in group if p != keep and p not in used]

    out_dir = os.path.dirname(os.path.abspath(dump))
    with open(os.path.join(out_dir, 'unused_images.txt'), 'w') as f:
        f.writelines(p + '\n' for p, _s in sorted(unused))
    with open(os.path.join(out_dir, 'duplicate_images.txt'), 'w') as f:
        f.writelines(p + '\n' for p, _s in sorted(dup_extra))

    print(f"Images folder:          {len(files)} files, {gb(total)}")
    print(f"Used by the website:    {len(used)} files, {gb(sum(s for p, _n, s in files if p in used))}")
    print(f"Not used anywhere:      {len(unused)} files, {gb(sum(s for _p, s in unused))}")
    print(f"  of which are copies:  {len(dup_extra)} files, {gb(sum(s for _p, s in dup_extra))}")
    print(f"Lists written to {out_dir}/unused_images.txt and duplicate_images.txt")
    biggest = sorted(unused, key=lambda x: -x[1])[:10]
    if biggest:
        print('Biggest unused files:')
        for p, s in biggest:
            print(f"  {gb(s):>9}  {os.path.relpath(p, images_dir)}")


if __name__ == '__main__':
    main()
