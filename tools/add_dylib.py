#!/usr/bin/env python3
"""把一条 LC_LOAD_DYLIB 塞进 Mach-O（fat 时两个切片都塞）。

原理：Mach-O 头后面、第一个段/节数据之前通常留着一大段空洞（linker 的
headerpad）。只要空洞够放一条 24 + 路径长度的 load command，就可以原地写入，
不用搬动任何段数据，因此对已签名的 app 二进制作业很安全（改完重签即可）。

  add_dylib.py <macho> <dylib 路径> [--remove]
"""
import struct, sys

LC_LOAD_DYLIB = 0xc
LC_SEGMENT_64 = 0x19
MH_MAGIC_64 = 0xfeedfacf
FAT_MAGIC = 0xcafebabe
FAT_MAGIC_64 = 0xcafebabf


def align8(n):
    return (n + 7) & ~7


def patch_thin(buf, base, dylib_path, remove):
    magic = struct.unpack_from('<I', buf, base)[0]
    if magic != MH_MAGIC_64:
        return False, f'不是 64 位 Mach-O (magic={magic:#x})'
    ncmds, sizeofcmds = struct.unpack_from('<II', buf, base + 16)

    # 先扫一遍：找到 __TEXT 段里第一段数据的起始文件偏移，算 headerpad
    off = base + 32
    first_data = None
    existing = None
    header_start = base + 32
    for i in range(ncmds):
        cmd, cmdsize = struct.unpack_from('<II', buf, off)
        if cmd == LC_LOAD_DYLIB:
            name_off = struct.unpack_from('<I', buf, off + 8)[0]
            name = buf[off + name_off: buf.index(b'\0', off + name_off)].decode('utf-8', 'replace')
            if name.endswith('libuuenhance.dylib'):
                existing = (off, cmdsize, name)
        elif cmd == LC_SEGMENT_64:
            segname = buf[off + 8: off + 24].rstrip(b'\0').decode()
            fileoff = struct.unpack_from('<Q', buf, off + 40)[0]
            nsects = struct.unpack_from('<I', buf, off + 64)[0]
            if segname == '__TEXT':
                first_data = fileoff
                # 段首 fileoff 一般是 0，真正能用的空洞只到第一个节的 offset 为止
                for k in range(nsects):
                    sec = off + 72 + k * 80
                    sec_off = struct.unpack_from('<I', buf, sec + 48)[0]
                    if sec_off and (first_data == 0 or sec_off < first_data):
                        first_data = sec_off
        off += cmdsize
    if first_data is None:
        return False, '找不到 __TEXT 段'
    pad_end = base + first_data
    pad_start = header_start + sizeofcmds
    space = pad_end - pad_start

    if remove:
        if not existing:
            return False, '没有找到我们自己的 dylib 加载项'
        e_off, e_size, e_name = existing
        # 把后面的 load command 前移，抹掉这一条
        tail = buf[e_off + e_size: header_start + sizeofcmds]
        buf[e_off: e_off + len(tail)] = tail
        # 清零尾部残留
        for i in range(e_off + len(tail), header_start + sizeofcmds):
            buf[i] = 0
        struct.pack_into('<I', buf, base + 20, sizeofcmds - e_size)
        return True, f'已移除 {e_name}'

    name = dylib_path.encode()
    cmdsize = align8(24 + len(name) + 1)
    if cmdsize > space:
        return False, f'headerpad 不够（需要 {cmdsize} 字节，只剩 {space}）'
    p = pad_start
    struct.pack_into('<IIIIII', buf, p, LC_LOAD_DYLIB, cmdsize, 24, 0, 0, 0)
    buf[p + 24: p + 24 + len(name)] = name
    buf[p + 24 + len(name)] = 0
    for i in range(p + 24 + len(name) + 1, p + cmdsize):
        buf[i] = 0
    struct.pack_into('<I', buf, base + 16, ncmds + 1)
    struct.pack_into('<I', buf, base + 20, sizeofcmds + cmdsize)
    return True, f'已插入 {dylib_path}（{cmdsize} 字节，headerpad 原余 {space}）'


def main(argv):
    macho, dylib = argv[1], (argv[2] if len(argv) > 2 else '@rpath/libuuenhance.dylib')
    remove = '--remove' in argv
    buf = bytearray(open(macho, 'rb').read())
    magic = struct.unpack_from('>I', buf, 0)[0]
    slices = []
    if magic in (FAT_MAGIC, FAT_MAGIC_64):
        n = struct.unpack_from('>I', buf, 4)[0]
        for i in range(n):
            cpu, sub, off, size, al = struct.unpack_from('>iiIII', buf, 8 + i * 20)
            slices.append((cpu, off))
        print(f'fat：{len(slices)} 个切片')
    else:
        slices = [(None, 0)]
    ok_all = True
    for cpu, off in slices:
        arch = {0x01000007: 'x86_64', 0x0100000c: 'arm64'}.get(cpu, '?')
        ok, msg = patch_thin(buf, off, dylib, remove)
        print(f'  [{arch}] {msg}')
        ok_all &= ok
    if ok_all:
        open(macho, 'wb').write(buf)
    return 0 if ok_all else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
