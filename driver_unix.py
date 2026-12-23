# driver.jl for macOS and Linux
import os, pty, re, time, threading, fcntl, termios, struct, sys
log=os.path.abspath("host.log"); open(log,"w").close(); os.environ["TRIAL_LOG"]=log; os.environ["TERM"]="xterm-256color"
cons={}
def console(name,args):
    pid,fd=pty.fork()
    if pid==0: os.execvp("julia",["julia","--startup-file=no"]+args)
    fcntl.ioctl(fd,termios.TIOCSWINSZ,struct.pack("HHHH",30,100,0,0)); out=[]
    def rd():
        while True:
            try: d=os.read(fd,65536)
            except OSError: return
            if not d: return
            out.append(d)
    threading.Thread(target=rd,daemon=True).start(); cons[name]=(fd,out)
console("A",["-t4,1","host2.jl"]); time.sleep(1); console("B",["relay.jl","B"]); console("C",["relay.jl","C"])
seen=0; end=time.time()+100
while time.time()<end:
    t=open(log).read(); ls=t.split("\n")[:-1]
    for x in ls[seen:]:
        m=re.match(r"KEYS (\w) (.*)$",x)
        if m: os.write(cons[m[1]][0],m[2].encode().decode("unicode_escape").encode())
        m=re.match(r"SIZE (\w) (\d+) (\d+)$",x)
        if m: fcntl.ioctl(cons[m[1]][0],termios.TIOCSWINSZ,struct.pack("HHHH",int(m[2]),int(m[3]),0,0))
        m=re.match(r"DO loop (\d+)",x)
        if m: time.sleep(1.5); os.kill(int(m[1]),2)
    seen=len(ls)
    if "HOST DONE" in t: break
    time.sleep(.1)
time.sleep(1); print("==== LOG\n"+open(log).read())
for c in "ABC": print("==== SHOWN IN "+c); print(repr(b"".join(cons[c][1])))
sys.stdout.flush(); os._exit(0)
