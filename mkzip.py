"""Pack the module folder into a flashable zip with POSIX paths."""
import os
import sys
import zipfile

src = os.path.abspath(sys.argv[1])
dst = os.path.abspath(sys.argv[2])

if os.path.exists(dst):
    os.remove(dst)

with zipfile.ZipFile(dst, 'w', zipfile.ZIP_DEFLATED) as archive:
    for root, _, files in os.walk(src):
        for name in files:
            full = os.path.join(root, name)
            rel = os.path.relpath(full, src).replace('\\', '/')
            archive.write(full, rel)

print('zipped', dst, os.path.getsize(dst))
