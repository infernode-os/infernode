#!/usr/bin/env python3
# mkicc.py: the images with colour profiles icc_test.b reads (iccp3.png,
# iccp3.webp: Display P3, a parametric curve; iccadobe.jpg: Adobe RGB, a
# gamma; iccsrgb.png), and on standard output what LittleCMS (PIL's
# ImageCms) makes of every colour of six levels under each.
import io, os, struct
from PIL import Image, ImageCms

HERE = os.path.dirname(os.path.abspath(__file__))

def s15(v): return struct.pack('>i', round(v*65536))
def xyz(v): return b'XYZ \0\0\0\0' + b''.join(map(s15, v))

def profile(prim, trc):
    white = (.9642, 1, .8249)
    tags = [(b'rXYZ', xyz(prim[0])), (b'gXYZ', xyz(prim[1])), (b'bXYZ', xyz(prim[2])),
        (b'rTRC', trc), (b'gTRC', trc), (b'bTRC', trc), (b'wtpt', xyz(white)),
        (b'desc', b'desc\0\0\0\0' + struct.pack('>I', 5) + b'test\0' + bytes(78)),
        (b'cprt', b'text\0\0\0\0none\0')]
    o, table, body = 132 + 12*len(tags), b'', b''
    for n, d in tags:
        d += bytes(-len(d) % 4)
        table += struct.pack('>4sII', n, o + len(body), len(d))
        body += d
    h = bytearray(128)
    h[8:12] = b'\x02\x20\0\0'
    h[12:24] = b'mntrRGB XYZ '
    h[24:36] = struct.pack('>6H', 2026, 1, 1, 0, 0, 0)
    h[36:40] = b'acsp'
    h[68:80] = b''.join(map(s15, white))
    r = bytes(h) + struct.pack('>I', len(tags)) + table + body
    return struct.pack('>I', len(r)) + r[4:]

para = b'para\0\0\0\0' + struct.pack('>HH', 3, 0) + s15(2.4) + s15(1/1.055) + s15(.055/1.055) + s15(1/12.92) + s15(.04045)
gamma = b'curv\0\0\0\0' + struct.pack('>IH', 1, 563) + b'\0\0'
P3 = profile([(.51512, .2412, -.00105), (.29198, .69225, .04189), (.15710, .06657, .78407)], para)
ADOBE = profile([(.60974, .31111, .01947), (.20528, .62567, .06087), (.14919, .06322, .74457)], gamma)

V = [0, 40, 128, 153, 200, 255]
im = Image.new('RGB', (216, 1))
im.putdata([(V[i//36], V[i//6 % 6], V[i % 6]) for i in range(216)])
srgb = ImageCms.createProfile('sRGB')
im.save(HERE + '/iccp3.png', icc_profile=P3)
im.save(HERE + '/iccp3.webp', icc_profile=P3)
im.save(HERE + '/iccadobe.jpg', icc_profile=ADOBE)
im.save(HERE + '/iccsrgb.png', icc_profile=ImageCms.ImageCmsProfile(srgb).tobytes())
for name, p in (('P3', P3), ('ADOBE', ADOBE)):
    o = ImageCms.profileToProfile(im, ImageCms.ImageCmsProfile(io.BytesIO(p)), srgb, renderingIntent=1)
    print(name)
    for x in range(216):
        print('%d,%d,%d' % o.getpixel((x, 0)))
