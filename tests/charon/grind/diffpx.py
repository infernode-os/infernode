# diffpx.py N: where the last test one.sh rendered differs from its
# reference: the first N runs of pixels, with the colours of each
import sys
from PIL import Image, ImageChops
a=Image.open('tmp/one/png/0-0.png').convert('RGB');b=Image.open('tmp/one/png/0-1.png').convert('RGB')
n=0
for y in range(a.height):
    x=0
    while x<a.width:
        p,q=a.getpixel((x,y)),b.getpixel((x,y))
        if p!=q:
            x0=x
            while x<a.width and a.getpixel((x,y))==p and b.getpixel((x,y))==q: x+=1
            print('y',y,'x',x0,'-',x,p,'ref',q); n+=1
            if n>int(sys.argv[1]): sys.exit()
        else: x+=1
