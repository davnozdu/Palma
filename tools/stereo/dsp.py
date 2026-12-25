import math
R=48000
def norm(b0,b1,b2,a0,a1,a2): return [b0/a0,b1/a0,b2/a0,a1/a0,a2/a0]
def w(f,q): x=2*math.pi*f/R; return math.cos(x),math.sin(x)/(2*q)
def peak(f,q,g): c,al=w(f,q); A=10**(g/40); return norm(1+al*A,-2*c,1-al*A,1+al/A,-2*c,1-al/A)
def hp(f,q=.707): c,al=w(f,q); return norm((1+c)/2,-(1+c),(1+c)/2,1+al,-2*c,1-al)
def lp(f,q=.707): c,al=w(f,q); return norm((1-c)/2,1-c,(1-c)/2,1+al,-2*c,1-al)
def hs(f,g,s=.707):
    A=10**(g/40); c,al=w(f,s); k=2*math.sqrt(A)*al
    return norm(A*((A+1)+(A-1)*c+k),-2*A*((A-1)+(A+1)*c),A*((A+1)+(A-1)*c-k),(A+1)-(A-1)*c+k,2*((A-1)-(A+1)*c),(A+1)-(A-1)*c-k)
def ls(f,g,s=.707):
    A=10**(g/40); c,al=w(f,s); k=2*math.sqrt(A)*al
    return norm(A*((A+1)-(A-1)*c+k),2*A*((A-1)-(A+1)*c),A*((A+1)-(A-1)*c-k),(A+1)+(A-1)*c+k,-2*((A-1)+(A+1)*c),(A+1)+(A-1)*c-k)
def bp(f,q): c,al=w(f,q); return norm(al,0,-al,1+al,-2*c,1-al)
FLAT=[1,0,0,0,0]
def q(c): return [int(round(v*(1<<28)))&0x3FFFFFFF for v in c]
def resp(bs,f):
    import cmath
    z=cmath.exp(-2j*math.pi*f/R); h=1
    for b in bs: h*=(b[0]+b[1]*z+b[2]*z*z)/(1+b[3]*z+b[4]*z*z)
    return 20*math.log10(abs(h))
def sh(iir,bs):
    bs=bs+[FLAT]*(5-len(bs)); o=[]
    for i,b in enumerate(bs,1): o.append('./mixarr "IIR%d Band%d" %s'%(iir,i,' '.join(map(str,q(b))))); o.append('m "IIR%d Enable Band%d" 1'%(iir,i))
    return '\n'.join(o)
