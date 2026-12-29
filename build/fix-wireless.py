#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
在构建阶段直接改写 OpenWrt 的 /etc/config/wireless，让镜像“开机即最终状态”。
不再依赖 /etc/uci-defaults 的首启脚本（历史问题：首启脚本未执行或被覆盖）。

用法: fix-wireless.py <wireless 文件>
退出码 0 = 成功，并把改写后的整份文件打印到 stdout（会进构建报告）。
"""
import sys

# 射频层（wifi-device）：实测唯一稳定组合
DEV = [
    ('band', '5g'),
    ('channel', '36'),
    ('htmode', 'VHT20'),
    ('txpower', '18'),
    ('country', 'CN'),
    ('noscan', '1'),
    ('disabled', '0'),
]

# AP 接口层（wifi-iface, mode ap）
IFC = [
    ('disassoc_low_ack', '0'),
    ('skip_inactivity_poll', '1'),
    ('uapsd', '0'),
    ('dtim_period', '2'),
    ('ieee80211w', '0'),
    ('wpa_group_rekey', '86400'),
    ('ap_max_inactivity', '3600'),
    ('wmm', '1'),
    ('disabled', '0'),
]

SSID = 'A95X-WiFi'
KEY = 'a95x12345'


def parse(text):
    """切成 [(header, [line...]), ...]，header 为 config 行"""
    blocks, cur = [], None
    for line in text.split('\n'):
        if line.lstrip().startswith('config '):
            cur = [line, []]
            blocks.append(cur)
        elif cur is None:
            blocks.append([None, [line]])
        else:
            cur[1].append(line)
    return blocks


def set_opts(lines, pairs):
    """在块内就地设置 option，返回新行列表；missing 的追加到末尾"""
    todo = dict(pairs)
    out = []
    for line in lines:
        s = line.strip()
        if s.startswith('option '):
            parts = s.split(None, 2)
            if len(parts) >= 2 and parts[1] in todo:
                k = parts[1]
                out.append("\toption %s '%s'" % (k, todo.pop(k)))
                continue
        out.append(line)
    # 追加缺失项（插在块尾空行之前）
    tail = []
    while out and out[-1].strip() == '':
        tail.append(out.pop())
    for k, v in todo.items():
        out.append("\toption %s '%s'" % (k, v))
    return out + tail


def ensure_crypto(lines):
    """若加密为空/none，补成 psk2+ccmp + 默认密码，避免出厂是开放网络"""
    enc = None
    for line in lines:
        s = line.strip().replace('"', "'")
        if s.startswith('option encryption'):
            enc = s.split(None, 2)[-1].strip("'")
    if enc in (None, '', 'none'):
        out, has_key = [], False
        for line in lines:
            s = line.strip()
            if s.startswith('option encryption'):
                out.append("\toption encryption 'psk2+ccmp'")
            elif s.startswith('option key'):
                out.append("\toption key '%s'" % KEY)
                has_key = True
            else:
                out.append(line)
        if not has_key:
            tail = []
            while out and out[-1].strip() == '':
                tail.append(out.pop())
            out.append("\toption key '%s'" % KEY)
            out += tail
        return out
    return lines


def is_ap_iface(header, lines):
    if header is None or 'wifi-iface' not in header:
        return False
    for line in lines:
        s = line.strip().replace('"', "'")
        if s.startswith('option mode') and "'ap'" in s:
            return True
    return False


def main(path):
    text = open(path, encoding='utf-8', errors='replace').read()
    blocks = parse(text)

    dev_done = ap_done = False
    for blk in blocks:
        header, lines = blk
        if header is None:
            continue
        if not dev_done and 'wifi-device' in header:
            blk[1] = set_opts(lines, DEV)
            dev_done = True
        elif not ap_done and is_ap_iface(header, lines):
            blk[1] = ensure_crypto(set_opts(lines, IFC))
            ap_done = True

    if not dev_done:
        raise SystemExit('没有找到 config wifi-device 段')

    if not ap_done:
        # 设备名取第一个 wifi-device 的名字
        name = 'radio0'
        for header, _ in blocks:
            if header and 'wifi-device' in header:
                toks = header.replace("'", ' ').replace('"', ' ').split()
                if len(toks) >= 3:
                    name = toks[2]
                break
        new = [
            "config wifi-iface '%s'" % 'a95xap',
            "\toption device '%s'" % name,
            "\toption network 'lan'",
            "\toption mode 'ap'",
            "\toption ssid '%s'" % SSID,
            "\toption encryption 'psk2+ccmp'",
            "\toption key '%s'" % KEY,
        ]
        for k, v in IFC:
            new.append("\toption %s '%s'" % (k, v))
        blocks.append([new[0], new[1:] + ['']])

    out = '\n'.join((b[0] + '\n' if b[0] else '') + '\n'.join(b[1]) if b[0]
                    else '\n'.join(b[1]) for b in blocks)
    if not out.endswith('\n'):
        out += '\n'
    # 收尾：连续空行压成一个
    while '\n\n\n' in out:
        out = out.replace('\n\n\n', '\n\n')

    open(path, 'w', encoding='utf-8').write(out)
    sys.stdout.write(out)
    return 0


if __name__ == '__main__':
    if len(sys.argv) < 2:
        print('用法: fix-wireless.py <wireless 文件>')
        raise SystemExit(2)
    sys.exit(main(sys.argv[1]))
