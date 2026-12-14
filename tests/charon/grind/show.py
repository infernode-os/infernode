# show.py OUTDIR TEST OUT.png: the test's and reference's pictures side by
# side, cropped to where they differ (with a margin), differences in a third panel
import sys, re
from PIL import Image, ImageChops
out, test, dst = sys.argv[1:4]
html = open(out + '/index.html').read()
i = html.find(test)
if i < 0:
    sys.exit(0)  # it passed: wptrun's page lists only failures
a, b = re.findall(r'png/\d+-\d+\.png', html[i:i+4000])[:2]
A = Image.open(out + '/' + a).convert('RGB'); B = Image.open(out + '/' + b).convert('RGB')
d = ImageChops.difference(A, B)
bb = d.getbbox() or (0, 0, 50, 50)
m = int(sys.argv[4]) if len(sys.argv) > 4 else 20
bb = (max(0, bb[0]-m), max(0, bb[1]-m), min(A.width, bb[2]+m), min(A.height, bb[3]+m))
print('diff box', d.getbbox())
ca, cb, cd = A.crop(bb), B.crop(bb), d.crop(bb).point(lambda v: 255 if v else 0)
w, h = ca.size
s = max(1, min(4, 1200 // (3*w+20)))
c = Image.new('RGB', (3*w+20, h), 'white')
c.paste(ca, (0, 0)); c.paste(cb, (w+10, 0)); c.paste(cd, (2*w+20, 0))
c.resize((c.width*s, c.height*s), Image.NEAREST).save(dst)
