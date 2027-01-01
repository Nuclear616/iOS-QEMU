"""glblob.py: builds the GL plug-in (gl/glengine64.c) into the places of the cache's stock GLEngine -> gl/patch.json [[address, hex], ...]"""
import sys,subprocess,struct,json,re; sys.dont_write_bytecode=True
import os
IOS=int(os.environ.get('IOS','11'))
if IOS>=15: import dsc16 as dsc
else: import dsc
H=os.path.dirname(os.path.abspath(__file__))+'/'; G=os.environ.get('IOS%d_WORK'%IOS,'.')+'/'   # where the results go
# where the code and its variables go, and the end of the place for the code
X,END,BSS={11:(0x1a23da000,0x1a24a8000,0x1b33dbc30),12:(0x1a2462000,0x1a252b000,0x1ba60d6a8),13:(0x19af37000,0x19afe1000,0x1cd202dd8),14:(0x1b1d5b000,0x1b1e06000,0x1d215f378),15:(0x1c1400000,0x1c14ab000,0x1f52b2138),16:(0x1f6252000,0x1f62fe000,0x2140524b0)}[IOS]; ROOM=END-X
STUBS=[l.split() for l in open(H+'stubs.txt') if l.strip()]
s=['.section __TEXT,__text,regular,pure_instructions','.p2align 2']
def fn(n,b): s.extend([f'.globl _{n}',f'_{n}:']+b)
fn('trap6',['msr S3_3_C15_C2_0, x0','ret']); fn('trap12',['ldp x8, x9, [sp]','ldp x10, x11, [sp, #16]','ldp x12, x13, [sp, #32]','msr S3_3_C15_C2_0, x0','ret'])
fn('globals',['nop','nop','ret'])
for n,_ in STUBS+[['memset',''],['memcpy',''],['bzero','']]: fn(n,['nop','nop','nop'])
open(G+'stubs.s','w').write('\n'.join(s)+'\n')
def run(*a): r=subprocess.run(a,capture_output=True,text=True); (r.returncode or r.stderr) and print(r.stderr[:4000]); r.returncode and sys.exit(1)
C=['clang','-target','arm64-apple-ios11.0','-O2','-DIOS=%d'%IOS,'-ffreestanding','-fno-stack-protector','-fno-builtin','-fno-unwind-tables','-fno-asynchronous-unwind-tables','-Wall','-Wno-unused-function','-I',G]
run(*C,'-c',H+'glengine64.c','-o',G+'a.o'); run(*C,'-c',G+'stubs.s','-o',G+'b.o')
run('ld64.lld-18','-dylib','-arch','arm64','-platform_version','ios','11.0','11.0','-dead_strip','-exported_symbol','_my_*','-o',G+'gl.dylib',G+'a.o',G+'b.o')
d=open(G+'gl.dylib','rb').read(); n=struct.unpack_from('<I',d,16)[0]; p=32; secs=[]; sym={}
for _ in range(n):
    c,z=struct.unpack_from('<II',d,p)
    if c==0x19:
        sn=d[p+8:p+24].rstrip(b'\0').decode(); ns=struct.unpack_from('<I',d,p+64)[0]
        for i in range(ns):
            q=p+72+80*i; secs.append((sn,d[q:q+16].rstrip(b'\0').decode())+struct.unpack_from('<QQI',d,q+32))
    if c==2:
        so,ns,st,_=struct.unpack_from('<IIII',d,p+8)
        for i in range(ns):
            x,t,_,_,v=struct.unpack_from('<IBBHQ',d,so+16*i); e=d.index(b'\0',st+x); sym[d[st+x:e].decode()]=v
    p+=z
for x in secs: print(x[0],x[1],hex(x[2]),x[3])
assert all(x[0]=='__TEXT' for x in secs if x[3]),'data needs relocations'
T=[x for x in secs if x[3]]; lo=min(x[2] for x in T); hi=max(x[2]+x[3] for x in T); assert hi<ROOM; b=bytearray(d[lo:hi])   # __TEXT starts at file offset 0 = address 0
def adr(at,to,reg):
    pg=(to>>12)-(at>>12); assert -(1<<20)<=pg<(1<<20); return struct.pack('<II',0x90000000|(pg&3)<<29|(pg>>2&0x7ffff)<<5|reg, 0x91000000|(to&0xfff)<<10|reg<<5|reg)
def put(name,to,reg,last):
    o=sym['_'+name]; b[o-lo:o-lo+12]=adr(X+o,to,reg)+struct.pack('<I',last)
put('globals',BSS,0,0xd65f03c0)
def stock(img,name):
    for a,nm in dsc.image('/'+re.escape(img)+'$'):
        for v,s in dsc.syms(a):
            if s=='_'+name: return v
    raise SystemExit('not found '+name)
used=0
for n,img in STUBS+[['memset','libsystem_platform.dylib'],['memcpy','libsystem_platform.dylib'],['bzero','libsystem_platform.dylib']]:
    if '_'+n not in sym: continue
    put(n,stock(img,{'memset':'_platform_memset','memcpy':'_platform_memmove','bzero':'_platform_bzero'}.get(n,n)),16,0xd61f0200); used+=1
E=[[X+lo,b.hex()]]
a,_=dsc.image('GLEngine.bundle/GLEngine$')[0]; gli={s[1:]:v for v,s in dsc.syms(a) if s.startswith('_gli') and v>>32==1}
if IOS>=15: gli={n:v for n,v in gli.items() if a<=v<a+0xca000 and re.fullmatch(r'gli[A-Z]\w*',n)}
else: gli={n:gli[n] for n in ('gliInitializeLibrary','gliTerminateLibrary','gliGetVersion','gliChoosePixelFormat','gliDestroyPixelFormat','gliQueryRendererInfo','gliDestroyRendererInfo','gliCreateContext','gliCreateContextWithShared','gliDestroyContext','gliAttachDrawable','gliAttachDrawableWithOptions','gliSetInteger','gliGetInteger','gliGetAttribute','gliSetAttribute','gliCopyAttributes','gliGetMemoryAnnotationList','gliBindViewES','gliPresentViewES')}
for n in gli:
    to=X+sym.get('_my_'+n,sym['_my_gliNothing']); at=gli[n]; assert not X<=at<X+hi; E.append([at,struct.pack('<I',0x14000000|((to-at)>>2&0x3ffffff)).hex()])
def rd(a): return dsc.rd(a,4) if IOS>=15 else dsc.M[dsc.off(a):dsc.off(a)+4]
# -[EAGLSharegroup loadGLIPlugin:]: the group's common state without a GPU driver in it
at,was={11:(0x183f0e284,'e1030032'),12:(0x1840d529c,'e1030032'),13:(0x19b00f284,'21008052'),14:(0x1b1e171a0,'21008052'),15:(0x1c14bb414,'21008052'),16:(0x1d31d5168,'21008052')}[IOS]
E.append([at,'01008052']); assert rd(at)==bytes.fromhex(was)
json.dump(E,open(G+'patch.json','w')); print('code',hi-lo,'bytes at',hex(X+lo),'stubs',used,'entries',len(E)-1)
