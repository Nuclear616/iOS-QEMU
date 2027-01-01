"""dsc16.py syms <image rx> <symbol rx> | dis <image rx> <address or symbol rx> [n]: looks into iOS 16's shared cache (or that of 15 with IOS=15), which is in several files"""
import sys, struct, mmap, re, os, glob
D=os.path.join(os.environ['IOS%s_CACHE'%(15 if os.environ.get('IOS')=='15' else 16)],'dyld_shared_cache_arm64')   # the folder with the files of iOS 16.6 for the iPhone10,4, or 15.8.8 for the iPhone8,4, from "VirtualPhoneTest cache"
class F:
    def __init__(s,p): f=open(p,'rb'); s.p=p; s.M=mmap.mmap(f.fileno(),0,prot=mmap.PROT_READ); mo,mc=struct.unpack_from('<II',s.M,16); s.maps=[struct.unpack_from('<QQQ',s.M,mo+32*i) for i in range(mc)]
main=F(D); subs=[F(p) for p in sorted(glob.glob(D+'.[0-9]*'))]; allf=[main]+subs; symf=F(D+'.symbols')
R=sorted((a,a+n,fo,f) for f in allf for a,n,fo in f.maps)
def at(a):
    for lo,hi,fo,f in R:
        if lo<=a<hi: return f,a-lo+fo
def rd(a,n): f,o=at(a); return f.M[o:o+n]
def cs(a): f,o=at(a); e=f.M.find(b'\0',o); return f.M[o:e].decode('utf8','replace')
M=main.M; io,ic=struct.unpack_from('<II',M,0x1c0); 
if not ic: io,ic=struct.unpack_from('<II',M,24)
imgs=[]
for i in range(ic):
    a,_,_,po,_=struct.unpack_from('<QQQII',M,io+32*i); e=M.find(b'\0',po); imgs.append((a,M[po:e].decode()))
base=min(r[0] for r in R)
def image(rx): return [(a,n) for a,n in imgs if re.search(rx,n)]
def segs(a):
    n,=struct.unpack('<I',rd(a+16,4)); sz,=struct.unpack('<I',rd(a+20,4)); h=rd(a,32+sz); p=32; L=[]; st=None; secs=[]
    for _ in range(n):
        c,s=struct.unpack_from('<II',h,p)
        if c==0x19:
            L.append((h[p+8:p+24].rstrip(b'\0').decode(),)+struct.unpack_from('<QQQQ',h,p+24)); ns,=struct.unpack_from('<I',h,p+64)
            for i in range(ns): q=p+72+80*i; secs.append((h[q+16:q+32].rstrip(b'\0').decode(),h[q:q+16].rstrip(b'\0').decode())+struct.unpack_from('<QQ',h,q+32))
        if c==2: st=struct.unpack_from('<IIII',h,p+8)
        p+=s
    return L,st,secs
S=symf.M; lso,lss=struct.unpack_from('<QQ',S,72); no,nc,so,ss,eo,ec=struct.unpack_from('<IIIIII',S,lso)
def syms(a):
    r=[]; L,st,_=segs(a); le=[x for x in L if x[0]=='__LINKEDIT'][0]; f,o=at(le[1]); d=o-le[3]
    sy,n,sr,_=st
    for i in range(n):
        x,t,s,_,v=struct.unpack_from('<IBBHQ',f.M,sy+d+16*i)
        if t&0xe==0xe and v: e=f.M.find(b'\0',sr+d+x); r.append((v,f.M[sr+d+x:e].decode('latin1')))
    for i in range(ec):
        dy,s0,cnt=struct.unpack_from('<QII',S,lso+eo+16*i)
        if dy==a-base:
            for k in range(s0,s0+cnt):
                x,t,s,_,v=struct.unpack_from('<IBBHQ',S,lso+no+16*k)
                if v: e=S.find(b'\0',lso+so+x); r.append((v,S[lso+so+x:e].decode('latin1')))
    return sorted(set(r))
def dis(a,n,names={}):
    import capstone; c=capstone.Cs(capstone.CS_ARCH_ARM64,capstone.CS_MODE_ARM); page={}
    for i in c.disasm(bytes(rd(a,4*n)),a):
        x=''
        m=re.match(r'(x\d+), #0x([0-9a-f]+)$',i.op_str)
        if i.mnemonic=='adrp' and m: page[m[1]]=int(m[2],16)
        m=re.match(r'\w+, (?:\[)?(x\d+), #0x([0-9a-f]+)\]?$',i.op_str)
        if m and m[1] in page and i.mnemonic in('add','ldr','ldrb','ldrsw'):
            t=page[m[1]]+int(m[2],16); x=' ; '+hex(t)
            try:
                s=cs(t)
                if 3<len(s)<200 and s.isprintable(): x+=' '+repr(s[:80])
            except Exception: pass
        m=re.search(r'#0x([0-9a-f]{9,})$',i.op_str)
        if m and int(m[1],16) in names: x=' ; '+names[int(m[1],16)][:90]
        print(hex(i.address),i.mnemonic,i.op_str+x)
if __name__=='__main__':
    c=sys.argv[1]
    if c=='syms':
        for a,n in image(sys.argv[2]):
            print('##',hex(a),n)
            for v,s in syms(a):
                if re.search(sys.argv[3],s): print(hex(v),s)
    if c=='dis':
        a,n=image(sys.argv[2])[0]; N={v:s for v,s in syms(a)}
        for v,s in sorted(N.items()):
            if (hex(v)==sys.argv[3] or (sys.argv[3][:2]!='0x' and re.search(sys.argv[3],s))): print('==',s); dis(v,int(sys.argv[4]) if len(sys.argv)>4 else 60,N); break
        else: dis(int(sys.argv[3],16),int(sys.argv[4]),N)
