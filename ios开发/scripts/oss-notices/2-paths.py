import json, sys, re, tarfile, io
D = sys.argv[1]
def tf(name, ver): return tarfile.open(f'{D}/pkg/{name}-{ver}.tgz')
def read(t, n): return t.extractfile(n).read().decode('utf-8', 'replace')
def chains(paths):
    out = set()
    for p in paths:
        p = p.replace('\\', '/')
        m = re.search(r'node_modules/(.*)', p)
        if not m: continue
        segs = ('node_modules/' + m.group(1)).split('/')
        chain = []; i = 0
        while i < len(segs):
            if segs[i] == 'node_modules' and i + 1 < len(segs):
                if segs[i+1] == '.pnpm':  # pnpm store: .pnpm/<name@ver>/node_modules/<name>
                    i += 3; continue
                if segs[i+1].startswith('@') and i + 2 < len(segs):
                    chain.append(segs[i+1] + '/' + segs[i+2]); i += 3
                else:
                    chain.append(segs[i+1]); i += 2
            else:
                i += 1
        if chain: out.add('/'.join('node_modules/' + c for c in chain))
    return sorted(out)
res = {}
srcmaps = {'mathjs': ('15.2.0', 'package/lib/browser/math.js.map'), 'chart.js': ('4.5.1', 'package/dist/chart.umd.js.map'),
           'simple-statistics': ('7.12.1', 'package/dist/simple-statistics.min.js.map'), 'exceljs': ('4.4.0', 'package/dist/exceljs.min.js.map'),
           'pptxgenjs': ('4.0.1', 'package/dist/pptxgen.min.js.map'), 'pdf-lib': ('1.17.1', 'package/dist/pdf-lib.min.js.map'),
           'js-yaml': ('4.3.2', 'package/dist/js-yaml.min.js.map')}
for name, (ver, mp) in srcmaps.items():
    m = json.loads(read(tf(name, ver), mp))
    res[name] = chains(m['sources'])
    if name == 'chart.js': res[name + ' raw'] = [s for s in m['sources'] if 'node_modules' in s][:3]
t = read(tf('docx', '9.10.0'), 'package/dist/index.iife.js')
res['docx'] = chains(re.findall(r'node_modules/[^\s"\'`)]+', t))
json.dump(res, open(f'{D}/bundle-paths.json', 'w'), indent=1)
for k, v in res.items(): print(k, len(v), v)
