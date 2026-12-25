// Draws cards with a name the way a Direct2D program with a DC render target does: once on the GPU, once on the CPU
// (D2D1_RENDER_TARGET_TYPE_SOFTWARE), and compares the names. A first pass draws all cards, the next ones only the region of one
// card, as for a card under the mouse.
#include <windows.h>
#include <d2d1_1.h>
#include <dwrite.h>
#include <cstdio>
#include <vector>
#include <string>
#pragma comment(lib,"d2d1") 
#pragma comment(lib,"dwrite")
#pragma comment(lib,"gdi32")
#pragma comment(lib,"user32")
static const int W=900,H=420;
struct Dib{ HDC dc; HBITMAP bmp; unsigned *p; Dib(){ BITMAPINFO b={}; b.bmiHeader={sizeof(BITMAPINFOHEADER),W,-H,1,32}; dc=CreateCompatibleDC(0); bmp=CreateDIBSection(dc,&b,0,(void**)&p,0,0); SelectObject(dc,bmp); } };
static void scene(unsigned *p){ for(int y=0;y<H;y++)for(int x=0;x<W;x++)p[y*W+x]=0xff000000|((30+x/12)<<16)|((40+y/8)<<8)|60; }
static bool save(const char *n,const unsigned *p){ FILE *f=0; if(fopen_s(&f,n,"wb"))return false; BITMAPFILEHEADER h={0x4d42,54+W*H*4,0,0,54}; BITMAPINFOHEADER i={sizeof(i),W,-H,1,32}; fwrite(&h,14,1,f); fwrite(&i,40,1,f); fwrite(p,4,W*H,f); fclose(f); return true; }
struct Set{ int aa; bool layer,clip,geo,cubic,scrim; const char *name; };
struct Target{
    ID2D1Factory *fac=0; IDWriteFactory *dw=0; ID2D1DCRenderTarget *rt=0; ID2D1DeviceContext *ctx=0; ID2D1Bitmap *bg=0,*img=0; IDWriteTextFormat *fmt=0; Dib out;
    HRESULT make(D2D1_RENDER_TARGET_TYPE t){
        HRESULT r=D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,&fac); if(FAILED(r))return r;
        r=DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),(IUnknown**)&dw); if(FAILED(r))return r;
        D2D1_RENDER_TARGET_PROPERTIES o=D2D1::RenderTargetProperties(t,D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_IGNORE),0,0,D2D1_RENDER_TARGET_USAGE_GDI_COMPATIBLE); r=fac->CreateDCRenderTarget(&o,&rt); if(FAILED(r))return r;
        rt->QueryInterface(__uuidof(ID2D1DeviceContext),(void**)&ctx);
        std::vector<unsigned> p(128*176); for(int y=0;y<176;y++)for(int x=0;x<128;x++)p[y*128+x]=0xff000000|((x*2)<<16)|((y)<<8)|((x^y)&127);
        rt->CreateBitmap(D2D1::SizeU(128,176),p.data(),128*4,D2D1::BitmapProperties(D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_PREMULTIPLIED)),&img);
        rt->CreateBitmap(D2D1::SizeU(W,H),0,0,D2D1::BitmapProperties(D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_IGNORE)),&bg);
        r=dw->CreateTextFormat(L"Segoe UI",0,DWRITE_FONT_WEIGHT_BOLD,DWRITE_FONT_STYLE_NORMAL,DWRITE_FONT_STRETCH_NORMAL,20,L"",&fmt); if(fmt)fmt->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_FAR); return r;
    }
    HRESULT pass(const RECT &u,const Set &s,const unsigned *src,int hover,int ease){
        D2D1_RECT_U d=D2D1::RectU(u.left,u.top,u.right,u.bottom); bg->CopyFromMemory(&d,src+u.top*W+u.left,W*4);
        HRESULT r=rt->BindDC(out.dc,&u); if(FAILED(r))return r;
        rt->BeginDraw(); rt->SetTransform(D2D1::Matrix3x2F::Translation(-(float)u.left,-(float)u.top)); rt->SetTextAntialiasMode((D2D1_TEXT_ANTIALIAS_MODE)s.aa);
        D2D1_RECT_F f=D2D1::RectF((float)u.left,(float)u.top,(float)u.right,(float)u.bottom); rt->DrawBitmap(bg,f,1,D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR,f);
        for(int i=0;i<3;i++){ if(hover>=0&&i!=hover)continue; int e=i==hover?ease:0; card(s,40+i*290.f,60.f-8*e/100,e,hover<0?100:ease); }
        return rt->EndDraw();
    }
    void card(const Set &s,float x,float y,int ease,int alpha){
        D2D1_RECT_F c=D2D1::RectF(x,y,x+230,y+320); ID2D1RoundedRectangleGeometry *g=0;
        if(s.geo){ fac->CreateRoundedRectangleGeometry(D2D1::RoundedRect(c,12,12),&g); rt->PushLayer(D2D1::LayerParameters(c,g),0); }
        float z=1+.06f*ease/100, w=230*z, h=320*z; D2D1_RECT_F q=D2D1::RectF(x+115-w/2,y+160-h/2,x+115+w/2,y+160+h/2);
        if(s.cubic&&ctx)ctx->DrawBitmap(img,&q,1,D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC,0,0); else rt->DrawBitmap(img,q);
        ID2D1SolidColorBrush *b=0; rt->CreateSolidColorBrush(D2D1::ColorF(0,0,0,.25f),&b); rt->FillRectangle(c,b); b->Release();
        if(s.scrim){ D2D1_GRADIENT_STOP st[2]={{0,D2D1::ColorF(0,0,0,0)},{1,D2D1::ColorF(0,0,0,.69f)}}; ID2D1GradientStopCollection *k=0; ID2D1LinearGradientBrush *l=0; rt->CreateGradientStopCollection(st,2,&k);
            rt->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties(D2D1::Point2F(x,y+144),D2D1::Point2F(x,y+320)),k,&l); rt->FillRectangle(D2D1::RectF(x,y+144,x+230,y+320),l); l->Release(); k->Release(); }
        if(g){ rt->PopLayer(); g->Release(); }
        IDWriteTextLayout *t=0; const wchar_t *n=L"Apex Legends"; dw->CreateTextLayout(n,12,fmt,206,60,&t); bool faded=s.layer&&alpha<100;
        rt->CreateSolidColorBrush(D2D1::ColorF(1,1,1),&b); if(faded)rt->PushLayer(D2D1::LayerParameters(c,0,D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,D2D1::IdentityMatrix(),alpha/100.f),0);
        if(s.clip)rt->PushAxisAlignedClip(c,D2D1_ANTIALIAS_MODE_ALIASED);
        rt->DrawTextLayout(D2D1::Point2F(x+12,y+250),t,b,s.clip?D2D1_DRAW_TEXT_OPTIONS_CLIP:D2D1_DRAW_TEXT_OPTIONS_NONE);
        if(s.clip)rt->PopAxisAlignedClip(); if(faded)rt->PopLayer(); t->Release(); b->Release();
    }
};
static int white(const unsigned *p,int i,int up){ int n=0; for(int y=60+250-up;y<60+318-up;y++)for(int x=40+i*290;x<270+i*290;x++){ unsigned c=p[y*W+x]; if((c&255)>150&&((c>>8)&255)>150&&((c>>16)&255)>150)n++; } return n; }
int main(){
    static unsigned src[W*H]; scene(src); int bad=0;
    Set sets[]={{0,true,true,true,true,true,"default"},{1,true,true,true,true,true,"cleartype"},{2,true,true,true,true,true,"grayscale"},{3,true,true,true,true,true,"aliased"},
        {0,true,true,false,true,true,"no rounded layer"},{0,true,true,true,false,true,"no cubic"},{0,true,true,true,true,false,"no scrim"},{0,false,true,true,true,true,"no fade layer"},{0,true,false,true,true,true,"no clip"},{0,false,false,false,false,false,"text only"}};
    int eases[]={0,8,35,70,100,104,100,100}; 
    for(auto &s:sets){ Target g,c; HRESULT a=g.make(D2D1_RENDER_TARGET_TYPE_DEFAULT),b=c.make(D2D1_RENDER_TARGET_TYPE_SOFTWARE); if(FAILED(a)||FAILED(b)){ printf("%s: no target %lx %lx\n",s.name,a,b); bad++; continue; }
        memcpy(g.out.p,src,sizeof src); memcpy(c.out.p,src,sizeof src); std::string line;
        RECT all={0,0,W,H},one={310,30,580,400}; char t[80];
        for(int k=0;k<8;k++){ int e=eases[k]; RECT u=k?one:all; HRESULT r=g.pass(u,s,src,k?1:-1,e),q=c.pass(u,s,src,k?1:-1,e); GdiFlush(); int up=k?8*e/100:0,x=white(g.out.p,1,up),y=white(c.out.p,1,up);
            bool w=FAILED(r)||x<y*7/10||x>y*13/10+20; bad+=w; sprintf_s(t," %d:%d/%d%s",e,x,y,w?"!":""); line+=t; if(FAILED(r)){ sprintf_s(t,"(%lx)",r); line+=t; } }
        printf("%-17s ease:GPU/CPU%s; others %d/%d %d/%d\n",s.name,line.c_str(),white(g.out.p,0,0),white(c.out.p,0,0),white(g.out.p,2,0),white(c.out.p,2,0));
        if(&s==sets){ save("gpu.bmp",g.out.p); save("cpu.bmp",c.out.p); }
    }
    BOOL on=0; UINT ty=0; SystemParametersInfoA(SPI_GETFONTSMOOTHING,0,&on,0); SystemParametersInfoA(SPI_GETFONTSMOOTHINGTYPE,0,&ty,0); printf("font smoothing %d type %u; wrong names %d\n",on,ty,bad); return bad!=0; }
