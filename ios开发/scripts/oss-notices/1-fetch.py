import json, sys, os, hashlib, base64, subprocess, tarfile, io
D = sys.argv[1]; APP = sys.argv[2]
libs = {  # name: (version, file inside package, file in app)
 'mathjs': ('15.2.0', 'package/lib/browser/math.js', 'mathjs.min.js'),
 'chart.js': ('4.5.1', 'package/dist/chart.umd.js', 'chart.umd.js'),
 'simple-statistics': ('7.12.1', 'package/dist/simple-statistics.min.js', 'simple-statistics.min.js'),
 'papaparse': ('5.7.0', 'package/papaparse.min.js', 'papaparse.min.js'),
 'exceljs': ('4.4.0', 'package/dist/exceljs.min.js', 'exceljs.min.js'),
 'docx': ('9.10.0', 'package/dist/index.iife.js', 'docx.iife.js'),
 'pptxgenjs': ('4.0.1', 'package/dist/pptxgen.min.js', 'pptxgen.min.js'),
 'pdf-lib': ('1.17.1', 'package/dist/pdf-lib.min.js', 'pdf-lib.min.js'),
 'jszip': ('3.10.1', 'package/dist/jszip.min.js', 'jszip.min.js'),
 'sql.js': ('1.14.2', 'package/dist/sql-wasm-browser.js', 'sql-wasm-browser.js'),
 'js-yaml': ('4.3.2', 'package/dist/js-yaml.min.js', 'js-yaml.min.js'),
}
extra = {'sql.js': [('package/dist/sql-wasm-browser.wasm', 'sql-wasm-browser.wasm')]}
report = {}
for name, (ver, inner, appfile) in libs.items():
    meta = json.load(open(f'{D}/meta/{name}.json'))
    vm = meta['versions'][ver]
    url = vm['dist']['tarball']; integ = vm['dist']['integrity']
    tgz = f'{D}/pkg/{name}-{ver}.tgz'
    if not os.path.exists(tgz):
        subprocess.run(['curl', '-sS', '-m', '120', '-o', tgz, url], check=True)
    data = open(tgz, 'rb').read()
    algo, b64 = integ.split('-', 1)
    ok_integ = base64.b64encode(hashlib.new(algo, data).digest()).decode() == b64
    tf = tarfile.open(fileobj=io.BytesIO(data))
    members = {m.name: m for m in tf.getmembers() if m.isfile()}
    def same(inner, appfile):
        a = tf.extractfile(members[inner]).read(); b = open(f'{APP}/{appfile}', 'rb').read()
        return a == b, hashlib.sha256(b).hexdigest(), len(b)
    matches = [same(inner, appfile)] + [same(i, a) for i, a in extra.get(name, [])]
    rootfiles = sorted(n for n in members if n.count('/') == 1)
    report[name] = {'version': ver, 'integrity_ok': ok_integ, 'app_file_identical': all(m[0] for m in matches),
                    'app_sha256': [m[1] for m in matches], 'bytes': [m[2] for m in matches],
                    'license_field': vm.get('license'), 'published': meta['time'][ver], 'tarball': url,
                    'root_files': rootfiles, 'maps': sorted(n for n in members if n.endswith('.map'))[:20]}
json.dump(report, open(f'{D}/fetch-report.json', 'w'), indent=1, ensure_ascii=False)
for k, v in report.items():
    print(k, v['version'], 'integ', v['integrity_ok'], 'same', v['app_file_identical'], v['license_field'], v['published'][:10])
    print('   root:', [r.split('/',1)[1] for r in v['root_files']])
