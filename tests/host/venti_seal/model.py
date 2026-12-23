#!/usr/bin/env python3
# The known answers of tests/venti_seal_test.b: a sealed venti block made
# from the description in venti(2), with Python's hashlib and cryptography
import hmac,hashlib
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
H=lambda k,d:hmac.new(k,d,hashlib.sha384).digest()
def seal(K,t,p):
    m,e,i=[H(K,b"infernode venti seal 1 "+x) for x in(b"mac",b"enc",b"id")]
    siv=H(m,bytes([t])+p)[:32]; kn=H(e,siv)
    hd=b"vseal1\xf5\n"+i[:16]+siv
    return hd+AESGCM(kn[:32]).encrypt(kn[32:44],p,hd+bytes([t]))
K=bytes(range(32))
print(seal(K,13,b"hello, venti").hex()); print(seal(K,1,b"x").hex())
print(hashlib.sha384(seal(K,13,bytes(i*7&255 for i in range(8192)))).hexdigest())
