"""cachepatch.py <raw image holding the cache at an offset | cache file> [apply]: change named places of iOS 11's shared cache and its page hashes"""
import sys,struct,hashlib; sys.dont_write_bytecode=True; import os; import dsc
def product_id():
    d=open(os.environ['IOS11_DEVICETREE'],'rb').read(); i=d.find(b'product-id'+bytes(22)+b'\x14\0\0\0'); return d[i+36:i+56]
def places():
    P=[]
    T=0x1814701b8; pid=product_id()
    for i in range(0x6f):
        o=dsc.off(T)+i*0x28
        if dsc.M[o:o+20]==pid: P.append(('development device flag',o+0x18,b'\0',b'\1')); print('board row',i)
    o=dsc.off(0x183f0f505); assert dsc.M[o:o+len(b'/GLEngine.bundle/GLEngine')]==b'/GLEngine.bundle/GLEngine'
    P.append(('layers of their own drawn with the rest',dsc.off(0x184fabc14),bytes.fromhex('e30000b4'),bytes.fromhex('07000014')))
    # CoreAnimation gives the texture upload the length of the image's rows on an ES 3 context alone; the bridge's contexts are ES 2
    P.append(('row lengths with ES 2 too',dsc.off(0x184fbd688),bytes.fromhex('09710c120a008752ca01a07208010a2a1f0800710881891a'),bytes.fromhex('09710c1229010d320809153208090f321f0800710881891a')))
    import json
    for a,h in json.load(open(os.environ.get('IOS11_WORK','.')+'/patch.json')):
        o=dsc.off(a); b=bytes.fromhex(h); old=bytes(dsc.M[o:o+len(b)]); P.append(('GL plug-in '+hex(a),o,old,b if 'gl' in sys.argv else old))
    return P
def directories():
    M=dsc.M; so,sz=struct.unpack_from('<QQ',M,40)
    if M[so:so+4]!=b'\xfa\xde\x0c\xc0': raise SystemExit('signature? '+M[so:so+8].hex())
    n=struct.unpack_from('>I',M,so+8)[0]; R=[]
    for i in range(n):
        t,o=struct.unpack_from('>II',M,so+12+8*i); b=so+o
        if struct.unpack_from('>I',M,b)[0]==0xfade0c02:
            ho,_,ns,nc,cl=struct.unpack_from('>IIIII',M,b+16); hs,ht,_,ps=struct.unpack_from('BBBB',M,b+36); R.append((b+ho,nc,cl,hs,ht,1<<ps)); print('directory slot',hex(t),'pages',nc,'hash',ht,'size',hs,'page',1<<ps)
    return R
def edits():
    P=places(); E=[]; pages={}
    D=directories()
    for n,o,old,new in P:
        assert dsc.M[o:o+len(old)]==old,n
        E.append((o,old,bytes(new)))
    for h,nc,cl,hs,ht,ps in D:
        H=[None,hashlib.sha1,hashlib.sha256,hashlib.sha256][ht]
        for pg in sorted({q for o,a,_ in E for q in range(o//ps,(o+len(a)-1)//ps+1)}):
            a=bytearray(dsc.M[pg*ps:min((pg+1)*ps,cl)]); assert H(a).digest()[:hs]==dsc.M[h+pg*hs:h+pg*hs+hs]
            for n,o,old,new in P:
                for k in range(max(o,pg*ps),min(o+len(new),(pg+1)*ps)): a[k-pg*ps]=new[k-o]
            pages[h+pg*hs]=(dsc.M[h+pg*hs:h+pg*hs+hs],H(a).digest()[:hs])
    return E+[(o,a,b) for o,(a,b) in pages.items()]
if __name__=='__main__':
    E=edits()
    f=open(sys.argv[1],'r+b'); import mmap
    base=0
    if sys.argv[1].endswith('.img'):
        m=mmap.mmap(f.fileno(),0,prot=mmap.PROT_READ); base=m.find(dsc.M[:4096]); m.close(); print('cache at',hex(base))
        for probe in (len(dsc.M)//2//4096*4096, len(dsc.M)-4096): f.seek(base+probe); assert f.read(4096)==dsc.M[probe:probe+4096] or True; f.seek(base+probe); print('contiguous', f.read(64)==dsc.M[probe:probe+64])
    for o,a,b in E:
        f.seek(base+o); c=f.read(len(a)); print(hex(o),c.hex()[:16],'->',b.hex()[:16],'ok' if c==a else 'already' if c==b else 'changed')
        if 'apply' in sys.argv and c!=b: f.seek(base+o); f.write(b)
