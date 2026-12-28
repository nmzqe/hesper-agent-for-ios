import json, sys, os, re, io, tarfile, hashlib, base64, subprocess
D = sys.argv[1]
res = json.load(open(f'{D}/resolved.json'))
def packument(name):
    f = f'{D}/meta/{name.replace("/", "%2F")}.json'
    if not os.path.exists(f):
        subprocess.run(['curl', '-sS', '-m', '120', '-o', f, 'https://registry.npmjs.org/' + name.replace('/', '%2F')], check=True)
    return json.load(open(f))
LIC = re.compile(r'^(licen[sc]e|copying|notice|copyright|unlicense|patents)([-._].*)?$', re.I)
out = {}
want = sorted({(r['name'], r['version']) for r in res})
for name, ver in want:
    meta = packument(name); vm = meta['versions'][ver]
    tgz = f'{D}/pkg/{name.replace("/", "_")}-{ver}.tgz'
    if not os.path.exists(tgz):
        subprocess.run(['curl', '-sS', '-m', '120', '-o', tgz, vm['dist']['tarball']], check=True)
    data = open(tgz, 'rb').read()
    integ = vm['dist'].get('integrity')
    if integ:
        algo, b64 = integ.split('-', 1); ok = base64.b64encode(hashlib.new(algo, data).digest()).decode() == b64
    else:
        ok = hashlib.sha1(data).hexdigest() == vm['dist']['shasum']
    tf = tarfile.open(fileobj=io.BytesIO(data))
    files = {}; readme = None
    for m in tf.getmembers():
        if not m.isfile(): continue
        parts = m.name.split('/')
        if len(parts) != 2: continue
        base = parts[1]
        if LIC.match(base):
            files[base] = tf.extractfile(m).read().decode('utf-8', 'replace')
        elif re.match(r'^readme(\..*)?$', base, re.I):
            readme = tf.extractfile(m).read().decode('utf-8', 'replace')
    lic = vm.get('license') or (vm.get('licenses') or [{}])[0].get('type')
    if isinstance(lic, dict): lic = lic.get('type')
    author = vm.get('author')
    if isinstance(author, dict): author = author.get('name', '') + (f" <{author['email']}>" if author.get('email') else '')
    readme_section = None
    if not files and readme:
        m = re.search(r'^(#+)\s*Licen[sc]e.*?$(.*?)(?=^#{1,6}\s|\Z)', readme, re.M | re.S | re.I)
        if m: readme_section = m.group(0).strip()
    out[f'{name}@{ver}'] = {'name': name, 'version': ver, 'integrity_ok': ok, 'license': lic, 'author': author,
                            'homepage': vm.get('homepage'), 'repository': (vm.get('repository') or {}).get('url') if isinstance(vm.get('repository'), dict) else vm.get('repository'),
                            'files': files, 'readme_license': readme_section, 'published': meta['time'].get(ver)}
json.dump(out, open(f'{D}/texts.json', 'w'), indent=1, ensure_ascii=False)
for k, v in out.items():
    flag = '' if v['integrity_ok'] else ' INTEGRITY-FAIL'
    src = list(v['files']) or (['README-section'] if v['readme_license'] else ['NONE'])
    print(f"{k:42} {str(v['license']):28} {src}{flag}")
