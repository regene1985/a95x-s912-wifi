#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""校验 dtb 里 SDIO 控制器是否已适配：打印 status / bus-width / max-frequency / 是否有 wifi@1 子节点。"""
import struct
import sys

NODE = '/soc/apb@d0000000/mmc@70000'


def main(fn):
    d = open(fn, 'rb').read()
    magic, tot, soff, stro, strs, mo, v, lc, bc, ss = struct.unpack('>10I', d[:40])
    if magic != 0xD00DFEED:
        raise SystemExit('magic 不是 d00dfeed')

    i, path, td = soff, [], None
    props = {}
    kids = []
    while True:
        t = struct.unpack('>I', d[i:i + 4])[0]
        i += 4
        if t == 1:
            j = d.index(b'\0', i)
            path.append(d[i:j].decode('ascii', 'replace'))
            i = (j + 4) & ~3
            cur = '/' + '/'.join([x for x in path if x])
            if cur == NODE:
                td = len(path)
            elif td is not None and len(path) == td + 1:
                kids.append(path[-1])
        elif t == 3:
            ln, noff = struct.unpack('>II', d[i:i + 8])
            i += 8
            if td is not None and len(path) == td:
                j = d.index(b'\0', stro + noff)
                props[d[stro + noff:j].decode('ascii', 'replace')] = d[i:i + ln]
            i = (i + ln + 3) & ~3
        elif t == 2:
            if td is not None and len(path) == td:
                td = None
            path.pop()
        elif t == 9:
            break

    if not props:
        raise SystemExit('没找到 %s' % NODE)

    status = props.get('status', b'disabled\0').rstrip(b'\0').decode()
    bw = struct.unpack('>I', props['bus-width'])[0] if 'bus-width' in props else 0
    mx = struct.unpack('>I', props['max-frequency'])[0] if 'max-frequency' in props else 0
    print('status=%s bus-width=%d max-frequency=%dHz 子节点=%s'
          % (status, bw, mx, ','.join(kids) if kids else '无'))
    if status != 'okay' or bw != 4 or mx == 0:
        raise SystemExit('SDIO 未适配（status/bus-width/max-frequency 不符合）')


if __name__ == '__main__':
    main(sys.argv[1])
