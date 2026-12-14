"""Patch LSPlant master sources to use classic libc++ headers instead of `import std;`.

The NDK's libc++ has no C++23 `std` module, so every module unit gets a
global-module-fragment include of the standard headers it needs.
"""
import os
import re
import shutil
import sys

src = sys.argv[1]
dst = sys.argv[2]

if os.path.exists(dst):
    shutil.rmtree(dst)
shutil.copytree(src, dst)

COMPAT = """#pragma once
// Standard library surface used by LSPlant, included outside module purview.
#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <bitset>
#include <cassert>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <climits>
#include <cmath>
#include <compare>
#include <concepts>
#include <condition_variable>
#include <cstdarg>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <deque>
#include <exception>
#include <filesystem>
#include <forward_list>
#include <fstream>
#include <functional>
#include <future>
#include <iomanip>
#include <iostream>
#include <limits>
#include <list>
#include <locale>
#include <map>
#include <memory>
#include <mutex>
#include <new>
#include <numeric>
#include <optional>
#include <queue>
#include <random>
#include <ratio>
#include <regex>
#include <set>
#include <shared_mutex>
#include <span>
#include <sstream>
#include <stack>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <tuple>
#include <type_traits>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <variant>
#include <vector>
#include <version>
"""

compat_path = os.path.join(dst, 'std_compat.hpp')
with open(compat_path, 'w', encoding='utf-8') as f:
    f.write(COMPAT)

changed = []
for root, _, files in os.walk(dst):
    for name in files:
        if not name.endswith(('.cxx', '.cc', '.ixx', '.cpp')):
            continue
        path = os.path.join(root, name)
        text = open(path, encoding='utf-8').read()
        if 'import std;' not in text:
            continue
        rel = os.path.relpath(compat_path, os.path.dirname(path)).replace('\\', '/')
        text = text.replace('import std;', '')
        if re.search(r'^module;\s*$', text, re.M):
            text = re.sub(r'^(module;\s*\n)', r'\1#include "%s"\n' % rel, text, count=1, flags=re.M)
        else:
            text = 'module;\n#include "%s"\n' % rel + text
        open(path, 'w', encoding='utf-8').write(text)
        changed.append(path)

print('patched', len(changed), 'files')
