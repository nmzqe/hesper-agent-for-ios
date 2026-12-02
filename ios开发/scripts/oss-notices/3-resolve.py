import json, sys, re, os, subprocess, tarfile, urllib.parse
D = sys.argv[1]
paths = json.load(open(f'{D}/bundle-paths.json'))
def packument(name):
    f = f'{D}/meta/{name.replace("/", "%2F")}.json'
    if not os.path.exists(f):
        subprocess.run(['curl', '-sS', '-m', '120', '-o', f, 'https://registry.npmjs.org/' + name.replace('/', '%2F')], check=True)
    return json.load(open(f))
# ---- minimal semver ----
def pv(v):
    m = re.match(r'^v?(\d+)\.(\d+)\.(\d+)(-[\w.]+)?', v.strip())
    return (int(m[1]), int(m[2]), int(m[3]), m[4] or '') if m else None
def partial(s):
    s = s.strip().lstrip('v=')
    parts = s.split('.')
    nums = []
    for p in parts[:3]:
        if p in ('x', 'X', '*', ''): break
        nums.append(int(re.match(r'\d+', p)[0]))
    return nums
def comparators(tok):
    tok = tok.strip()
    if tok in ('', '*', 'x', 'X', 'latest'): return [lambda v: True]
    m = re.match(r'^(\^|~>?|>=|<=|>|<|=)?\s*(.*)$', tok); op, rest = m[1] or '', m[2]
    n = partial(rest)
    lo = tuple(n + [0] * (3 - len(n)))
    def bump(i):
        b = list(lo[:i + 1]); b[i] += 1; return tuple(b + [0] * (2 - i))
    key = lambda v: v[:3]
    if op == '^':
        if len(n) == 0: return [lambda v: True]
        i = 0 if lo[0] > 0 or len(n) == 1 else (1 if lo[1] > 0 or len(n) == 2 else 2)
        hi = bump(i); return [lambda v, lo=lo, hi=hi: lo <= key(v) < hi]
    if op.startswith('~'):
        hi = bump(0) if len(n) == 1 else bump(1); return [lambda v, lo=lo, hi=hi: lo <= key(v) < hi]
    if op in ('>=',): return [lambda v, lo=lo: key(v) >= lo]
    if op == '>': return [lambda v, lo=lo, n=n: key(v) >= bump(len(n) - 1) if len(n) < 3 else key(v) > lo]
    if op == '<=': return [lambda v, lo=lo, n=n: key(v) < bump(len(n) - 1) if len(n) < 3 else key(v) <= lo]
    if op == '<': return [lambda v, lo=lo: key(v) < lo]
    if len(n) < 3:  # x-range
        if not n: return [lambda v: True]
        hi = bump(len(n) - 1); return [lambda v, lo=lo, hi=hi: lo <= key(v) < hi]
    return [lambda v, lo=lo: key(v) == lo]
def satisfies(ver, rng):
    v = pv(ver)
    if not v or v[3]: return False
    for alt in rng.split('||'):
        alt = alt.strip()
        hm = re.match(r'^(\S+)\s+-\s+(\S+)$', alt)
        toks = ['>=' + hm[1], '<=' + hm[2]] if hm else re.findall(r'(?:\^|~>?|>=|<=|>|<|=)?\s*[^\s]+', alt) or ['*']
        if all(c(v) for t in toks for c in comparators(t)): return True
    return False
def best(name, rng, cutoff):
    p = packument(name)
    if rng.startswith(('npm:', 'git', 'http', 'file:')): raise Exception(f'odd range {name} {rng}')
    if rng in p.get('dist-tags', {}): rng = p['dist-tags'][rng]
    cands = [v for v in p['versions'] if satisfies(v, rng) and p['time'].get(v, '9') <= cutoff]
    if not cands: raise Exception(f'no version {name} {rng} <= {cutoff}')
    return max(cands, key=pv)
def deps_of(name, ver):
    v = packument(name)['versions'][ver]; return {**v.get('dependencies', {})}
# ---- lockfile lookups ----
def plock(f):
    d = json.load(open(f))
    if 'packages' in d: return {k: v.get('version') for k, v in d['packages'].items() if k}
    out = {}
    def walk(deps, prefix):
        for n, info in (deps or {}).items():
            key = f'{prefix}node_modules/{n}'; out[key] = info.get('version'); walk(info.get('dependencies'), key + '/')
    walk(d.get('dependencies'), ''); return out
def ylock(f):
    out = {}; cur = None
    for line in open(f, encoding='utf-8'):
        if line and not line.startswith(' ') and line.rstrip().endswith(':'):
            cur = [k.strip().strip('"') for k in line.rstrip()[:-1].split(',')]
        elif cur and line.strip().startswith('version '):
            for k in cur: out[k] = line.strip().split(' ', 1)[1].strip('"')
            cur = None
    return out
results = []  # (name, version, parent, method)
def add(name, ver, parent, method): results.append({'name': name, 'version': ver, 'parent': parent, 'method': method})
L = f'{D}/lock'
for parent, lockf in [('docx', 'dolanmiu_docx_9.10.0_package-lock.json'), ('mathjs', 'josdejong_mathjs_v15.2.0_package-lock.json')]:
    lk = plock(f'{L}/{lockf}')
    for p in paths[parent]:
        add(p.split('node_modules/')[-1], lk[p], parent, 'lockfile')
# chart.js: version is in the pnpm store path of its source map
add('@kurkle/color', '0.3.2', 'chart.js', 'sourcemap-path')
# jszip dist internals from its lockfile
jl = plock(f'{L}/Stuk_jszip_v3.10.1_package-lock.json')
for n in ['lie', 'immediate', 'pako', 'setimmediate']:
    add(n, jl[f'node_modules/{n}'], 'jszip', 'lockfile')
# pdf-lib: yarn.lock shipped in its own package
t = tarfile.open(f'{D}/pkg/pdf-lib-1.17.1.tgz')
yl_path = f'{D}/pdf-lib-yarn.lock'; open(yl_path, 'wb').write(t.extractfile('package/yarn.lock').read())
yl = ylock(yl_path); root = packument('pdf-lib')['versions']['1.17.1']['dependencies']
resolved = {}
for p in sorted(paths['pdf-lib'], key=lambda s: s.count('node_modules')):
    chain = [c.strip('/') for c in p.split('node_modules/') if c.strip('/')]
    name = chain[-1]
    rng = root.get(name) if len(chain) == 1 else deps_of(chain[-2], resolved[chain[-2]])[name]
    ver = yl[f'{name}@{rng}']; resolved.setdefault(name, ver); add(name, ver, 'pdf-lib', 'yarn.lock')
# exceljs: no lockfile in the 4.4.0 release -> resolve ranges as of its publish time (estimate)
cut = packument('exceljs')['time']['4.4.0']
ex = packument('exceljs')['versions']['4.4.0']
rootdeps = {**ex.get('dependencies', {})}
bro = best('browserify', ex['devDependencies']['browserify'], cut)
rootdeps.update({k: v for k, v in deps_of('browserify', bro).items() if k not in rootdeps})
top, queue, seen = {}, list(rootdeps.items()), set()
while queue:
    n, r = queue.pop(0)
    if n in top: continue
    v = best(n, r, cut); top[n] = v
    queue += [(k, rr) for k, rr in deps_of(n, v).items() if k not in top]
nested = {}  # path -> version, for packages nested under another package
def ex_resolve(p, final):
    chain = [c.strip('/') for c in p.split('node_modules/') if c.strip('/')]
    name = chain[-1]
    if name == 'browser-pack':
        return best('browser-pack', deps_of('browserify', bro)['browser-pack'], cut)
    if len(chain) == 1:
        if name in top: return top[name]
        dev = ex.get('devDependencies', {})
        if name in dev: return best(name, dev[name], cut)  # pulled in by the babel/browserify build setup
        # hoisted to the top because only a nested package (e.g. readable-stream 2.x) asks for it
        asks = [deps_of(k.rsplit('node_modules/', 1)[1], v)[name] for k, v in nested.items()
                if name in deps_of(k.rsplit('node_modules/', 1)[1], v)]
        if asks: return best(name, asks[0], cut)
        if final: raise Exception('cannot place ' + p)
        return None
    par = chain[-2]; pver = bro if par == 'browserify' else top[par]
    rng = deps_of(par, pver).get(name)
    if rng is None:
        # nested under par because something inside par's own nested packages wanted another version
        prefix = p.rsplit('node_modules/', 1)[0]
        sib = [deps_of(k.rsplit('node_modules/', 1)[1], v)[name] for k, v in nested.items()
               if k.startswith(prefix) and k != p and name in deps_of(k.rsplit('node_modules/', 1)[1], v)]
        asks = sib or [deps_of(n, v)[name] for n, v in top.items() if name in deps_of(n, v)]
        if not asks:
            if not final: return None
            raise Exception('cannot place ' + p)
        rng = next((r for r in asks if name not in top or not satisfies(top[name], r)), asks[0])
    return best(name, rng, cut)
todo = list(paths['exceljs'])
for final in (False, True):
    for p in list(todo):
        v = ex_resolve(p, final)
        if v is None: continue
        if p.count('node_modules/') > 1: nested[p] = v
        add(p.split('node_modules/')[-1], v, 'exceljs', f'estimated(<= {cut[:10]}, browserify {bro})')
        todo.remove(p)
json.dump(results, open(f'{D}/resolved.json', 'w'), indent=1)
miss = [r for r in results if not r['version']]
print(len(results), 'entries; missing:', miss)
for par in paths:
    if ' raw' in par: continue
    print(par, len(paths[par]), 'paths ->', sum(1 for r in results if r['parent']==par), 'entries')
from collections import defaultdict
g = defaultdict(set)
for r in results: g[(r['name'], r['version'])].add(r['parent'])
print(len(g), 'unique name@version')
for (n, v), ps in sorted(g.items()): print(f'{n}@{v}', sorted(ps))
