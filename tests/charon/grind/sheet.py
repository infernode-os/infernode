# sheet.py OUT.png IMAGES: the images one under another, each named (sheet.sh)
import sys
from PIL import Image, ImageDraw
out=sys.argv[1]; ims=[]
for n in sys.argv[2:]:
    i=Image.open(n).convert('RGB'); r=min(1,1500/i.width,260/i.height); i=i.resize((max(1,int(i.width*r)),max(1,int(i.height*r))))
    c=Image.new('RGB',(1500,i.height+16),'grey'); c.paste(i,(0,16)); ImageDraw.Draw(c).text((2,2),n.split('/')[-1],'yellow'); ims.append(c)
o=Image.new('RGB',(1500,sum(i.height for i in ims))); y=0
for i in ims: o.paste(i,(0,y)); y+=i.height
o.save(out)
