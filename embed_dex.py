"""Embed a dex file into a C header so the native module can write it at runtime."""
import sys

src = sys.argv[1]
dst = sys.argv[2]

data = open(src, 'rb').read()
with open(dst, 'w', encoding='ascii') as out:
    out.write('#pragma once\n')
    out.write('#include <cstddef>\n')
    out.write('static const unsigned char kHookerDex[] = {\n')
    for i in range(0, len(data), 12):
        chunk = data[i:i + 12]
        out.write('    ' + ','.join(str(b) for b in chunk) + ',\n')
    out.write('};\n')
    out.write(f'static const size_t kHookerDexLen = {len(data)};\n')

print('embedded', len(data), 'bytes ->', dst)
