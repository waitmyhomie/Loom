import subprocess,re,os,sys
W=os.name=="nt"
D="Devkit/desktop/Sources/LoomDesktop/"
M=[("keys not offered","DesktopStage.swift","guard modifiers & 30 == 0, offersInput,","guard modifiers == 999, offersInput,"),
("key up not offered","DesktopStage.swift","guard window.focusTarget is LoomView, let event = key(.keyUp","guard name.isEmpty, let event = key(.keyUp"),
("wheel not offered","DesktopStage.swift","        event.hasPreciseScrollingDeltas = false\n        return LoomPortableInput.shared.offer(event)","        event.hasPreciseScrollingDeltas = false\n        return false"),
("pinch not offered","DesktopStage.swift","offersInput && LoomPortableInput.shared.offer(Self.pinch","!offersInput && LoomPortableInput.shared.offer(Self.pinch"),
("gesture end ignored","DesktopStage.swift","            return endScrollRoute(event.eventPhase)\n        }\n        let precise","            return\n        }\n        let precise"),
("escape skips the game","PointerLock.swift","if Desktop.stage?.offersKey(name, modifiers: modifiers) != true { _ = root?.takes(name, modifiers: modifiers) }","_ = root"),
("offered key asked again","DesktopStage.swift","guard let event = offeredKey ?? key(","guard let event = key("),
("not only the focused view","DesktopStage.swift","private var offersInput: Bool { window.focusTarget is LoomView && ","private var offersInput: Bool { ")]
def test():
    r=subprocess.run("cd Devkit/desktop && "+("" if W else "xvfb-run -a ")+"swift test --filter GameInputStageTests 2>&1",shell=True,capture_output=True,text=True,errors="replace").stdout
    built="Compiling" in r or "Build complete" in r
    bad=sorted(set(re.findall(r"error: (?:-\[)?[\w.]+[. ](test\w+)",r)))
    err=[l for l in r.splitlines() if "error:" in l][:3] if not bad else []
    return bad,err,len(re.findall(r"^Test Case .* passed",r,re.M))
print("FACT clean",test(),flush=True)
if W: sys.exit(0)
for n,f,a,b in M:
    s=open(D+f).read()
    if s.count(a)!=1: print("FACT",n,"NOT FOUND",s.count(a)); continue
    open(D+f,"w").write(s.replace(a,b)); print("FACT",n,test(),flush=True); open(D+f,"w").write(s)
