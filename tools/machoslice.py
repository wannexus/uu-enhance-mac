#!/usr/bin/env python3
"""最小的 Mach-O 切片工具：列段 / 抠段内字符串 / 找 RVA。

用途：Mac 版客户端被 strip 掉了符号，函数定位只能靠段内容与字符串交叉引用，
所以先把「按段读内容」这件事做成可复用的命令行工具。

  machoslice.py sections  <macho> [arch]
  machoslice.py strings   <macho> <sectname> [--grep RE]
  machoslice.py hex       <macho> <sectname> [--limit N]
  machoslice.py rva2off   <macho> <rva> [arch]
"""
import struct, sys, re

MH_MAGIC_64 = 0xfeedfacf
LC_SEGMENT_64 = 0x19
CPU_TYPE_X86_64 = 0x01000007
CPU_TYPE_ARM64 = 0x0100000c

def read_fat(path):
    data = open(path, 'rb').read()
    magic = struct.unpack('>I', data[:4])[0]
    slices = []
    if magic in (0xcafebabe, 0xcafebabf):
        n = struct.unpack('>I', data[4:8])[0]
        off = 8
        for _ in range(n):
            cpu, sub, o, sz, align = struct.unpack('>iiIII', data[off:off+20])
            slices.append((cpu, o, sz))
            off += 20
        return data, slices
    return data, [(None, 0, len(data))]

def pick(slices, arch=None):
    if len(slices) == 1 and slices[0][0] is None:
        return slices[0]            # 瘦二进制，直接就是它
    want = {'x86_64': CPU_TYPE_X86_64, 'arm64': CPU_TYPE_ARM64}.get(arch)
    cand = [s for s in slices if want is None or s[0] == want]
    if not cand:
        raise SystemExit(f'没有架构 {arch}')
    # 默认优先 arm64（本机架构）
    cand.sort(key=lambda s: 0 if s[0] == CPU_TYPE_ARM64 else 1)
    return cand[0]

def sections(path, arch=None):
    data, slices = read_fat(path)
    cpu, base, size = pick(slices, arch)
    hdr = base
    magic, cputype, cpusub, ft, ncmds, sizeofcmds, flags, rsv = struct.unpack(
        '<IiiIIIII', data[hdr:hdr+32])
    assert magic == MH_MAGIC_64, hex(magic)
    off = hdr + 32
    out = []
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack('<II', data[off:off+8])
        if cmd == LC_SEGMENT_64:
            segname = data[off+8:off+24].rstrip(b'\0').decode()
            vmaddr, vmsize, fileoff, filesize = struct.unpack('<QQQQ', data[off+24:off+56])
            nsects = struct.unpack('<I', data[off+64:off+68])[0]
            s = off + 72
            for _ in range(nsects):
                sect = data[s:s+16].rstrip(b'\0').decode()
                seg = data[s+16:s+32].rstrip(b'\0').decode()
                addr, sz = struct.unpack('<QQ', data[s+32:s+48])
                foff = base + struct.unpack('<I', data[s+48:s+52])[0]
                out.append(dict(seg=seg, sect=sect, addr=addr, size=sz, foff=foff,
                                fsize=filesize, vmaddr=vmaddr, base=base))
                s += 80
        off += cmdsize
    return data, out

def find(secs, name):
    for s in secs:
        if s['sect'] == name:
            return s
    raise SystemExit(f'没有段 {name}')

def main(argv):
    if len(argv) < 3:
        print(__doc__); return 2
    mode, path = argv[1], argv[2]
    if mode == 'sections':
        _, secs = sections(path, argv[3] if len(argv) > 3 else None)
        for s in secs:
            print(f"{s['seg']:>16},{s['sect']:<22} addr=0x{s['addr']:x} size=0x{s['size']:x} foff=0x{s['foff']:x}")
    elif mode in ('strings', 'hex'):
        _, secs = sections(path)
        s = find(secs, argv[3])
        blob = secs and open(path, 'rb').read()[s['foff']:s['foff']+s['size']]
        if mode == 'hex':
            n = 256
            if '--limit' in argv:
                n = int(argv[argv.index('--limit')+1]) * 16
            for i in range(0, min(len(blob), n), 16):
                chunk = blob[i:i+16]
                print(f"0x{s['addr']+i:08x}  {chunk.hex(' '):<47}  " +
                      ''.join(chr(c) if 32 <= c < 127 else '.' for c in chunk))
            return 0
        pat = None
        if '--grep' in argv:
            pat = re.compile(argv[argv.index('--grep')+1])
        for part in blob.split(b'\0'):
            if not part:
                continue
            try:
                t = part.decode('utf-8')
            except UnicodeDecodeError:
                continue
            if pat is None or pat.search(t):
                print(t)
    elif mode == 'rva2off':
        rva = int(argv[3], 0)
        data, secs = sections(path, argv[4] if len(argv) > 4 else None)
        for s in secs:
            if s['addr'] <= rva < s['addr'] + s['size']:
                print(f"file offset 0x{s['foff'] + (rva - s['addr']):x}  (段 {s['seg']},{s['sect']})")
                return 0
        print('不在任何段内'); return 1
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv))
