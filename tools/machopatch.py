#!/usr/bin/env python3
"""Mach-O 离线补丁工具（macOS 版的核心）。

为什么走离线补丁而不是运行时注入改码：arm64 macOS 上给已签名 __TEXT 页加写权限
会被内核直接拒（mprotect/mach_vm_protect 都返回 protection failure，强写则 SIGBUS），
所以「运行时 hook 改机器码」这条路在这里不成立。改成「启动前改文件 + 重签」，
既绕开 W^X，也天然可回滚。

  machopatch.py strings <macho> <子串>            # 在 __cstring 里找字符串和它的 VA
  machopatch.py hex     <macho> <VA> [--n 32]    # 按 VA 看机器码
  machopatch.py patch   <macho> <VA> <期望值> <新值> [--arch arm64|x86_64] [--dry]
  machopatch.py verify  <macho> <VA> <期望值>
"""
import json, re, struct, sys, os

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from machoslice import sections, read_fat, pick

def secs_of(path, arch=None):
    _, s = sections(path, arch)
    return {x['sect']: x for x in s}, s

def va_to_foff(secs, va):
    for s in secs.values():
        if s['addr'] <= va < s['addr'] + s['size']:
            return s['foff'] + (va - s['addr']), s['sect']
    return None, None

def do_strings(path, needle):
    secs, allsecs = secs_of(path)
    s = secs['__cstring']
    blob = open(path, 'rb').read()[s['foff']:s['foff'] + s['size']]
    hits = [m.start() for m in re.finditer(re.escape(needle.encode()) + rb'\0', blob)]
    if not hits:
        print(f'__cstring 里没有 "{needle}"')
        return 1
    for h in hits:
        va = s['addr'] + h
        print(f'0x{va:x}  {h + s["foff"]:#x}(file)  {needle}')
    return 0

def do_hex(path, va, n):
    secs, _ = secs_of(path)
    foff, sect = va_to_foff(secs, va)
    if foff is None:
        print('VA 不在任何段内'); return 1
    data = open(path, 'rb').read()[foff:foff + n]
    for i in range(0, len(data), 4):
        w = struct.unpack_from('<I', data, i)[0]
        print(f'0x{va + i:012x}  {data[i:i+4].hex()}  0x{w:08x}')
    return 0

def do_patch(path, va, expect, new, arch, dry):
    buf = bytearray(open(path, 'rb').read())
    data, slices = read_fat(path)
    cpu, base, size = pick(slices, arch)
    secs, _ = secs_of(path, arch)
    foff, sect = va_to_foff(secs, va)
    if foff is None:
        print('VA 不在任何段内'); return 1
    cur = buf[foff:foff + 4]
    if len(expect) != 4 or len(new) != 4:
        print('期望值/新值都必须是 4 字节（8 个十六进制字符）'); return 1
    if cur != expect:
        print(f'0x{va:x}（{sect}）当前 {cur.hex()} != 期望 {expect.hex()}，未改动')
        return 1
    print(f'0x{va:x}（{sect}, file {foff:#x}）{cur.hex()} -> {new.hex()}' + ('  [dry]' if dry else ''))
    if dry:
        return 0
    buf[foff:foff + 4] = new
    open(path, 'wb').write(buf)
    return 0

def do_verify(path, va, expect):
    secs, _ = secs_of(path)
    foff, sect = va_to_foff(secs, va)
    cur = open(path, 'rb').read()[foff:foff + 4]
    ok = cur == expect
    print(f'0x{va:x}（{sect}）{cur.hex()} 期望 {expect.hex()} -> {"OK" if ok else "不匹配"}')
    return 0 if ok else 1

def main(a):
    if len(a) < 3:
        print(__doc__); return 2
    mode, path = a[1], a[2]
    if mode == 'strings':
        return do_strings(path, a[3])
    if mode == 'hex':
        n = int(a[a.index('--n') + 1]) if '--n' in a else 32
        return do_hex(path, int(a[3], 0), n)
    arch = a[a.index('--arch') + 1] if '--arch' in a else None
    if mode == 'patch':
        return do_patch(path, int(a[3], 0), bytes.fromhex(a[4]), bytes.fromhex(a[5]), arch, '--dry' in a)
    if mode == 'verify':
        return do_verify(path, int(a[3], 0), bytes.fromhex(a[4]))
    print(__doc__); return 2

if __name__ == '__main__':
    sys.exit(main(sys.argv))
