#!/usr/bin/env python3
# mkicc.py: the images with colour profiles icc_test.b reads (iccp3.png,
# iccp3.webp: Display P3, a parametric curve; iccadobe.jpg: Adobe RGB, a
# gamma; iccsrgb.png; iccinks.jpg: four inks, by tables), and on standard
# output what LittleCMS (PIL's ImageCms) makes of every colour of six
# levels under each, of four levels for the inks.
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

# a made-up press: what each ink takes of the light in three bands, dots
# over one another by Neugebauer's rule
def inks():
    G, white = 9, (.9642, 1, .8249)
    f = lambda t: t**(1/3) if t > (6/29)**3 else t*841/108 + 4/29
    lin = lambda v: v/12.92 if v <= .04045 else ((v + .055)/1.055)**2.4
    ink = [[lin(v) for v in c] for c in ((0, .62, .87), (.86, .05, .52), (.98, .91, .05), (.12, .11, .11))]
    M = ((.4360747, .3850649, .1430804), (.2225045, .7168786, .0606169), (.0139322, .0971045, .7141733))
    lut = b''
    for i in range(G**4):
        dots = [i//G**(3-k) % G/(G-1) for k in range(4)]
        rgb = [1, 1, 1]
        for d, c in zip(dots, ink):
            rgb = [v*(1 - d + d*w) for v, w in zip(rgb, c)]
        x, y, z = (f(sum(a*b for a, b in zip(r, rgb))/w) for r, w in zip(M, white))
        lab = 116*y - 16, 500*(x - y), 200*(y - z)
        lut += struct.pack('>3H', *(max(0, min(65535, round(v))) for v in (lab[0]*652.8, (lab[1] + 128)*256, (lab[2] + 128)*256)))
    line = struct.pack('>2H', 0, 65535)
    dot = struct.pack('>17H', *(round(65535*(i/16)**.85) for i in range(17)))
    a2b = b'mft2\0\0\0\0' + bytes([4, 3, G, 0]) + b''.join(map(s15, (1, 0, 0, 0, 1, 0, 0, 0, 1))) + struct.pack('>2H', 17, 2) + dot*4 + lut + line*3
    tags = [(b'A2B0', a2b), (b'wtpt', xyz(white)), (b'desc', b'desc\0\0\0\0' + struct.pack('>I', 5) + b'test\0' + bytes(78)), (b'cprt', b'text\0\0\0\0none\0')]
    o, table, body = 132 + 12*len(tags), b'', b''
    for n, d in tags:
        d += bytes(-len(d) % 4)
        table += struct.pack('>4sII', n, o + len(body), len(d))
        body += d
    h = bytearray(128)
    h[8:12] = b'\x02\x20\0\0'
    h[12:24] = b'prtrCMYKLab '
    h[24:36] = struct.pack('>6H', 2026, 1, 1, 0, 0, 0)
    h[36:40] = b'acsp'
    h[68:80] = b''.join(map(s15, white))
    r = bytes(h) + struct.pack('>I', len(tags)) + table + body
    return struct.pack('>I', len(r)) + r[4:]

p = inks()
W = [0, 70, 160, 255]
im = Image.new('CMYK', (256, 1))
im.putdata([(W[i//64], W[i//16 % 4], W[i//4 % 4], W[i % 4]) for i in range(256)])
o = ImageCms.profileToProfile(im, ImageCms.ImageCmsProfile(io.BytesIO(p)), srgb, renderingIntent=1, outputMode='RGB')
Image.new('CMYK', (16, 16), (200, 40, 10, 20)).save(HERE + '/iccinks.jpg', icc_profile=p, quality=100)
one = ImageCms.profileToProfile(Image.new('CMYK', (1, 1), (200, 40, 10, 20)), ImageCms.ImageCmsProfile(io.BytesIO(p)), srgb, renderingIntent=1, outputMode='RGB')
print('INKS', one.getpixel((0, 0)))
for x in range(256):
    print('%d,%d,%d' % o.getpixel((x, 0)))
