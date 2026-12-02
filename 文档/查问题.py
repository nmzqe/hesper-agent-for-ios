#!/usr/bin/env python3
"""查问题清单：只读决策目录那张表，要细节时只抠出那一条的正文，不整份读问题清单（2026-11-14，省 token）。

用法：
  python3 查问题.py 183              这一条：日期、状态、事情、在哪份（可以写几个：183,184）
  python3 查问题.py 183 --详情        再把正文里这一条那一段原样打出来
  python3 查问题.py --没解决          某个状态的全部（--已解决 --没解决 --放着 --不做 --想法）
  python3 查问题.py 浏览器            事情、用户原话里带这个词的（可以和状态一起用：浏览器 --没解决）
  python3 查问题.py --统计            各状态几条
  python3 查问题.py --设 183 已解决   改这一条的状态（只改表里那一格）
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
TABLE = ROOT / '决策目录.md'
STATES = ['已解决', '没解决', '放着', '不做', '想法']


def rows():
    """表里的每一行：(行号, [条, 日期, 事情, 状态, 原话, 在哪份])。"""
    lines = TABLE.read_text(encoding='utf-8').split('\n')
    for i, line in enumerate(lines):
        if re.match(r'^\| \d+ \|', line):
            yield i, [c.strip() for c in line.strip().strip('|').split('|')]


def file_of(cell):
    m = re.search(r'\]\(([^)#]+)', cell)
    name = m.group(1) if m else cell
    return ROOT / name if name.endswith('.md') else None


def show(cells, width=90):
    n, date, what, state, _said, where = cells
    f = file_of(where)
    what = what if len(what) <= width else what[:width] + '…'
    print(f'{n} | {date} | {state} | {what} | {f.name if f else where}')


def detail(n, where):
    """正文里第 n 条那一段：从"n. "那行到下一条 / 下一个标题 / 引用段之前。"""
    f = file_of(where)
    if not f or not f.exists():
        print(f'  （找不到文件 {where}）')
        return
    lines = f.read_text(encoding='utf-8').split('\n')
    starts = [i for i, x in enumerate(lines) if re.match(rf'^{n}\. ', x)]
    if not starts:
        print(f'  （{f.name} 里没找到第 {n} 条）')
        return
    for s in starts:
        e = s + 1
        while e < len(lines) and not re.match(r'^(\d+\. |#{1,4} |---|> |\*\*附)', lines[e]):
            e += 1
        print(f'---- {f.name} 第 {s + 1} 行起 ----')
        print('\n'.join(lines[s:e]).rstrip())


def set_state(n, state):
    if state not in STATES:
        sys.exit(f'状态只能是：{" / ".join(STATES)}')
    lines = TABLE.read_text(encoding='utf-8').split('\n')
    changed = 0
    for i, cells in rows():
        if cells[0] == n:
            cells[3] = state
            lines[i] = '| ' + ' | '.join(cells) + ' |'
            changed += 1
    if not changed:
        sys.exit(f'表里没有第 {n} 条')
    TABLE.write_text('\n'.join(lines), encoding='utf-8')
    print(f'第 {n} 条 → {state}（{changed} 行）')


def main(args):
    if not args or args[0] in ('-h', '--help'):
        print(__doc__)
        return
    if args[0] == '--设':
        if len(args) != 3:
            sys.exit('用法：python3 查问题.py --设 183 已解决')
        set_state(args[1], args[2])
        return
    all_rows = [cells for _, cells in rows()]
    if args == ['--统计']:
        for s in STATES:
            print(f'{s} {sum(c[3] == s for c in all_rows)}')
        other = [c[0] for c in all_rows if c[3] not in STATES]
        if other:
            print(f'状态不对的：{", ".join(other)}')
        return
    want_detail = '--详情' in args
    states = [a[2:] for a in args if a.startswith('--') and a[2:] in STATES]
    words = [a for a in args if not a.startswith('--')]
    numbers = [x for w in words for x in w.split(',') if x.isdigit()]
    keywords = [w for w in words if not all(x.isdigit() for x in w.split(','))]
    picked = all_rows
    if numbers:
        picked = [c for c in picked if c[0] in numbers]
    if keywords:
        picked = [c for c in picked if all(k in c[2] + c[4] for k in keywords)]
    if states:
        picked = [c for c in picked if c[3] in states]
    if not picked:
        print('没有')
        return
    for cells in picked:
        show(cells)
        if want_detail:
            detail(cells[0], cells[5])
    if len(picked) > 1:
        print(f'共 {len(picked)} 条')


if __name__ == '__main__':
    main(sys.argv[1:])
