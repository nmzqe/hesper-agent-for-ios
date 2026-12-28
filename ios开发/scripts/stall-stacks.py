#!/usr/bin/env python3
"""第 325 条（2026-12-12）：看开发版卡顿记录抓到的主线程调用栈。

手机上：设置 → 诊断开关 → 卡顿记录 打开以后，卡够 100ms 的那几次会把卡住期间抓到的栈写进
App 的 Documents/Diagnostics/Stalls/stacks.jsonl（每行一笔：at、ms、after、frames、samples）。
拉回电脑后：

    python3 ios开发/scripts/stall-stacks.py stacks.jsonl [--last 20] [--symbols <DeviceSupport 里那个版本的 Symbols 目录>]

每一笔列出：什么时候、卡多久、卡之前在做什么、抓了几次，
最常停在的叶子函数（卡在哪）、栈里出现最多的我们自己的函数（谁叫的）。
Swift 名字用 swift-demangle 翻成能读的；给了 --symbols 时，系统库的帧按"库内偏移"用那个系统版本的符号重新翻
（手机上只查得到系统库公开的名字，内部函数会被记成它前面最近的公开名字）。
只读输入文件，不写任何东西。
"""
import argparse
import collections
import json
import subprocess
import sys
from pathlib import Path

APP_IMAGES = {'Wenxia', 'Wenxia.debug.dylib'}


def demangle(names):
    names = sorted(set(n for n in names if n))
    if not names:
        return {}
    out = subprocess.run(['xcrun', 'swift-demangle', '--simplified', '--compact'], input='\n'.join(names),
                         capture_output=True, text=True).stdout.splitlines()
    return dict(zip(names, out)) if len(out) == len(names) else {n: n for n in names}


def resymbolize(frames, symbols_dir):
    """系统库的帧：按库名在 Symbols 目录下找同名文件，用 atos 按库内偏移重新翻。"""
    by_image = collections.defaultdict(list)
    for i, (image, offset, _) in enumerate(frames):
        if image not in APP_IMAGES and image != '?' and offset is not None:
            by_image[image].append(i)
    index = {}
    for path in Path(symbols_dir).rglob('*'):
        if path.is_file() and path.name in by_image and path.name not in index:
            index[path.name] = path
    base = 0x100000000
    for image, positions in by_image.items():
        path = index.get(image)
        if not path:
            continue
        addresses = [hex(base + frames[i][1]) for i in positions]
        out = subprocess.run(['atos', '-o', str(path), '-l', hex(base), *addresses],
                             capture_output=True, text=True).stdout.splitlines()
        if len(out) != len(positions):
            continue
        for i, line in zip(positions, out):
            name = line.split(' (in ')[0].strip()
            if name and not name.startswith('0x'):
                frames[i] = (frames[i][0], frames[i][1], name)


def parse_frame(text):
    parts = text.split(' ', 2)
    image = parts[0]
    offset = int(parts[1], 16) if len(parts) > 1 and parts[1].startswith('0x') else None
    symbol = parts[2] if len(parts) > 2 else ''
    return image, offset, symbol


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('file')
    parser.add_argument('--last', type=int, default=20)
    parser.add_argument('--symbols')
    parser.add_argument('--top', type=int, default=6)
    args = parser.parse_args()

    records = []
    for line in Path(args.file).read_text(encoding='utf-8').splitlines():
        try:
            records.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    records = records[-args.last:]
    if not records:
        print('没有记录')
        return

    for record in records:
        frames = [parse_frame(t) for t in record['frames']]
        if args.symbols:
            resymbolize(frames, args.symbols)
        record['_frames'] = frames
    names = demangle(f[2] for r in records for f in r['_frames'])

    def label(frame):
        image, offset, symbol = frame
        name = names.get(symbol, symbol) or (hex(offset) if offset is not None else '?')
        return f'{name}  [{image}]'

    for record in records:
        frames, samples = record['_frames'], record['samples']
        print(f"\n{record['at']}  卡 {record['ms']}ms  之前：{record.get('after') or '-'}  抓了 {len(samples)} 次")
        leaves = collections.Counter(s[0] for s in samples if s)
        print('  停在（叶子）：')
        for index, count in leaves.most_common(args.top):
            print(f'    {count:3d}  {label(frames[index])}')
        ours = collections.Counter()
        for sample in samples:
            ours.update(set(i for i in sample if frames[i][0] in APP_IMAGES))
        if ours:
            print('  我们的代码（出现在几次里）：')
            for index, count in ours.most_common(args.top):
                print(f'    {count:3d}  {label(frames[index])}')
        # 每次最深的那个我们自己的函数：谁直接把活交给了系统。
        deepest = collections.Counter(next((i for i in s if frames[i][0] in APP_IMAGES), None) for s in samples)
        deepest.pop(None, None)
        if deepest:
            print('  最靠近叶子的我们的函数：')
            for index, count in deepest.most_common(3):
                print(f'    {count:3d}  {label(frames[index])}')


if __name__ == '__main__':
    sys.exit(main())
