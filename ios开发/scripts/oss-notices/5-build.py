import json, sys, os, re, io, tarfile, shutil
D, OUT = sys.argv[1], sys.argv[2]
texts = json.load(open(f'{D}/texts.json')); res = json.load(open(f'{D}/resolved.json'))
fetch = json.load(open(f'{D}/fetch-report.json'))
COPY = re.compile(r'^\s*(?:copyright|\(c\)|©)\s*(?:\(c\)|©|\d{4}|by\b|[A-Z])', re.I)
def copyright_of(*bodies, fallback=None):
    seen = []
    for body in bodies:
        for line in (body or '').splitlines():
            l = line.strip().strip('*/# ').strip()
            if COPY.match(l) and not re.search(r'free software foundation|copyright (notice|holder|owner|license|statement)|copyright and license|^\(c\) you\b|\bmust\b', l, re.I) and l not in seen:
                seen.append(l)
    return '\n'.join(seen[:4]) if seen else (f'作者：{fallback}' if fallback else None)
def slug(name, ver): return re.sub(r'[^A-Za-z0-9._-]+', '-', name.lstrip('@')) + '-' + ver
MIT = open(f'{D}/mit-template.txt').read()
comps = []
def add(c, files):
    folder = os.path.join(OUT, c['id']); os.makedirs(folder, exist_ok=True)
    c['files'] = []
    for title, body, note in files:
        fn = re.sub(r'[^A-Za-z0-9._-]+', '-', title)
        open(os.path.join(folder, fn), 'w', encoding='utf-8').write(body.rstrip() + '\n')
        f = {'title': title, 'path': f"{c['id']}/{fn}"}
        if note: f['note'] = note
        c['files'].append(f)
    comps.append(c)
SW = f'{D}/swift'
add({'id': 'swift-markdown-0.8.0', 'name': 'swift-markdown', 'version': '0.8.0', 'group': 'app', 'license': 'Apache-2.0',
     'copyright': 'Copyright (c) 2021 Apple Inc. and the Swift project authors', 'source': 'https://github.com/swiftlang/swift-markdown',
     'usage': 'Markdown 解析', 'bundledIn': [],
     'versionNote': '版本依据 Package.resolved（提交 3c6f952）。'},
    [('LICENSE.txt', open(f'{SW}/md-LICENSE.txt').read(), None), ('NOTICE.txt', open(f'{SW}/md-NOTICE.txt').read(), None)])
add({'id': 'swift-cmark-0.8.0', 'name': 'swift-cmark（cmark-gfm）', 'version': '0.8.0', 'group': 'app', 'license': 'BSD-2-Clause（部分文件为 MIT）',
     'copyright': copyright_of(open(f'{SW}/cmark-COPYING').read()), 'source': 'https://github.com/swiftlang/swift-cmark',
     'usage': 'Markdown 解析', 'bundledIn': [],
     'versionNote': '版本依据 Package.resolved（提交 924936d）。'},
    [('COPYING', open(f'{SW}/cmark-COPYING').read(), None)])
# 第 329 条（2.0，12-14）：SSH 用的 swift-nio-ssh 和真正编进 App 的依赖（swift-system、swift-asn1 在 Package.resolved 里但没编进去，不列）。
# 原文：https://raw.githubusercontent.com/apple/<名字>/<版本>/LICENSE.txt（和 NOTICE.txt），存成 D/swift/<名字>-LICENSE.txt、<名字>-NOTICE.txt。
for name, ver, rev, cp, usage in [
        ('swift-nio-ssh', '0.15.4', '787f7de', 'Copyright (c) 2019-2020 Apple Inc. and the SwiftNIO project authors', 'SSH 连接'),
        ('swift-nio', '2.106.0', '7934ad3', 'Copyright 2017, 2018 The SwiftNIO Project', '网络连接（SSH 用）'),
        ('swift-crypto', '5.2.0', 'b0b1963', 'Copyright 2019 The SwiftCrypto Project', '加密（SSH 用）'),
        ('swift-atomics', '1.3.1', '0442cb5', 'Copyright (c) 2020 - 2025 Apple Inc. and the Swift project authors', '并发支持（SSH 的依赖）'),
        ('swift-collections', '1.7.7', '1fafba0', 'Copyright (c) 2021 - 2026 Apple Inc. and the Swift project authors', '数据结构（SSH 的依赖）')]:
    texts = [(fn, open(f'{SW}/{name}-{fn}').read(), None) for fn in ('LICENSE.txt', 'NOTICE.txt') if os.path.exists(f'{SW}/{name}-{fn}')]
    add({'id': f'{name}-{ver}', 'name': name, 'version': ver, 'group': 'app', 'license': 'Apache-2.0', 'copyright': cp,
         'source': f'https://github.com/apple/{name}', 'usage': usage, 'bundledIn': [],
         'versionNote': f'版本依据 Package.resolved（提交 {rev}）。'}, texts)
USAGE = {'mathjs': '数学计算', 'chart.js': '图表绘制', 'simple-statistics': '统计计算', 'papaparse': 'CSV 读写',
         'exceljs': 'Excel 文件读写', 'docx': 'Word 文件生成', 'pptxgenjs': 'PowerPoint 文件生成', 'pdf-lib': 'PDF 处理',
         'jszip': 'ZIP 文件读写', 'sql.js': 'SQLite 数据库读写', 'js-yaml': 'YAML 读写'}
LICNAME = {'(MIT OR GPL-3.0-or-later)': 'MIT（原许可为 MIT 或 GPL-3.0-or-later，本应用选用 MIT）'}
for name, info in fetch.items():
    ver = info['version']; t = tarfile.open(f'{D}/pkg/{name}-{ver}.tgz')
    roots = [m for m in t.getmembers() if m.isfile() and m.name.count('/') == 1 and re.match(r'^(licen[sc]e|copying|notice)([-._].*)?$', m.name.split('/')[1], re.I)]
    files = [(m.name.split('/')[1], t.extractfile(m).read().decode('utf-8', 'replace'), None) for m in roots]
    if name == 'sql.js':
        files.append(('AUTHORS', t.extractfile('package/AUTHORS').read().decode('utf-8'), 'LICENSE 里写着"see AUTHORS"，一并附上。'))
    files.sort(key=lambda f: (not f[0].upper().startswith(('LICEN', 'COPYING')), f[0]))
    add({'id': slug(name, ver), 'name': name, 'version': ver, 'group': 'js', 'license': LICNAME.get(info['license_field'], info['license_field']),
         'copyright': copyright_of(*[f[1] for f in files if not f[0].upper().startswith('AUTHORS')]),
         'source': f'https://www.npmjs.com/package/{name}/v/{ver}', 'usage': USAGE[name], 'bundledIn': [],
         'versionNote': f'与 npm 发布包 {name}@{ver} 一致，已核对校验值。'}, files)
EM = f'{D}/emscripten'
add({'id': 'emscripten-5.0.0', 'name': 'Emscripten', 'version': '5.0.0', 'group': 'toolchain', 'license': 'MIT 或 NCSA',
     'copyright': copyright_of(open(f'{EM}/LICENSE').read()), 'source': 'https://github.com/emscripten-core/emscripten',
     'usage': None, 'bundledIn': ['sql.js 1.14.2'],
     'versionNote': '版本依据 sql.js 1.14.2 的构建配置（.devcontainer/Dockerfile）。'},
    [('LICENSE', open(f'{EM}/LICENSE').read(), None), ('AUTHORS', open(f'{EM}/AUTHORS').read(), 'LICENSE 所引用的作者名单。')])
add({'id': 'musl-emscripten-5.0.0', 'name': 'musl libc', 'version': '随 Emscripten 5.0.0', 'group': 'toolchain', 'license': 'MIT',
     'copyright': copyright_of(open(f'{EM}/musl-COPYRIGHT').read()), 'source': 'https://musl.libc.org',
     'usage': None, 'bundledIn': ['sql.js 1.14.2'],
     'versionNote': '许可证取自 Emscripten 5.0.0 源码（system/lib/libc/musl/COPYRIGHT）。'},
    [('COPYRIGHT', open(f'{EM}/musl-COPYRIGHT').read(), None)])
PARENT = {k: f"{k} {v['version']}" for k, v in fetch.items()}
NOTE = {'lockfile': '版本依据 {p} 的 package-lock.json。', 'sourcemap-path': '版本依据 {p} 的 source map。',
        'yarn.lock': '版本依据 {p} 发布包中的 yarn.lock。'}
groups = {}
for r in res:
    groups.setdefault((r['name'], r['version']), []).append(r)
for (name, ver), rs in sorted(groups.items()):
    info = texts[f'{name}@{ver}']
    parents = sorted({PARENT[r['parent']] for r in rs})
    same = next((c for c in comps if c['id'] == slug(name, ver)), None)
    if same:  # 同一个库同一版本已经单独列着（如 jszip 3.10.1），只记一句"也打包在…"
        same['bundledIn'] = sorted(set(same['bundledIn']) | set(parents))
        continue
    notes = []
    for r in rs:
        if r['method'].startswith('estimated'):
            n = 'exceljs 4.4.0 未提供锁定文件，版本系按其依赖范围推定（2023-10-19 前发布的最高符合版本）。'
        else:
            n = NOTE[r['method']].format(p=PARENT[r['parent']])
        if n not in notes: notes.append(n)
    if name in ('lie', 'immediate', 'pako', 'setimmediate') and any(r['parent'] == 'jszip' for r in rs):
        notes.append('亦随附于 exceljs、docx 所含的 jszip。')
    files = [(k, v, None) for k, v in sorted(info['files'].items())]
    if name == 'tslib':
        t = tarfile.open(f'{D}/pkg/tslib-{ver}.tgz'); files.append(('CopyrightNotice.txt', t.extractfile('package/CopyrightNotice.txt').read().decode(), None))
    if not files and info['readme_license']:
        files = [('README-license-section.txt', info['readme_license'], '发布包未附许可证文件，此为 README 中的许可证部分。')]
    if name == 'seedrandom' and not files:
        t = tarfile.open(f'{D}/pkg/seedrandom-{ver}.tgz'); rd = t.extractfile('package/README.md').read().decode()
        i = rd.index('LICENSE (MIT)'); files = [('README-license-section.txt', rd[i:].strip(), '发布包未附许可证文件，此为 README 中的许可证部分。')]
    if name == 'saxes' and not files:
        files = [('LICENSE', open(f'{D}/saxes-5.0.1-LICENSE').read(), '发布包未附许可证文件，此文件取自官方仓库 v5.0.1 标签。')]
    if name == 'javascript-natural-sort' and not files:
        t = tarfile.open(f'{D}/pkg/{name}-{ver}.tgz'); head = t.extractfile('package/naturalSort.js').read().decode().split('*/')[0] + '*/'
        files = [('source-header.txt', head, '发布包及官方仓库均未附许可证文件，此为源码开头的许可声明。'),
                 ('MIT-License.txt', MIT.replace('<copyright holders>', 'Jim Palmer'), '依上述声明附 MIT 许可证标准文本。')]
    assert files, name
    lic = info['license']
    add({'id': slug(name, ver), 'name': name, 'version': ver, 'group': 'bundled', 'license': LICNAME.get(lic, lic),
         'copyright': copyright_of(*[f[1] for f in files], fallback=info['author']), 'source': f'https://www.npmjs.com/package/{name}/v/{ver}',
         'usage': None, 'bundledIn': parents,
         'versionNote': ''.join(notes)}, files)
manifest = {'updated': '2026-10-30',
            'groups': [{'id': 'app', 'title': '应用程序'}, {'id': 'js', 'title': 'JavaScript 库'},
                       {'id': 'toolchain', 'title': '编译工具链'}, {'id': 'bundled', 'title': '随附依赖'}],
            'components': comps}
json.dump(manifest, open(os.path.join(OUT, 'notices.json'), 'w'), ensure_ascii=False, indent=1)
print(len(comps), 'components;', sum(len(c['files']) for c in comps), 'files')
print('no copyright:', [c['id'] for c in comps if not c['copyright']])
