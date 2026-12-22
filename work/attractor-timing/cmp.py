import subprocess,serve_pages,sys
from PIL import Image,ImageChops
import numpy as np
a,_=serve_pages.start('page');b,_=serve_pages.start('page2')
ns=[int(x) for x in sys.argv[1:]]
ps=[subprocess.Popen(['timeout','110','node','cmp.cjs',a,b,str(n),str(n)]) for n in ns];[p.wait() for p in ps]
for n in ns:
  for k in range(2):
    x,y=[np.asarray(Image.open(f'cmp-{n}-{i}-{k}.png').convert('RGB')).astype(int) for i in (0,1)]
    d=abs(x-y).max(2); print(n,k,'size',d.shape,'differ',(d>0).sum(),'more than 2',(d>2).sum(),'largest',d.max(),'drawn',(abs(x-x[-1,-1]).max(2)>8).sum())
