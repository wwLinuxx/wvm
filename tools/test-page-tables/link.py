# link.py OBJECT OUTPUT : a flat image of one x86-64 ELF object, at the address kernel.c expects. There is no ELF linker on a Mac.
import struct,sys
d=open(sys.argv[1],'rb').read(); V=0xffffffff80100000
shoff=struct.unpack_from('<Q',d,40)[0]; n=struct.unpack_from('<H',d,60)[0]
S=[struct.unpack_from('<IIQQQQIIQQ',d,shoff+64*i) for i in range(n)]
at={}; out=bytearray()
order=[i for i,s in enumerate(S) if s[2]&2 and s[2]&4]+[i for i,s in enumerate(S) if s[2]&2 and not s[2]&4]
for i in order:
    s=S[i]
    while len(out)%max(16,s[8]): out.append(0)
    at[i]=len(out); out+= bytes(s[5]) if s[1]==8 else d[s[4]:s[4]+s[5]]
sy=[i for i,s in enumerate(S) if s[1]==2][0]; so=S[sy][4]
sym=lambda k: struct.unpack_from('<IBBHQQ',d,so+24*k)
for s in S:
    if s[1]!=4 or s[7] not in at: continue
    for o in range(s[4],s[4]+s[5],24):
        off,info,add=struct.unpack_from('<QQq',d,o); t=info&0xffffffff; y=sym(info>>32); assert y[3] in at,(y,info>>32)
        val=V+at[y[3]]+y[4]+add; p=at[s[7]]+off
        if t in(2,4): struct.pack_into('<i',out,p,val-(V+p))
        elif t==1: struct.pack_into('<Q',out,p,val&(2**64-1))
        elif t==11: struct.pack_into('<I',out,p,val&0xffffffff)
        else: sys.exit('reloc %d'%t)
open(sys.argv[2],'wb').write(out); print(len(out))
