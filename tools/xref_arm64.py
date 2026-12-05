#!/usr/bin/env python3
"""在 arm64/x86_64 __text 里找指向某个 C 字符串/常量地址的引用。

思路：ADRP+ADD 是 arm64 里取地址的标准写法；把两条指令的立即数合起来
算出目标 VA，和 __cstring 里字符串的 VA 比对。不依赖反汇编器，几十毫秒扫完。

  xref_arm64.py <macho> <字符串> [--arch arm64|x86_64] [--all]
"""
import re, struct, subprocess, sys, os

HERE = os.path.dirname(os.path.abspath(__file__))

def sections(path, arch=None):
    out = subprocess.check_output([sys.executable, os.path.join(HERE, 'machoslice.py'),
                                   'sections', path] + ([arch] if arch else []), text=True)
    secs = {}
    for line in out.splitlines():
        m = re.match(r"\s*(\S+),(\S+)\s+addr=0x([0-9a-f]+) size=0x([0-9a-f]+) foff=0x([0-9a-f]+)", line)
        if m:
            secs[m.group(2)] = dict(seg=m.group(1), addr=int(m.group(3),16),
                                    size=int(m.group(4),16), foff=int(m.group(5),16))
    return secs

def find_strings(path, secs, needle):
    s = secs['__cstring']
    data = open(path,'rb').read()[s['foff']:s['foff']+s['size']]
    hits = []
    for m in re.finditer(re.escape(needle.encode()) + rb'\0', data):
        hits.append(s['addr'] + m.start())
    return hits

def scan_adrp_add(text, base_va, targets):
    """返回 [(指令VA, 目标VA)]，targets 是字符串 VA 集合。"""
    res = []
    n = len(text) // 4
    words = struct.unpack(f'<{n}I', text)
    for i in range(n - 1):
        w = words[i]
        if (w & 0x9F000000) != 0x90000000:      # ADRP
            continue
        w2 = words[i+1]
        if (w2 & 0xFF800000) not in (0x91000000, 0x11000000):  # ADD imm (64/32)
            continue
        rd = w & 0x1f
        if ((w2 >> 5) & 0x1f) != rd:            # ADD 的 Rn 必须是同一个寄存器
            continue
        immlo = (w >> 29) & 0x3
        immhi = (w >> 5) & 0x7ffff
        page = (((immlo << 2) | immhi) << 12)
        if page & (1 << 32):                     # 符号扩展 33 位
            page -= (1 << 33)
        pc = base_va + i * 4
        add_imm = (w2 >> 10) & 0xfff
        if w2 & 0x00400000:                     # shift=1 → imm<<12
            add_imm <<= 12
        target = (pc & ~0xfff) + page + add_imm
        if target in targets:
            res.append((pc, target))
    return res

def main(a):
    path, needle = a[1], a[2]
    arch = a[a.index('--arch')+1] if '--arch' in a else None
    secs = sections(path, arch)
    sv = find_strings(path, secs, needle)
    if not sv:
        print(f'[!] __cstring 里没有 "{needle}"'); return 1
    print(f'"{needle}": ' + ', '.join(f'0x{v:x}' for v in sv))
    targets = set(sv)
    t = secs['__text']
    text = open(path,'rb').read()[t['foff']:t['foff']+t['size']]
    xr = scan_adrp_add(text, t['addr'], targets)
    print(f'xrefs: {len(xr)}')
    for pc, target in xr[:20 if '--all' not in a else 1000]:
        print(f'  insn 0x{pc:x} -> 0x{target:x}')
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv))
