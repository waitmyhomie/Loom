import os, subprocess as sp, time, re, statistics as stats
from pathlib import Path
print("cores",os.cpu_count(),flush=True)
f=Path("Sources/LoomSpelling/SpellingCheck.swift")
after=f.read_bytes()
before=sp.check_output(["git","show","HEAD~4:"+f.as_posix()])
assert before!=after
Path("Package.swift").write_text("""// swift-tools-version:5.9
import PackageDescription
let package = Package(name:"Loom",targets:[.target(name:"LoomSpelling"),.testTarget(name:"LoomSpellingTests",dependencies:["LoomSpelling"])])
""")
def run(*args):
    t=time.perf_counter()
    p=sp.run(args,stdout=sp.PIPE,stderr=sp.STDOUT)
    sec=time.perf_counter()-t
    s=re.sub(r'\x1b\[[0-9;]*m','',p.stdout.decode(errors='replace'))
    if p.returncode: print(s[-4000:]); p.check_returncode()
    return sec,s
build=['swift','build','--target','LoomSpelling','-c','release']
for version,data in [('before',before),('after',after)]:
    f.write_bytes(data)
    run(*build)
    print('noop',run(*build)[1][-350:],flush=True)
    wall=[]; body=[]
    for i in range(4):
        f.write_bytes(data+(b'\n' if i%2==0 else b''))
        sec,log=run(*build)
        print(version,i,sec,log[-450:],flush=True)
        assert 'Compiling LoomSpelling' in log or 'SpellingCheck.swift' in log
        wall.append(sec)
    for i in range(7):
        sec,log=run('swiftc','-frontend','-O','-typecheck','-debug-time-function-bodies',*map(str,sorted(f.parent.glob('*.swift'))))
        ms=float(re.search(r'([\d.]+)ms[^\n]*extension.splits\(',log)[1])
        if i: body.append(ms)
    for label,a in [('build',wall),('splits',body)]: print('RESULT',version,label,a,stats.median(a),min(a),max(a),flush=True)
    _,log=run('swift','test','-c','release')
    print(log[-750:],flush=True)
    assert re.search(r'Executed [1-9]\d* tests?, with 0 failures',log)
