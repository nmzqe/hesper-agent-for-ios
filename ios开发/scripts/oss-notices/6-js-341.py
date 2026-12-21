# 第 341 条（2026-12-14 用户："库一定要开源程度高的 不限制的""开源上一定要记得写上"）：画图、游戏用的四个 JS 库
# （three、d3、matter-js、qrcode-generator），d3 打包进去的小库，和打 three 用的 esbuild，补进开源声明清单。
# 用法：python3 -I 6-js-341.py D <输出目录>（跑完 5-build.py 以后跑；只加这几项，已有的同名项先拿掉再加，重跑结果一样）。
# D 里要先有：meta/<名字>.json、pkg/<名字>-<版本>.tgz（没有就从 npm 官方下载，都核对注册表校验值），
# lock/d3-pnpm-lock.yaml（https://raw.githubusercontent.com/d3/d3/v7.9.2/pnpm-lock.yaml），
# lock/qr-LICENSE（https://raw.githubusercontent.com/kazuhikoarase/qrcode-generator/js2.0.4/LICENSE，发布包里没有许可证文件）。
# 第三个参数可选：App 的 Resources/JSLibraries，给了就核对 App 里的文件和官方包逐字节相同（three 是打包出来的，不比）。
import json, sys, os, re, hashlib, base64, subprocess, tarfile, io
D, OUT = sys.argv[1], sys.argv[2]
APP = sys.argv[3] if len(sys.argv) > 3 else None
COPY = re.compile(r'^\s*(?:copyright|\(c\)|©)\s*(?:\(c\)|©|\d{4}|by\b|[A-Z])', re.I)

def copyright_of(*bodies):  # 和 5-build.py 同一个规则
    seen = []
    for body in bodies:
        for line in (body or '').splitlines():
            l = line.strip().strip('*/# ').strip()
            if COPY.match(l) and not re.search(r'free software foundation|copyright (notice|holder|owner|license|statement)|copyright and license|^\(c\) you\b|\bmust\b', l, re.I) and l not in seen:
                seen.append(l)
    return '\n'.join(seen[:4]) if seen else None

def slug(name, ver): return re.sub(r'[^A-Za-z0-9._-]+', '-', name.lstrip('@')) + '-' + ver

def package(name, ver):
    key = name.replace('/', '_')
    mp = f'{D}/meta/{key}.json'
    if not os.path.exists(mp):
        subprocess.run(['curl', '-sS', '-m', '60', '-o', mp, f'https://registry.npmjs.org/{name}'], check=True)
    vm = json.load(open(mp))['versions'][ver]
    tgz = f'{D}/pkg/{key}-{ver}.tgz'
    if not os.path.exists(tgz):
        subprocess.run(['curl', '-sS', '-m', '180', '-o', tgz, vm['dist']['tarball']], check=True)
    data = open(tgz, 'rb').read()
    algo, b64 = vm['dist']['integrity'].split('-', 1)
    assert base64.b64encode(hashlib.new(algo, data).digest()).decode() == b64, f'{name}@{ver} 校验值不对'
    return tarfile.open(fileobj=io.BytesIO(data)), vm

def license_files(t):
    roots = [m for m in t.getmembers() if m.isfile() and m.name.count('/') == 1
             and re.match(r'^(licen[sc]e|copying|notice)([-._].*)?$', m.name.split('/')[1], re.I)]
    files = [(m.name.split('/')[1], t.extractfile(m).read().decode('utf-8', 'replace'), None) for m in roots]
    return sorted(files, key=lambda f: (not f[0].upper().startswith(('LICEN', 'COPYING')), f[0]))

manifest = json.load(open(os.path.join(OUT, 'notices.json')))
added = []
def add(c, files):
    folder = os.path.join(OUT, c['id']); os.makedirs(folder, exist_ok=True)
    c['files'] = []
    for title, body, note in files:
        fn = re.sub(r'[^A-Za-z0-9._-]+', '-', title)
        open(os.path.join(folder, fn), 'w', encoding='utf-8').write(body.rstrip() + '\n')
        f = {'title': title, 'path': f"{c['id']}/{fn}"}
        if note: f['note'] = note
        c['files'].append(f)
    added.append(c)

# 一、四个库本身（JavaScript 库一组）。
TOP = [('three', '0.187.0', '3D 绘图', None),
       ('d3', '7.9.2', '数据可视化', 'package/dist/d3.min.js'),
       ('matter-js', '0.20.0', '2D 物理', 'package/build/matter.min.js'),
       ('qrcode-generator', '2.0.4', '二维码生成', 'package/dist/qrcode.js')]
APPFILE = {'d3': 'd3.min.js', 'matter-js': 'matter.min.js', 'qrcode-generator': 'qrcode.js'}
for name, ver, usage, inner in TOP:
    t, vm = package(name, ver)
    files = license_files(t)
    note = f'与 npm 发布包 {name}@{ver} 一致，已核对校验值。'
    if name == 'three':
        note = ('App 里的 three.min.js 由 npm 发布包 three@0.187.0（已核对校验值）里的 build/three.core.js、build/three.module.js、'
                'examples/jsm/controls/OrbitControls.js 用 esbuild 0.28.2 打成一个文件并压缩，代码没改，文件开头写明了打法。')
    if name == 'qrcode-generator':
        head = t.extractfile(inner).read().decode('utf-8').split('var qrcode')[0].strip()
        files = [('LICENSE', open(f'{D}/lock/qr-LICENSE').read(), '发布包未附许可证文件，此文件取自官方仓库 js2.0.4 标签。'),
                 ('source-header.txt', head, '源码开头的许可声明（含 QR Code 商标说明）。')]
    if APP and inner:
        assert t.extractfile(inner).read() == open(f'{APP}/{APPFILE[name]}', 'rb').read(), f'{name}：App 里的文件和官方包不同'
    assert files, name
    add({'id': slug(name, ver), 'name': name, 'version': ver, 'group': 'js', 'license': vm['license'],
         'copyright': copyright_of(*[f[1] for f in files]), 'source': f'https://www.npmjs.com/package/{name}/v/{ver}',
         'usage': usage, 'bundledIn': [], 'versionNote': note}, files)

# 二、打 three 用的 esbuild（编译工具链一组）：输出里带了它的几行模块辅助代码。
t, vm = package('esbuild', '0.28.2')
files = license_files(t)
add({'id': 'esbuild-0.28.2', 'name': 'esbuild', 'version': '0.28.2', 'group': 'toolchain', 'license': vm['license'],
     'copyright': copyright_of(*[f[1] for f in files]), 'source': 'https://www.npmjs.com/package/esbuild/v/0.28.2',
     'usage': None, 'bundledIn': ['three 0.187.0'],
     'versionNote': '把 three 打成一个文件用的工具，打出来的文件里带了它的几行辅助代码。'}, files)

# 三、d3 7.9.2 的 dist/d3.min.js 打包进去的小库（随附依赖一组）：d3 的全部依赖（都是 d3-*）和它们用到的 internmap、delaunator；
# 版本按发布时官方仓库 v7.9.2 标签的 pnpm-lock.yaml。robust-predicates（delaunator 用的）是 Unlicense 公有领域，照规矩不列。
# d3-dsv 的 commander、iconv-lite、rw 只给它的命令行用，不在 d3.min.js 里（文件里搜不到），不列。
lock = open(f'{D}/lock/d3-pnpm-lock.yaml').read()
def locked(name):
    # pnpm 写法里带同伴依赖的会写成 3.0.2(d3-selection@3.0.1)，括号前面才是版本。
    found = sorted(set(re.findall(rf'^  {re.escape(name)}@([0-9][^:\s(]*)[:(]', lock, re.M)))
    assert len(found) == 1, (name, found)
    return found[0]
_, d3vm = package('d3', '7.9.2')
d3min = tarfile.open(f'{D}/pkg/d3-7.9.2.tgz').extractfile('package/dist/d3.js').read().decode('utf-8')
assert 'iconv' not in d3min and 'commander' not in d3min
inner = sorted(d3vm['dependencies']) + ['internmap', 'delaunator']
for name in inner:
    ver = locked(name)
    t, vm = package(name, ver)
    files = license_files(t)
    assert files, name
    lic = vm.get('license')
    assert lic in ('ISC', 'BSD-3-Clause'), (name, lic)
    add({'id': slug(name, ver), 'name': name, 'version': ver, 'group': 'bundled', 'license': lic,
         'copyright': copyright_of(*[f[1] for f in files]), 'source': f'https://www.npmjs.com/package/{name}/v/{ver}',
         'usage': None, 'bundledIn': ['d3 7.9.2'], 'versionNote': '版本依据 d3 7.9.2 发布时官方仓库的 pnpm-lock.yaml。'}, files)

ids = {c['id'] for c in added}
manifest['components'] = [c for c in manifest['components'] if c['id'] not in ids] + added
manifest['updated'] = '2026-12-14'
json.dump(manifest, open(os.path.join(OUT, 'notices.json'), 'w'), ensure_ascii=False, indent=1)
print(len(added), 'added;', len(manifest['components']), 'components in all')
print('no copyright:', [c['id'] for c in added if not c['copyright']])
for c in added: print(' ', c['group'], c['id'], c['license'], (c['copyright'] or '').split('\n')[0][:70])
