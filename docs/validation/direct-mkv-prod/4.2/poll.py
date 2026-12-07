import subprocess, json, time, sys, re
A="Stills From Video"; W="108514"
def atlas(*a):
    return subprocess.run(["atlas",*a],capture_output=True,text=True).stdout
def label():
    d=json.loads(atlas("elements","--app",A,"--values"))
    for e in d.get("elements",[]):
        n=e.get("name","")
        if re.fullmatch(r"frame \d+",n): return n
    return None
mode=sys.argv[1]
atlas("click","--app",A,"--window",W,"893","260")
atlas("click","--app",A,"--window",W,"535","603")
t=time.time()
while label()!="frame 0" and time.time()-t<4: time.sleep(0.05)
print("start label",label())
atlas("click","--app",A,"--window",W,"700","760")
time.sleep(0.3)
if mode=="L": atlas("key","--app",A,"l")
else: atlas("click","--app",A,"--window",W,"469","603")
t0=time.time(); seen={}; sent=False
while time.time()-t0<8:
    l=label(); t=time.time()-t0
    if l and l not in seen:
        seen[l]=t
        if l=="frame 1" and mode=="L" and not sent:
            atlas("key","--app",A,"l"); sent=True; seen["L2-sent"]=time.time()-t0
    if "frame 2" in seen: break
print(mode,{k:round(v*1000) for k,v in seen.items()})
