// The icon of WVM: Windows (dark plate with the letters), WVM (blue plate) and the Mac (glass plate), drawn with light.
// scene 0 is the icon; scene 1 is a simpler drawing for 16 and 32 pixels. Build it with tools/make-icon.sh
#include <metal_stdlib>
using namespace metal;
struct P { uint scene, size, spp, pass; float4 k; };
struct Rng { uint s; float next() { s = s*747796405u+2891336453u; uint w=((s>>((s>>28u)+4u))^s)*277803737u; w=(w>>22u)^w; return float(w)*2.3283064e-10; } };
static float box2(float2 p,float2 b,float r){ float2 q=abs(p)-b+r; return length(max(q,0.))+min(max(q.x,q.y),0.)-r; }
static float extrude(float d,float z,float h,float r){ float2 w=float2(d+r,abs(z)-h+r); return min(max(w.x,w.y),0.)+length(max(w,0.))-r; }
struct M { float d; int id; float2 uv; };
static M join(M a,M b){ return a.d<b.d?a:b; }

// The letters. One V shape makes all three: W is two of them, M is W upside down.
static float vg(float2 p,float cx,float w,float cy,float H,float hw,float ext){ float2 q=float2(abs(p.x-cx),p.y-cy); float2 a=float2(0,-H-ext),b=float2(w,H); float2 d=normalize(b-a); float s=(q.x-a.x)*d.y-(q.y-a.y)*d.x; return max(abs(s)-hw,abs(q.y)-H); }
struct L3 { float w,v,m; };
static L3 inlined(float2 p,float g){ L3 r; p*=float2(1.0,.84); r.w=min(vg(p,-.632,.118,0,.44,.050-g,.06),vg(p,-.396,.118,0,.44,.050-g,.06)); r.v=vg(p,-.008,.128,0,.44,.050-g,.06); float2 f=float2(p.x,-p.y); r.m=min(vg(f,.337,.118,0,.44,.052-g,.06),vg(f,.573,.118,0,.44,.052-g,.06)); return r; }
static float pickd(L3 l,thread int&id){ float d=l.w; id=0; if(l.v<d){d=l.v;id=1;} if(l.m<d){d=l.m;id=2;} return d; }
static float letters(float2 p){ int k; return pickd(inlined(p-float2(.018,0),-.004),k); }

// The view from above onto a corner
static float3 iso(float3 p,uint s){ float3 q=p-float3(0,s==1?.10:.07,.90); float cx=.555,sx=.832; q=float3(q.x,cx*q.y-sx*q.z,sx*q.y+cx*q.z); float c=.7071; return float3(c*q.x+c*q.y,-c*q.x+c*q.y,q.z)/(s==1?.90:.76); }
static M map(float3 p,uint s){ M r={p.z,1,p.xy}; float3 q=iso(p,s); float b=box2(q.xy,float2(.60,.60),.15); float k=.82; // steps stay safe in the tilted space
  if(s==1){ r=join(r,M{extrude(b,q.z+.16,.075,.018)*k,3,q.xy}); r=join(r,M{extrude(b,q.z-.24,.075,.018)*k,4,q.xy}); return join(r,M{extrude(letters(q.xy/.72)*.72,q.z-.335,.030,.004)*k,5,q.xy}); }
  r=join(r,M{extrude(b,q.z+.42,.055,.018)*k,2,q.xy}); r=join(r,M{extrude(b,q.z+.05,.055,.018)*k,3,q.xy}); r=join(r,M{extrude(b,q.z-.32,.055,.018)*k,4,q.xy});
  return join(r,M{extrude(letters(q.xy/.64)*.64,q.z-.40,.034,.006)*k,5,q.xy}); }
static float3 grad(float3 p,uint s){ float2 e=float2(.0006,-.0006); return normalize(e.xyy*map(p+e.xyy,s).d+e.yyx*map(p+e.yyx,s).d+e.yxy*map(p+e.yxy,s).d+e.xxx*map(p+e.xxx,s).d); }
static float soft(float2 q,float2 c,float2 h,float f){ float2 d=abs(q-c)-h; return smoothstep(f,-f,max(d.x,d.y)); }
static float3 env(float3 d){
  float3 c=mix(float3(.012,.013,.017),float3(.05,.055,.07),d.y*.5+.5); if(d.z<=0.02) return c; float2 q=d.xy/d.z;
  c+=float3(1.,.97,.92)*9.*soft(q,float2(-.7,1.75),float2(1.5,.55),.18);
  c+=float3(.62,.78,1.)*2.6*soft(q,float2(2.6,.2),float2(.35,1.6),.2);
  c+=float3(1.,.80,.6)*1.1*soft(q,float2(-2.8,-.9),float2(.4,1.1),.2);
  return c*.62+float3(.05,.06,.09); }
struct Mat { float3 a; float rough; int kind; float3 e; };
static Mat mat(M m,float3 p,float3 n){ Mat r={float3(.5),.3,0,float3(0)};
  if(m.id==1){ r.a=mix(float3(.70,.74,.82),float3(.86,.88,.92),p.y*.5+.5); r.kind=0; } if(m.id==2){ r.a=float3(.83,.84,.86); r.kind=1; r.rough=.32; } if(m.id==3){ r.a=float3(.05,.25,1.); r.kind=3; r.rough=.2; r.e=mix(float3(.0,.07,.8),float3(.02,.30,1.),smoothstep(-.6,.6,m.uv.x+m.uv.y))*.55; } if(m.id==4){ r.a=float3(.018,.026,.060); r.kind=3; r.rough=.30; } if(m.id==5){ r.e=float3(1.,.99,.97)*(n.z*.42+n.y*.70>.3||abs(n.z)>.9?1.6:.45); }
  return r; }
static float3 cosine(float3 n,thread Rng&g){ float a=6.2831853*g.next(),z=2.*g.next()-1.; float r=sqrt(max(0.,1.-z*z)); return normalize(n+float3(r*cos(a),r*sin(a),z)*.999); }
static float3 lobe(float3 r,float rough,float3 n,thread Rng&g){ float a=rough*rough; for(int i=0;i<4;i++){ float u=g.next(),ph=6.2831853*g.next(); float ct=sqrt((1.-u)/(1.+(a*a-1.)*u)); ct=2.*ct*ct-1.; ct=mix(1.,ct,.55); float st=sqrt(max(0.,1.-ct*ct)); float3 t=normalize(cross(abs(r.z)<.9?float3(0,0,1):float3(1,0,0),r)),b=cross(r,t); float3 d=normalize(t*st*cos(ph)+b*st*sin(ph)+r*ct); if(dot(d,n)>0.) return d; } return reflect(-r,n); }

kernel void render(texture2d<float,access::read_write> acc [[texture(0)]], constant P&c [[buffer(0)]], uint2 px [[thread_position_in_grid]]){
  Rng g={px.x*1973u+px.y*9277u+c.pass*26699u+c.scene*911u+1u}; g.next(); g.next(); float3 sum=0;
  for(uint k=0;k<c.spp;k++){
    float2 uv=(float2(px)+float2(g.next(),g.next()))/float(c.size)*2.-1.; uv.y=-uv.y;
    float3 ro=float3(c.k.x,c.k.y,5.2), tgt=float3(uv,0.); float3 rd=normalize(tgt-ro); float3 T=1,R=0; bool in=false;
    for(int b=0;b<9;b++){
      float t=0; M m; bool hit=false; for(int i=0;i<220;i++){ m=map(ro+rd*t,c.scene); if(m.d<.00035){hit=true;break;} t+=m.d*.88; if(t>14.)break; }
      if(!hit){ R+=T*env(rd); break; }
      float3 p=ro+rd*t; float3 n=grad(p,c.scene); Mat q=mat(m,p,n); R+=T*q.e; if(any(q.e>0.)) break;
      if(q.kind==2){ float ior=1.5+.02*(g.next()-.5)*0.; float cosi=clamp(-dot(rd,n),0.,1.); float eta=in?ior:1./ior; float f0=.04; float fr=f0+(1.-f0)*pow(1.-cosi,5.); float3 tr=refract(rd,n,eta); if(length(tr)<.5||g.next()<fr){ rd=reflect(rd,n); ro=p+n*.0015; } else { rd=normalize(tr); ro=p-n*.0022; if(!in) T*=q.a; in=!in; } continue; }
      float cosv=clamp(-dot(rd,n),0.,1.); 
      if(q.kind==1){ float3 f=q.a+(1.-q.a)*pow(1.-cosv,5.); T*=f; rd=lobe(reflect(rd,n),q.rough,n,g); }
      else { float fr=.04+.96*pow(1.-cosv,5.)*(1.-q.rough); if(q.kind==3) fr=max(fr,.09); if(q.kind==4) fr=0; if(g.next()<fr) rd=lobe(reflect(rd,n),q.rough,n,g); else { T*=q.a; rd=cosine(n,g); } }
      ro=p+n*.0015; float mx=max(T.x,max(T.y,T.z)); if(b>3){ if(g.next()>mx) break; T/=max(mx,.05); }
    }
    sum+=min(R,float3(18.)); }
  float4 o=acc.read(px); acc.write(o+float4(sum,c.spp),px); }
