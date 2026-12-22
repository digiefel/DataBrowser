import sys; from PIL import Image,ImageChops
n=sys.argv[1]; a,b=[Image.open(f'cmp-{n}-{i}-0.png').convert('RGB') for i in (0,1)]
d=ImageChops.difference(a,b).point(lambda v:min(255,v*2)); W,H=a.size
o=Image.new('RGB',(2*W,2*H)); o.paste(a,(0,0));o.paste(b,(W,0));o.paste(d,(0,H)); x,y=W//2-20,H//4; box=(x,y,x+90,y+130)
for i,q in enumerate((a,b)): o.paste(q.crop(box).resize((450,650),0),(W+i*450,H))
o.save('d.png')
