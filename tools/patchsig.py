#!/usr/bin/env python3
"""把「响应签名校验」的调用点改成直接返回 true（离线改 Mach-O，配合重签）。

定位方式：llvm-objdump 反汇编里 `bl/call ... ; symbol stub for: _SecKeyVerifySignature`，
拿到调用点 VA，再用段表换算文件偏移，原地把调用改成常量返回。

  patchsig.py show  <macho> [arch]
  patchsig.py patch <macho> [arch]
"""
import re, struct, subprocess, sys, shutil

OD = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/llvm-objdump"
SYM = "_SecKeyVerifySignature"
sys.path.insert(0, __file__.rsplit("/", 2)[0] + "/tools")
import machoslice as ms


def call_sites(path, arch):
    out = subprocess.run([OD, "-d", "--arch=" + arch, "--symbolize-operands", path],
                         capture_output=True, text=True).stdout
    sites = []
    for line in out.splitlines():
        if "symbol stub for: " + SYM not in line:
            continue
        m = re.match(r"\s*([0-9a-f]+):\s+((?:[0-9a-f]{2}\s)+)(bl|b|call|callq)\b", line)
        if m:
            sites.append((int(m.group(1), 16), len(m.group(2).split())))
    return sites


def patch(path, arch):
    sites = call_sites(path, arch)
    if not sites:
        print(f"  {arch}: 没找到调用点"); return 0
    data, secs = ms.sections(path, arch)
    text = ms.find(secs, "__text")
    buf = bytearray(data)
    n = 0
    for va, size in sites:
        if not (text["addr"] <= va < text["addr"] + text["size"]):
            continue
        off = text["foff"] + (va - text["addr"])
        if arch == "arm64":
            new = struct.pack("<I", 0x52800020)      # mov w0, #1
        else:
            new = b"\xb8\x01\x00\x00\x00"            # mov eax, 1
        old = bytes(buf[off:off + len(new)])
        buf[off:off + len(new)] = new
        print(f"  {arch}: {va:#x} {old.hex()} -> {new.hex()}")
        n += 1
    open(path, "wb").write(buf)
    return n


def main(argv):
    if len(argv) < 3:
        print(__doc__); return 2
    mode, path = argv[1], argv[2]
    arch = argv[3] if len(argv) > 3 else None
    data, slices = ms.read_fat(path)
    archs = ([arch] if arch else
             [a for a, _ in (("arm64", 0), ("x86_64", 0))])
    total = 0
    for a in archs:
        sites = call_sites(path, a)
        print(f"{a}: {len(sites)} 处调用 " + ", ".join(hex(s[0]) for s in sites))
        if mode == "patch":
            total += patch(path, a)
    if mode == "patch":
        print(f"共打 {total} 处补丁")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
