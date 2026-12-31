"""dsc.py syms <image regex> <symbol regex> | dis <image regex> <symbol regex> [n]: look into the shared cache of iOS 11 (or 12 and 13 with IOS=12, IOS=13, IOS=14)"""
import sys, struct, mmap, re, bisect
import os; P=os.environ['IOS%s_CACHE'%os.environ.get('IOS','11')]   # dyld_shared_cache_arm64 of iOS 11.4.1 or 12.5.8 for the iPhone6,1, 13.7 or 14.8 for the iPhone8,4
f=open(P,'rb'); M=mmap.mmap(f.fileno(),0,prot=mmap.PROT_READ)
mo,mc,io,ic=struct.unpack_from('<IIII',M,16)
maps=[struct.unpack_from('<QQQ',M,mo+32*i) for i in range(mc)]
def off(a):
    for ad,sz,fo in maps:
        if ad<=a<ad+sz: return a-ad+fo
def cstr(o): e=M.find(b'\0',o); return M[o:e].decode('utf8','replace')
imgs=[]
for i in range(ic):
    a,_,_,po,_=struct.unpack_from('<QQQII',M,io+32*i); imgs.append((a,cstr(po)))
lso,lss=struct.unpack_from('<QQ',M,72)
no,nc,so,ss,eo,ec=struct.unpack_from('<IIIIII',M,lso)
def image(rx): return [(a,n) for a,n in imgs if re.search(rx,n)]
def segs(a):
    o=off(a); n=struct.unpack_from('<I',M,o+16)[0]; p=o+32; L=[]; st=None
    for _ in range(n):
        c,s=struct.unpack_from('<II',M,p)
        if c==0x19: L.append((M[p+8:p+24].rstrip(b'\0').decode(),)+struct.unpack_from('<QQQQ',M,p+24))
        if c==2: st=struct.unpack_from('<IIII',M,p+8)
        p+=s
    return L,st
def syms(a,sys_local=True):
    L,st=segs(a); r=[]
    sy,n,sr,_=st
    for i in range(n):
        x,t,s,d,v=struct.unpack_from('<IBBHQ',M,sy+16*i)
        if t&0xe==0xe and v: r.append((v,cstr(sr+x)))
    o=off(a)
    for i in range(ec):
        dy,st0,cnt=struct.unpack_from('<III',M,lso+eo+12*i)
        if dy==o:
            for k in range(st0,st0+cnt):
                x,t,s,d,v=struct.unpack_from('<IBBHQ',M,lso+no+16*k)
                if v: r.append((v,cstr(lso+so+x)))
    return sorted(set(r))
def dis(a,n=80,names={}):
    import capstone
    md=capstone.Cs(capstone.CS_ARCH_ARM64,0); o=off(a)
    for i in md.disasm(M[o:o+4*n],a):
        t=''
        if i.mnemonic in('bl','b') and i.op_str.startswith('#'): t='  ; '+names.get(int(i.op_str[1:],16),'')
        yield f'{i.address:x} {i.mnemonic} {i.op_str}{t}'
if __name__=='__main__':
    m=sys.argv[1]
    for a,n in image(sys.argv[2]):
        S=syms(a); d=dict(S)
        if m=='syms':
            for v,s in S:
                if re.search(sys.argv[3],s): print(hex(v),s)
        else:
            V=[v for v,_ in S]
            for v,s in S:
                if re.search(sys.argv[3],s):
                    e=V[bisect.bisect_right(V,v)] if bisect.bisect_right(V,v)<len(V) else v+400
                    print('==',s,n); print('\n'.join(dis(v,min(int(sys.argv[4]) if len(sys.argv)>4 else 80,(e-v)//4),d)))
