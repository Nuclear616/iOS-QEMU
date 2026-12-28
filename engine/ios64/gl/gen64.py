"""gen64.py: which GL functions iOS 11's dispatch table has, with their prototypes and the bridge's numbers -> glengine64-table.h"""
import re,json,sys
import os; I=os.environ['ANGLE_INCLUDE']+'/'; Q=os.environ['QEMU_SOURCE']+'/'; H=os.path.dirname(os.path.abspath(__file__))+'/'
P={}
for f in ('GLES2/gl2.h','GLES2/gl2ext.h','GLES3/gl3.h','GLES3/gl31.h','GLES/gl.h','GLES/glext.h'):
    t=re.sub(r'/\*.*?\*/','',open(I+f).read(),flags=re.S)
    for r,n,a in re.findall(r'GL_API(?:CALL)?\s+([^;()]*?)\s*GL_APIENTRY\s+(gl\w+)\s*\(([^;]*?)\)\s*;',t): P.setdefault(n,(r.strip(),[x.strip() for x in a.split(',') if x.strip() not in('','void')]))
N={}
for n,fld,i,c,fl in re.findall(r'^GLES_FN\((\w+),\s*(\w+),\s*(\d+),\s*(\w+),\s*([^)]*)\)',open(Q+'include/hw/arm/guest-services/gles-names.h').read(),re.M): N[n]=(int(i),c,fl)
def kind(a):
    if '*' in a: return 'p'
    t=re.sub(r'\b(const|struct)\b','',a).split()[0]
    k={'GLenum':'i','GLuint':'i','GLint':'i','GLsizei':'i','GLbitfield':'i','GLfixed':'i','GLclampx':'i','GLboolean':'b','GLubyte':'b','GLbyte':'c','GLshort':'s','GLfloat':'f','GLclampf':'f','GLintptr':'l','GLsizeiptr':'l','GLsizeiptrOES':'l','GLintptrOES':'l','GLsync':'p','GLuint64':'l','GLint64':'l','GLeglImageOES':'p','GLeglImage':'p'}
    return k[t]
SUF=('','OES','EXT','APPLE','ARB','KHR','NV','ANGLE','IMG','CHROMIUM')
def look(d,n):
    if n in d: return d[n]
    b=re.sub('(OES|EXT|APPLE|ARB|KHR|NV|ANGLE|IMG)$','',n)
    for s in SUF:
        if b+s in d: return d[b+s]
D={k.lstrip('_'):v for k,v in json.load(open(H+'gl-offsets.json')).items() if v is not None}
by={}
for n,o in D.items(): by.setdefault(o,[]).append(n)
CT={'i':'u32','b':'u8','c':'signed char','s':'short','f':'float','l':'i64','p':'const void *'}
def w32(k,a): return {'i':a,'b':a,'c':f'(u32)(i32){a}','s':f'(u32)(i32){a}','f':f'F({a})'}[k]
def w64(k,a): return {'l':f'(u64){a}','p':f'(u64){a}'}.get(k) or w32(k,a)
NOOP={'glLabelObjectEXT','glGetObjectLabelEXT','glInsertEventMarkerEXT','glPushGroupMarkerEXT','glPopGroupMarkerEXT','glHint'}-{'glHint'}
def main(out):
    L=['/* Made by glengine64.py: iOS 11.4.1\'s table of GL functions (offset, name) with the bridge\'s numbers. */',
       'static i64 n_unknown(GC *g) { return missing(g, "a GL function without a name"); }','static i64 n_nothing(GC *g) { return 0; }']
    T=[]; ids={}; miss=[]
    for n,(i,c,f) in N.items(): ids[n]=i
    for o in sorted(by):
        names=by[o]; p=i=None
        for n in names: p=p or look(P,n); i=i or look(N,n)
        nm=names[0]
        for n in dict.fromkeys(names+[re.sub('(OES|EXT|APPLE)$','',n) for n in names if re.sub('(OES|EXT|APPLE)$','',n) not in D]): L.append(f'#define AT_{n} {(o-0x28)//8}')
        if nm in NOOP: T.append((o,'n_nothing')); continue
        if nm in ('glTestObjectAPPLE','glFinishObjectAPPLE'): p=('GLboolean' if 'Test' in nm else 'void',['GLenum object','GLuint name'])
        if nm=='glGetTexImage': p=('void',['GLenum','GLint','GLenum','GLenum','void *'])
        if not p or not i or i[1]=='NA' or int(i[1])!=len(p[1]):
            miss.append(nm); L.append(f'static i64 n_{nm}(GC *g) {{ return missing(g, "{nm}"); }}'); T.append((o,'n_'+nm)); continue
        ks=[kind(a) for a in p[1]]; r=p[0]; args=''.join(f', {CT[k]}{"" if CT[k].endswith("*") else " "}a{j}' for j,k in enumerate(ks))
        id_,c,fl=i
        if 'GLES_F_BATCH' in fl and r=='void' and not set(ks)&{'l','p'}:
            b=f'u32 *q = Q(g, {id_}, {len(ks)}); ' + ' '.join(f'q[{j}] = {w32(k,"a%d"%j)};' for j,k in enumerate(ks))
            L.append(f'static void t_{nm}(GC *g{args}) {{ {b} }}' if ks else f'static void t_{nm}(GC *g) {{ Q(g, {id_}, 0); }}')
        else:
            v=[w64(k,'a%d'%j) for j,k in enumerate(ks)]; fn,w=('T6',6) if len(ks)<=6 else ('T12',12); v+=['0']*(w-len(v))
            call=f'{fn}({id_} | {len(ks)}ul << 32, g, {", ".join(v)})'
            if r=='void': rt,b='void',call+';'
            elif '*' in r or r=='GLsync': rt,b='void *',f'return (void *)P({call});'
            elif r=='GLboolean': rt,b='u8',f'return P({call}) != 0;'
            else: rt='u32'; b=f'return {call};' if nm in('glGetAttribLocation','glGetUniformLocation','glGetFragDataLocation') else f'return P({call});'
            L.append(f'static {rt}{"" if rt.endswith("*") else " "}t_{nm}(GC *g{args}) {{ {b} }}')
        T.append((o,'t_'+nm))
    for n in ('glActiveTexture','glBindTexture','glDeleteTextures','glGetIntegerv','glGetFloatv','glFinish','glGetBufferParameteriv','glMapBuffer','glMapBufferRange','glDeleteBuffers','glTexStorage2DEXT'):
        L.append(f'#define ID_{n} {look(N,n)[0]}')
    L.append('static void fill_table(void **t)\n{'); L+= [f'    t[{(o-0x28)//8}] = (void *){f};' for o,f in T]; L.append('}')
    open(out,'w').write('\n'.join(L)+'\n'); print(len(T),'functions;',len(miss),'missing:',' '.join(miss))
if __name__=='__main__': main(sys.argv[1])
