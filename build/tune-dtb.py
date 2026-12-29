#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
在不改动设备树结构的前提下，就地修改 SDIO 控制器的 max-frequency。
用法: tune-dtb.py <dtb 文件> <频率MHz> [节点路径]
只改 4 个字节（大端 u32），不做 dts 反编译再编译，避免 phandle 重排风险。
"""
import struct
import sys

DEFAULT_NODE = '/soc/apb@d0000000/mmc@70000'


def patch(dtb_path, mhz, node=DEFAULT_NODE, prop='max-frequency'):
    data = bytearray(open(dtb_path, 'rb').read())
    (magic, totalsize, off_struct, off_strings,
     size_strings, off_memrsv, version, last_comp,
     boot_cpu, size_struct) = struct.unpack('>10I', data[:40])

    if magic != 0xD00DFEED:
        raise SystemExit('不是有效的 dtb（magic=%08x）' % magic)

    i = off_struct
    end = off_struct + size_struct
    path = []
    target_depth = None
    while i < end:
        tok = struct.unpack('>I', data[i:i + 4])[0]
        i += 4
        if tok == 1:  # FDT_BEGIN_NODE
            j = data.index(b'\0', i)
            path.append(data[i:j].decode('ascii', 'replace'))
            i = (j + 4) & ~3
            cur = '/' + '/'.join([x for x in path if x])
            if cur.rstrip('/') == node.rstrip('/'):
                target_depth = len(path)
        elif tok == 3:  # FDT_PROP
            ln, noff = struct.unpack('>II', data[i:i + 8])
            i += 8
            if target_depth is not None and len(path) == target_depth:
                j = data.index(b'\0', off_strings + noff)
                pname = data[off_strings + noff:j].decode('ascii', 'replace')
                if pname == prop:
                    if ln != 4:
                        raise SystemExit('%s 长度异常: %d' % (prop, ln))
                    old = struct.unpack('>I', data[i:i + 4])[0]
                    new = int(mhz) * 1000000
                    data[i:i + 4] = struct.pack('>I', new)
                    open(dtb_path, 'wb').write(bytes(data))
                    print('%s: %s %d Hz -> %d Hz（已就地写入 %s）'
                          % (node, prop, old, new, dtb_path))
                    return 0
            i = (i + ln + 3) & ~3
        elif tok == 2:  # FDT_END_NODE
            if target_depth is not None and len(path) == target_depth:
                target_depth = None
            path.pop()
        elif tok == 9:  # FDT_END
            break

    raise SystemExit('未找到 %s 的 %s 属性：这个 dtb 可能不是已适配版本' % (node, prop))


if __name__ == '__main__':
    if len(sys.argv) < 3:
        print('用法: tune-dtb.py <dtb> <MHz> [节点]')
        raise SystemExit(2)
    args = sys.argv[3:4]
    sys.exit(patch(sys.argv[1], sys.argv[2], *args))
