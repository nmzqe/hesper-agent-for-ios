#!/usr/bin/env python3
"""本机 SSE 压测服务（2026-10-05 用户提议："搞个本地服务，每次模拟器测试走本机端口请求，
固定给出 10 万字的 SSE 思考和 SSE 正文，来个猛的测试一下"）。

- 只听 127.0.0.1（模拟器里的 127.0.0.1 就是这台 Mac），不对外；
- 照 OpenAI 兼容的 chat/completions 流式格式回：先 `reasoning_content` 思考，再 `content` 正文，最后 [DONE]；
- 内容是固定种子生成的合成文本（思考大多英文和数字、夹中文，形状照 10-04 真机那条；正文是混排的
  Markdown：标题、段落、列表、代码、表格、行内和块级公式、引用），不含任何用户对话；
- 节奏默认与长思考尺子一致：每 42ms 一口、每口 16～34 字（约每秒 600 字），可调；
- 启动时把完整的思考和正文写进 --out 目录（expected-reasoning.txt / expected-answer.txt），
  每次请求记一行 requests.jsonl，供脚本和 App 收到的结果逐字核对。

用法：python3 scripts/sse-stress-server.py --port 18765 --out <目录> [--reasoning 100000 --answer 100000] [--footnote]
--footnote（2026-10-08 第 24 条对照）：正文开头引用一条脚注、最后写脚注说明。出字时开头那段还不知道有说明，
结束时整篇解析把引用换成上标，第一块就对不上，App 一定走"整篇换掉"那条路，用来在新旧版本之间对照这条路。
App 侧：回归副本里 WENXIA_RULER_SERVER=http://127.0.0.1:18765/v1（见 tests/LongReasoningRuler.swift 的 server）。
"""
import argparse
import http.server
import json
import socketserver
import sys
import threading
import time
from pathlib import Path


class Generator:
    """确定性的伪随机（与尺子的同一种线性同余），同一种子每次生成同样的文本。"""

    def __init__(self, seed):
        self.state = seed & 0xFFFFFFFFFFFFFFFF

    def next(self):
        self.state = (self.state * 6364136223846793005 + 1442695040888963407) & 0xFFFFFFFFFFFFFFFF
        return self.state >> 33

    def pick(self, values):
        return values[self.next() % len(values)]

    def number(self, scale, digits=3):
        return f"{(self.next() % 100_000) / 100_000 * scale:.{digits}f}"


def synthetic_reasoning(characters, seed):
    g = Generator(seed)

    def sentence():
        k = g.next() % 13
        if k == 0: return f"Let z = {g.number(30, 1)} cm, so z + L/2 = {g.number(40)} and the root is {g.number(50)}."
        if k == 1: return f"Then B(z) is about {g.number(10)} mT against the center value {g.number(10)} mT."
        if k == 2: return f"Check: {g.number(10)} x 0.95 = {g.number(10)}, which is below {g.number(10)}."
        if k == 3: return f"Wait, X = {g.number(31, 1)} cm means z = {g.number(16, 1)} cm."
        if k == 4: return f"U+ = U0 + UB = {g.number(1)} + {g.number(10)} = {g.number(10)} mV."
        if k == 5: return f"Hmm, maybe I should recompute the ratio {g.number(1, 4)}."
        if k == 6: return f"So the end value is {g.number(5)} / {g.number(10)} = {g.number(100, 1)}%."
        if k == 7: return f"再核对一下第 {g.next() % 9 + 1} 组：平均值 {g.number(10)} mV。"
        if k == 8: return "OK."
        if k == 9: return f"Interpolate between {g.number(10)} and {g.number(10)} at step 0.5."
        if k == 10: return f"The sensitivity K_H = {g.number(20, 1)} mV/mT stays fixed."
        if k == 11: return f"Row {g.next() % 60}: {g.number(31, 1)} | {g.number(10)} | -{g.number(10)} | {g.number(10)}"
        return "That matches, moving on to the next point."

    parts, count = [], 0
    while count < characters:
        roll = g.next() % 100
        sentences = 1 if roll < 80 else 2 if roll < 95 else 4 + g.next() % 3 if roll < 99 else 12
        line = ' '.join(sentence() for _ in range(sentences)) + ('\n\n' if g.next() % 25 == 0 else '\n')
        parts.append(line)
        count += len(line)
    return ''.join(parts)


def synthetic_answer(characters, seed):
    g = Generator(seed)
    words = ['磁场', '霍尔电压', '灵敏度', '线圈', '中心点', '端面', '均匀区', '误差', '修正', '读数', '平均值', '斜率']
    english = ['sensor', 'offset', 'baseline', 'gradient', 'window', 'sample', 'fit', 'residual']

    def phrase():
        return f"{g.pick(words)}{g.pick(['约为', '取', '下降到', '保持在', '接近'])} {g.number(10)} {g.pick(['mT', 'mV', 'cm', '%'])}"

    def paragraph():
        bits = []
        for _ in range(2 + g.next() % 4):
            k = g.next() % 6
            if k == 0: bits.append(f"**{phrase()}**，")
            elif k == 1: bits.append(f"其中 `{g.pick(english)}_{g.next() % 99}` 是中间量，")
            elif k == 2: bits.append(f"由 $B = \\mu_0 n I \\cdot {g.number(1, 2)}$ 可得{phrase()}，")
            elif k == 3: bits.append(f"the {g.pick(english)} stays near {g.number(5)}, ")
            elif k == 4: bits.append(f"[参考第 {g.next() % 9 + 1} 组](https://example.invalid/{g.next() % 1000})，")
            else: bits.append(f"{phrase()}，")
        return ''.join(bits).rstrip('，, ') + '。\n\n'

    def bullet_list(ordered):
        rows = []
        for index in range(3 + g.next() % 4):
            marker = f"{index + 1}." if ordered else '-'
            rows.append(f"{marker} {phrase()}；{g.pick(english)} = {g.number(9)}")
            if g.next() % 5 == 0:
                rows.append(f"   - 细项：{phrase()}")
        return '\n'.join(rows) + '\n\n'

    def code_block():
        language = g.pick(['python', 'swift', 'javascript'])
        lines = []
        for index in range(5 + g.next() % 11):
            if language == 'python':
                lines.append(f"value_{index} = {g.number(10)} * scale  # {g.pick(words)}")
            elif language == 'swift':
                lines.append(f"let value{index}: Double = {g.number(10)} // {g.pick(english)}")
            else:
                lines.append(f"const v{index} = {g.number(10)}; // {g.pick(words)}")
        return f"```{language}\n" + '\n'.join(lines) + "\n```\n\n"

    def table():
        columns = 3 + g.next() % 3
        header = '| ' + ' | '.join(['X (cm)'] + [f"读数{c}" for c in range(1, columns)]) + ' |'
        divider = '| ' + ' | '.join(['---'] * columns) + ' |'
        rows = []
        for _ in range(4 + g.next() % 5):
            cells = [g.number(31, 1)]
            for _ in range(columns - 1):
                value = g.number(10)
                k = g.next() % 6
                cells.append(f"**{value}**" if k == 0 else f"−{value}" if k == 1 else value)
            rows.append('| ' + ' | '.join(cells) + ' |')
        return '\n'.join([header, divider] + rows) + '\n\n'

    def display_math():
        k = g.next() % 3
        n = g.next() % 900 + 100
        if k == 0:
            body = f"B(z) = \\frac{{\\mu_0 N I}}{{2L}} \\left( \\frac{{z + L/2}}{{\\sqrt{{R^2 + (z + L/2)^2}}}} - \\frac{{z - L/2}}{{\\sqrt{{R^2 + (z - L/2)^2}}}} \\right) + {n}"
        elif k == 1:
            body = f"\\sum_{{k=1}}^{{{n}}} \\frac{{(-1)^{{k}} x^{{2k+1}}}}{{(2k+1)!}}"
        else:
            body = f"K_H = \\frac{{U_H}}{{I_S B}} = \\frac{{{g.number(10)}}}{{{g.number(5)} \\times {g.number(10)}}}"
        return f"$$\n{body}\n$$\n\n"

    parts, count, section = [], 0, 0
    while count < characters:
        section += 1
        block = [f"## 第 {section} 节 {g.pick(words)}与{g.pick(words)}\n\n"]
        for _ in range(3 + g.next() % 4):
            k = g.next() % 10
            if k < 4: block.append(paragraph())
            elif k == 4: block.append(bullet_list(False))
            elif k == 5: block.append(bullet_list(True))
            elif k == 6: block.append(code_block())
            elif k == 7: block.append(table())
            elif k == 8: block.append(display_math())
            else: block.append(f"> {phrase()}，这是引用里的说明。\n\n")
        if g.next() % 4 == 0:
            block.append('---\n\n')
        text = ''.join(block)
        parts.append(text)
        count += len(text)
    return ''.join(parts).rstrip('\n') + '\n'


def synthetic_rich_answer(characters, seed, hazards=False):
    """2026-10-09 用户"10w字我建议更丰富一些"：更像真实回答的合成正文（开发自写，不含用户对话）。

    比 `synthetic_answer` 多：松散编号列表（项与项之间空一行，常带续段）、多层嵌套列表、任务列表、
    ")" 编号和从 3 开始的编号、"*"/"+" 圆点、两个只隔一个空行的同类列表、粗体小标题后直接接列表、
    软换行段落、长段落、各种语言的代码块（含 ~~~ 和四个反引号、代码里有像列表/标题/公式/表格的行）、
    对齐不同的表格（单元格里有 <br>、转义竖线、行内公式、表情）、$$ 和 \\[ 两种块公式、带列表和
    嵌套的引用、三种分隔线、表情（含肤色、家庭、国旗、键帽）、组合字符。
    hazards=True 再加几种已知会让出字时提前切开的写法（列表项里夹代码块或块公式、段落里紧贴的块公式、
    列表项里同一行的 $$...$$），用来单独观察这条路，平时不开。
    """
    g = Generator(seed)
    topics = ['缓存', '线程', '索引', '事务', '网络', '渲染', '解析', '调度', '内存', '日志', '测试', '部署',
              '磁场', '霍尔电压', '误差', '读数']
    verbs = ['约为', '下降到', '保持在', '接近', '提高到', '稳定在']
    units = ['ms', 'MB', '%', 'mT', 'mV', 'cm', 'QPS']
    english = ['latency', 'throughput', 'baseline', 'offset', 'window', 'sample', 'retry', 'timeout', 'buffer']
    emoji = ['✅', '⚠️', '🚀', '💡', '📌', '🔍', '👍🏽', '👨‍👩‍👧', '🇨🇳', '🧪', '❗', '1️⃣']
    names = ['configure', 'parse_block', 'flush', 'retry_once', 'measure', 'commit']
    inline_math = ['O(n \\log n)', 'x_i^2 + y_i^2', '\\frac{a}{b}', '\\sqrt{2}', 'e^{-t/\\tau}']
    cell_math = ['x^2', '\\alpha', '\\frac{1}{2}']

    def num(scale=10, digits=2):
        return g.number(scale, digits)

    def phrase():
        return f"{g.pick(topics)}{g.pick(verbs)} {num()} {g.pick(units)}"

    def inline():
        k = g.next() % 14
        if k == 0: return f"**{phrase()}**"
        if k == 1: return f"*{g.pick(topics)}的影响*"
        if k == 2: return f"`{g.pick(names)}()`"
        if k == 3: return f"[{g.pick(topics)}说明](https://example.invalid/docs/{g.next() % 1000}?ref=list#s{g.next() % 9})"
        if k == 4: return f"${g.pick(inline_math)}$"
        if k == 5: return "~~旧的做法~~"
        if k == 6: return g.pick(emoji)
        if k == 7: return f"p99 {g.pick(english)} 为 {num(100, 1)} ms"
        if k == 8: return f"“{g.pick(topics)}”与「{g.pick(topics)}」"
        if k == 9: return g.pick(['café', 'naïve', 'résumé', 'Ångström'])
        if k == 10: return "e\u0301te\u0301"  # 组合重音（两个码位一个字）
        if k == 11: return f"https://example.invalid/{g.pick(english)}/{g.next() % 10000}"
        if k == 12: return f"{g.pick(english).capitalize()} {g.pick(['stays near', 'drops to', 'rises to'])} {num(5)}"
        return phrase()

    def sentence():
        out = phrase() if g.next() % 3 == 0 else inline()
        for _ in range(g.next() % 3):
            out += g.pick(['，', '；', '，其中 ', '，并且 ', ', ']) + inline()
        return out + g.pick(['。', '。', '。', '！', '？'])

    def paragraph():
        return ''.join(sentence() for _ in range(1 + g.next() % 4)) + '\n\n'

    def soft_break_paragraph():
        return '\n'.join(''.join(sentence() for _ in range(1 + g.next() % 2)) for _ in range(2 + g.next() % 3)) + '\n\n'

    def long_paragraph():
        return ''.join(sentence() for _ in range(25 + g.next() % 30)) + '\n\n'

    def heading():
        level = g.pick([3, 3, 4])
        tail = f" {g.pick(emoji)}" if g.next() % 4 == 0 else ''
        return f"{'#' * level} {g.pick(topics)}与{g.pick(topics)}{tail}\n\n"

    def tight_bullets(marker='-'):
        rows = []
        for _ in range(2 + g.next() % 6):
            lead = f"**{g.pick(topics)}**：" if g.next() % 2 == 0 else ''
            rows.append(f"{marker} {lead}{sentence()}")
            if g.next() % 3 == 0:
                for _ in range(1 + g.next() % 3):
                    rows.append(f"  {g.pick(['-', '*'])} {sentence()}")
                    if g.next() % 4 == 0:
                        rows.append(f"    - {sentence()}")
        return '\n'.join(rows) + '\n\n'

    def tight_ordered(start=1, delimiter='.'):
        rows = []
        for index in range(2 + g.next() % 5):
            rows.append(f"{start + index}{delimiter} {sentence()}")
            if g.next() % 4 == 0:
                rows.append(f"   - 细项：{sentence()}")
        return '\n'.join(rows) + '\n\n'

    def loose_ordered():
        items = []
        for index in range(2 + g.next() % 5):
            item = f"{index + 1}. **{g.pick(topics)}**：{sentence()}"
            if g.next() % 3 == 0:
                item += f"\n\n   {sentence()}{sentence()}"
            if g.next() % 4 == 0:
                item += '\n' + '\n'.join(f"   - {sentence()}" for _ in range(1 + g.next() % 3))
            items.append(item)
        return '\n\n'.join(items) + '\n\n'

    def loose_bullets():
        return '\n\n'.join(f"- {sentence()}" for _ in range(2 + g.next() % 5)) + '\n\n'

    def task_list():
        return '\n'.join(f"- [{g.pick([' ', 'x'])}] {sentence()}" for _ in range(2 + g.next() % 5)) + '\n\n'

    def adjacent_lists():
        if g.next() % 2 == 0:
            return tight_ordered() + tight_ordered()
        return tight_bullets() + tight_bullets()

    def lead_then_list():
        return f"**{g.pick(['要点', '注意', '小结', '步骤'])}：**\n" + tight_bullets()

    def other_list():
        k = g.next() % 4
        if k == 0: return tight_ordered(start=3 + g.next() % 5)
        if k == 1: return tight_ordered(delimiter=')')
        return tight_bullets(g.pick(['*', '+']))

    def code_block():
        language = g.pick(['python', 'swift', 'javascript', 'bash', 'json', 'sql', ''])
        fence = g.pick(['```', '```', '```', '~~~', '````'])
        lines = []
        for index in range(4 + g.next() % 30):
            k = g.next() % 12
            if k == 0: lines.append('')
            elif k == 1: lines.append(f"# {g.pick(english)} {index}")
            elif k == 2: lines.append(f"1. not a list item {index}")
            elif k == 3: lines.append('- dash line')
            elif k == 4: lines.append('> quoted line')
            elif k == 5: lines.append('$$')
            elif k == 6: lines.append('---')
            elif k == 7: lines.append('| a | b |')
            elif k == 8 and fence == '````': lines.append('```')
            else: lines.append(f"value_{index} = {num()}  # {g.pick(topics)} {g.pick(emoji)}")
        return f"{fence}{language}\n" + '\n'.join(lines) + f"\n{fence}\n\n"

    def table():
        columns = 2 + g.next() % 5
        header = '| ' + ' | '.join(g.pick(topics) for _ in range(columns)) + ' |'
        divider = '| ' + ' | '.join(g.pick(['---', ':---', ':---:', '---:']) for _ in range(columns)) + ' |'
        rows = []
        for _ in range(2 + g.next() % 10):
            cells = []
            for _ in range(columns):
                k = g.next() % 9
                if k == 0: cells.append(f"**{num()}**")
                elif k == 1: cells.append(f"`{g.pick(names)}`")
                elif k == 2: cells.append(g.pick(emoji))
                elif k == 3: cells.append(f"{phrase()}<br>{g.pick(topics)}")
                elif k == 4: cells.append('a \\| b')
                elif k == 5: cells.append('$' + g.pick(cell_math) + '$')
                elif k == 6: cells.append('')
                elif k == 7: cells.append(f"−{num()}")
                else: cells.append(num(100, 1))
            rows.append('| ' + ' | '.join(cells) + ' |')
        return '\n'.join([header, divider] + rows) + '\n\n'

    def math_body():
        k = g.next() % 4
        if k == 0: return 'f(x) = x^2 + 2x + 1 = (x+1)^2'
        if k == 1: return f"\\sum_{{k=1}}^{{{g.next() % 900 + 100}}} \\frac{{1}}{{k^2}} \\approx {num(2, 4)}"
        if k == 2: return f"B = \\mu_0 n I = {num(10)} \\,\\text{{mT}}"
        return '\\int_0^1 x^2\\,dx = \\frac{1}{3}'

    def display_math():
        body = math_body()
        if g.next() % 3 == 0:
            return f"\\[\n{body}\n\\]\n\n"
        return f"$$\n{body}\n$$\n\n"

    def quote():
        lines = [f"> **{g.pick(['注意', '提示', '经验'])}**：{sentence()}"]
        lines += [f"> {sentence()}" for _ in range(g.next() % 3)]
        if g.next() % 3 == 0:
            lines.append('>')
            lines += [f"> - {sentence()}" for _ in range(2 + g.next() % 2)]
        if g.next() % 5 == 0:
            lines.append(f">> {sentence()}")
        return '\n'.join(lines) + '\n\n'

    def thematic_break():
        return g.pick(['---', '***', '___']) + '\n\n'

    # 下面几种只在 hazards=True 时出现。
    def steps_with_code():
        items = []
        for index in range(2 + g.next() % 3):
            item = f"{index + 1}. {sentence()}"
            if g.next() % 2 == 0:
                item += f"\n\n   ```bash\n   {g.pick(names)} --flag {g.next() % 9}\n   ```"
            items.append(item)
        return '\n\n'.join(items) + '\n\n'

    def bullets_with_math():
        return '\n'.join(f"- {sentence()}\n  $$\n  x_{index} = {num()}\n  $$" for index in range(2 + g.next() % 3)) + '\n\n'

    def paragraph_with_attached_math():
        return f"{sentence()}\n$$\n{math_body()}\n$$\n{sentence()}\n\n"

    def list_item_with_inline_display():
        return f"- 能量：$$E = mc^2$$\n- {sentence()}\n- {sentence()}\n\n"

    menu = [(paragraph, 22), (soft_break_paragraph, 5), (long_paragraph, 2), (heading, 6), (tight_bullets, 9),
            (loose_ordered, 8), (loose_bullets, 3), (tight_ordered, 5), (adjacent_lists, 4), (task_list, 3),
            (lead_then_list, 4), (other_list, 3), (code_block, 9), (table, 7), (display_math, 5), (quote, 5),
            (thematic_break, 2)]
    if hazards:
        menu += [(steps_with_code, 4), (bullets_with_math, 2), (paragraph_with_attached_math, 3),
                 (list_item_with_inline_display, 2)]
    total = sum(weight for _, weight in menu)

    def block():
        roll = g.next() % total
        for make, weight in menu:
            if roll < weight:
                return make()
            roll -= weight
        return paragraph()

    parts, count, section = [], 0, 0
    while count < characters:
        section += 1
        text = f"## 第 {section} 节 {g.pick(topics)}与{g.pick(topics)}\n\n" + ''.join(block() for _ in range(3 + g.next() % 6))
        parts.append(text)
        count += len(text)
    return ''.join(parts).rstrip('\n') + '\n'


def synthetic_short_paragraphs(characters, seed):
    """2026-10-09：全是一两句话的短段落（每段约 20～80 字，开发自写，不含用户对话）。每页放满 128 块才关上，
    用来看出字时切开的一处在结束核对合并后，后面每一页的分界会不会都跟着错开。"""
    g = Generator(seed)
    topics = ['缓存', '线程', '索引', '事务', '网络', '渲染', '解析', '调度', '内存', '日志', '测试', '部署']
    verbs = ['约为', '下降到', '保持在', '接近', '提高到', '稳定在']
    units = ['ms', 'MB', '%', 'QPS']
    tails = ['，先记下来。', '，和上一轮差不多。', '，还要再看一次。', '。']

    def sentence():
        return f"{g.pick(topics)}{g.pick(verbs)} {g.number(100, 1)} {g.pick(units)}{g.pick(tails)}"

    parts, count, index = [], 0, 0
    while count < characters:
        index += 1
        text = f"第 {index} 段：" + ''.join(sentence() for _ in range(1 + g.next() % 2)) + '\n\n'
        parts.append(text)
        count += len(text)
    return ''.join(parts).rstrip('\n') + '\n'


def packets(text, field, interval_ms, bursty_seed=None):
    if bursty_seed is None:
        sizes = [25, 19, 31, 22, 28, 16, 34, 25]
        index, step = 0, 0
        while index < len(text):
            end = min(len(text), index + sizes[step % len(sizes)])
            yield field, text[index:end], interval_ms
            index, step = end, step + 1
        return
    # 2026-10-09 --bursty：像真的服务商那样忽快忽慢（固定种子，每次一样）：每口 1～80 字，间隔在 0.25～1.75 倍之间抖；
    # 约 2.5% 的口前面停 0.4～2.5 秒，约 5% 的口后面连着 5～20 口不等待一起到。
    g = Generator(bursty_seed)
    index, burst = 0, 0
    while index < len(text):
        roll = g.next() % 100
        size = 1 + g.next() % 8 if roll < 40 else 9 + g.next() % 22 if roll < 80 else 31 + g.next() % 50
        end = min(len(text), index + size)
        if burst > 0:
            burst, delay = burst - 1, 0
        else:
            k = g.next() % 1000
            if k < 25:
                delay = 400 + g.next() % 2100
            elif k < 75:
                burst, delay = 5 + g.next() % 16, interval_ms
            else:
                delay = interval_ms * (0.25 + (g.next() % 150) / 100)
        yield field, text[index:end], delay
        index = end


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--port', type=int, default=18765)
    parser.add_argument('--out', required=True)
    parser.add_argument('--reasoning', type=int, default=100_000)
    parser.add_argument('--answer', type=int, default=100_000)
    parser.add_argument('--footnote', action='store_true')
    parser.add_argument('--interval-ms', type=float, default=42)
    parser.add_argument('--rich', action='store_true', help='更丰富的正文（synthetic_rich_answer）')
    parser.add_argument('--rich-hazards', action='store_true', help='更丰富的正文，再加已知会提前切开的写法')
    parser.add_argument('--bursty', action='store_true', help='出字忽快忽慢（固定种子）')
    parser.add_argument('--rich-one-hazard', action='store_true',
                        help='更丰富的正文，只在第 1 节末尾放一处列表里夹代码块（一般回答的样子）')
    parser.add_argument('--short-one-hazard', action='store_true',
                        help='全是短段落的正文，只在第 5 段后面放一处列表里夹代码块')
    args = parser.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    reasoning = synthetic_reasoning(args.reasoning, 20261005)
    if args.short_one_hazard:
        answer = synthetic_short_paragraphs(args.answer, 20261009)
    elif args.rich or args.rich_hazards or args.rich_one_hazard:
        answer = synthetic_rich_answer(args.answer, 20261009, hazards=args.rich_hazards)
    else:
        answer = synthetic_answer(args.answer, 20261006)
    if args.rich_one_hazard or args.short_one_hazard:
        # 2026-10-09：整篇只有这一处会在出字时被切成两段，前后的字和不加这一处时逐字相同。
        steps = ("1. 先确认配置文件已经生成。\n\n   ```bash\n   configure --flag 3\n   ```\n\n"
                 "2. 再检查日志里有没有报错。\n\n   ```bash\n   flush --flag 5\n   ```\n\n"
                 "3. 最后重新跑一遍测试。\n\n")
        cut = answer.index('## 第 2 节') if args.rich_one_hazard else answer.index('第 6 段：')
        answer = answer[:cut] + steps + answer[cut:]
    if args.footnote:
        answer = "开头这一段引用了一份资料[^1]，下面分节展开说明。\n\n" + answer + "\n[^1]: 资料来源：合成样本，只用于测试。\n"
    (out / 'expected-reasoning.txt').write_text(reasoning, encoding='utf-8')
    (out / 'expected-answer.txt').write_text(answer, encoding='utf-8')
    log_lock = threading.Lock()

    def log(entry):
        with log_lock, (out / 'requests.jsonl').open('a', encoding='utf-8') as handle:
            handle.write(json.dumps(entry, ensure_ascii=False) + '\n')

    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.0'  # 不带长度，发完关连接，客户端读到结尾即止

        def log_message(self, *_):
            pass

        def do_GET(self):
            log({'at': time.time(), 'method': 'GET', 'path': self.path})
            self.send_error(404)

        def do_POST(self):
            length = int(self.headers.get('Content-Length') or 0)
            body = self.rfile.read(length) if length else b''
            started = time.time()
            entry = {'at': started, 'method': 'POST', 'path': self.path, 'bodyBytes': len(body)}
            if not self.path.rstrip('/').endswith('chat/completions'):
                log({**entry, 'status': 404})
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream; charset=utf-8')
            self.send_header('Cache-Control', 'no-cache')
            self.end_headers()
            sent = 0
            try:
                stream = list(packets(reasoning, 'reasoning_content', args.interval_ms, 20261010 if args.bursty else None)) + \
                    list(packets(answer, 'content', args.interval_ms, 20261011 if args.bursty else None))
                for field, piece, delay in stream:
                    time.sleep(delay / 1000)
                    chunk = {'id': 'stress', 'object': 'chat.completion.chunk', 'model': 'stress',
                             'choices': [{'index': 0, 'delta': {field: piece}}]}
                    data = ('data: ' + json.dumps(chunk, ensure_ascii=False) + '\n\n').encode('utf-8')
                    self.wfile.write(data)
                    self.wfile.flush()
                    sent += len(data)
                final = {'id': 'stress', 'object': 'chat.completion.chunk', 'model': 'stress',
                         'choices': [{'index': 0, 'delta': {}, 'finish_reason': 'stop'}]}
                tail = ('data: ' + json.dumps(final) + '\n\ndata: [DONE]\n\n').encode('utf-8')
                self.wfile.write(tail)
                self.wfile.flush()
                sent += len(tail)
                log({**entry, 'status': 200, 'seconds': round(time.time() - started, 1), 'bytes': sent,
                     'complete': True})
            except (BrokenPipeError, ConnectionResetError) as error:
                log({**entry, 'status': 200, 'seconds': round(time.time() - started, 1), 'bytes': sent,
                     'complete': False, 'error': type(error).__name__})

    class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
        daemon_threads = True
        allow_reuse_address = True

    server = Server(('127.0.0.1', args.port), Handler)
    print(f"SSE_STRESS_SERVER ready on 127.0.0.1:{args.port} reasoning {len(reasoning)} answer {len(answer)}",
          flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == '__main__':
    sys.exit(main())
