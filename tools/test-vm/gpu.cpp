// gpu.exe NAME SECONDS [PICTURE.bmp] : draws one load and prints "NAME fps slowest-1%-fps first-ten-frames-ms cpu-ms-per-frame hash".
// The picture of the hash is always frame 7 of the load, so two builds that draw the same give the same hash.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <d3d11.h>
#include <d3d9.h>
#include <d3dcompiler.h>
#include <algorithm>
#include <functional>
#include <memory>
#include <vector>
#include <string>
#include <math.h>
#include <stdio.h>
#include <stdint.h>
using std::vector; using std::string;
typedef unsigned u32;
enum { W = 1280, H = 720 };

static void fail(const char *what, HRESULT hr) { printf("FAILED %s 0x%08x\n", what, (u32)hr); fflush(stdout); ExitProcess(1); }
#define OK(x) do { HRESULT hr_ = (x); if (FAILED(hr_)) fail(#x, hr_); } while (0)
static double now() { LARGE_INTEGER c, f; QueryPerformanceCounter(&c); QueryPerformanceFrequency(&f); return (double)c.QuadPart * 1000 / f.QuadPart; }
static double cpu() { FILETIME a, b, k, u; GetProcessTimes(GetCurrentProcess(), &a, &b, &k, &u);
  return ((((uint64_t)k.dwHighDateTime + u.dwHighDateTime) << 32) + (uint64_t)k.dwLowDateTime + u.dwLowDateTime) / 1e4; }

struct M { float m[16]; };
static M mul(const M &a, const M &b) { M r; for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) { float s = 0; for (int k = 0; k < 4; k++) s += a.m[i*4+k] * b.m[k*4+j]; r.m[i*4+j] = s; } return r; }
static M persp(float f, float zn, float zf) { return {{ f*H/W,0,0,0, 0,f,0,0, 0,0,zf/(zf-zn),1, 0,0,-zn*zf/(zf-zn),0 }}; }
static M ortho(float s, float zn, float zf) { return {{ 1/s,0,0,0, 0,1/s,0,0, 0,0,1/(zf-zn),0, 0,0,-zn/(zf-zn),1 }}; }
static M view(float pitch, float x, float y, float z) { float c = cosf(pitch), s = sinf(pitch); return {{ 1,0,0,0, 0,c,s,0, 0,-s,c,0, x,y,z,1 }}; }
static M object(int i, int n, int frame) { // the place of box i of n in a square field
  int side = (int)ceil(sqrt((double)n)); float a = i * .7f + frame * .05f, c = cosf(a), s = sinf(a), k = 13.f / side;
  return {{ c*k,0,-s*k,0, 0,k*(1+(i%5)*.5f),0,0, s*k,0,c*k,0, (i % side + .5f - side*.5f) * 40.f/side, 0, (i / side + .5f - side*.5f) * 40.f/side, 1 }}; }

struct V { float p[3], n[3], t[2]; };
static void box(vector<V> &v, vector<uint16_t> &ix) {
  for (int f = 0; f < 6; f++) { int a = f / 2, b = (a + 1) % 3, c = (a + 2) % 3; float s = f & 1 ? 1.f : -1.f; uint16_t o = (uint16_t)v.size();
    for (int i = 0; i < 4; i++) { V q = {}; float x = i & 1 ? 1.f : -1.f, y = i & 2 ? 1.f : -1.f; q.p[a] = s; q.p[b] = x * s; q.p[c] = y; q.n[a] = s; q.t[0] = x * .5f + .5f; q.t[1] = y * .5f + .5f; v.push_back(q); }
    for (int i : { 0, 2, 1, 1, 2, 3 }) ix.push_back((uint16_t)(o + i)); } }
static vector<u32> texels(int w, int h, u32 seed) { vector<u32> t(w * h); for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
    u32 c = ((x >> 4 ^ y >> 4) & 1 ? 0xc0 : 0x60) + ((x * 7 + y * 13 + seed * 31) & 31); t[y*w+x] = 0xff000000 | c << 16 | ((c * (seed % 7 + 2) / 9) << 8) | (c * (seed % 5 + 1) / 6); } return t; }

static HWND window() {
  WNDCLASSA c = {}; c.lpfnWndProc = DefWindowProcA; c.hInstance = GetModuleHandle(0); c.lpszClassName = "gpu"; RegisterClassA(&c);
  HWND w = CreateWindowExA(WS_EX_TOPMOST, "gpu", "gpu", WS_POPUP | WS_VISIBLE, 0, 0, W, H, 0, 0, c.hInstance, 0); return w; }
static ID3DBlob *hlsl(const char *src, const char *entry, const char *target) {
  ID3DBlob *b = 0, *e = 0; HRESULT hr = D3DCompile(src, strlen(src), 0, 0, 0, entry, target, D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &b, &e);
  if (FAILED(hr)) { if (e) puts((char *)e->GetBufferPointer()); fail(entry, hr); } return b; }

static const char *picture_file; static string the_name, note; static double seconds = 3;
static void result(vector<double> &t, double first, double cpums, const uint8_t *pic, int pitch) {
  uint64_t h = 14695981039346656037ull; for (int y = 0; y < H; y++) for (int x = 0; x < W * 4; x++) { uint8_t c = (x & 3) == 3 ? 255 : pic[y * pitch + x]; h = (h ^ c) * 1099511628211ull; }
  double sum = 0, slow = 0; for (double x : t) sum += x; size_t n = t.size(), k = std::max<size_t>(1, n / 100);
  std::sort(t.begin(), t.end()); for (size_t i = n - k; i < n; i++) slow += t[i];
  printf("%-12s %7.1f fps  slowest 1%% %7.1f fps  start %6.0f ms  cpu %6.2f ms  %016llx%s\n", the_name.c_str(), n * 1000 / sum, k * 1000 / slow, first, cpums / n, h, note.c_str());
  if (picture_file) { FILE *f = fopen(picture_file, "wb"); BITMAPFILEHEADER a = { 0x4d42, 54 + W*H*4, 0, 0, 54 }; BITMAPINFOHEADER b = { 40, W, -H, 1, 32 };
    fwrite(&a, 14, 1, f); fwrite(&b, 40, 1, f); for (int y = 0; y < H; y++) fwrite(pic + y * pitch, 4, W, f); fclose(f); } }
// Runs frame() until the time is over; the first ten frames compile shaders and count apart, the next half second not at all.
static void run(const std::function<void(int)> &frame, vector<double> &t, double &first, double &cpums) {
  double a = now(); for (int i = 0; i < 10; i++) frame(i); first = now() - a;
  int i = 10; for (a = now(); now() - a < 500;) frame(i++);
  double c = cpu(), start = now(), last = start;
  while (last - start < seconds * 1000) { MSG m; while (PeekMessage(&m, 0, 0, 0, PM_REMOVE)) DispatchMessage(&m); frame(i++); double e = now(); t.push_back(e - last); last = e; }
  cpums = cpu() - c; }

// ---------------------------------------------------------------- Direct3D 11
static const char *shaders11 = R"(
cbuffer Obj : register(b0) { row_major float4x4 wvp, world, light; float4 color; };
Texture2D tex : register(t0); Texture2D shadow : register(t1); SamplerState smp : register(s0); SamplerComparisonState cmp : register(s1);
struct VO { float4 p : SV_Position; float3 n : NORMAL; float2 t : TEXCOORD0; float4 l : TEXCOORD1; };
VO vs(float3 p : POSITION, float3 n : NORMAL, float2 t : TEXCOORD) { VO o; float4 w = mul(float4(p, 1), world); o.p = mul(w, wvp); o.n = mul(n, (float3x3)world); o.t = t; o.l = mul(w, light); return o; }
float4 ps(VO i) : SV_Target { float d = saturate(dot(normalize(i.n), normalize(float3(.4, .8, -.45)))) * .8 + .2; return float4(tex.Sample(smp, i.t).rgb * color.rgb * d, 1); }
float4 ps2(VO i) : SV_Target { float d = saturate(dot(normalize(i.n), normalize(float3(-.4, .8, .45)))) * .8 + .2; return float4(1 - tex.Sample(smp, i.t * 2).bgr * color.rgb * d, color.a); }
float4 psShadow(VO i) : SV_Target { float2 u = i.l.xy * float2(.5, -.5) + .5; float s = 0; [unroll] for (int y = -1; y <= 1; y++) [unroll] for (int x = -1; x <= 1; x++) s += shadow.SampleCmpLevelZero(cmp, u + float2(x, y) / 2048, i.l.z - .003);
  float d = saturate(dot(normalize(i.n), normalize(float3(.4, .8, -.45)))) * s / 9 + .25; return float4(tex.Sample(smp, i.t).rgb * color.rgb * d * 2, 1); }
VO vsFull(uint id : SV_VertexID) { VO o; o.t = float2(id << 1 & 2, id & 2); o.p = float4(o.t * float2(2, -2) + float2(-1, 1), .5, 1); o.n = 0; o.l = 0; return o; }
float4 psCopy(VO i) : SV_Target { return tex.Sample(smp, i.t) * color; }
float4 psTone(VO i) : SV_Target { float3 c = tex.Sample(smp, i.t).rgb; return float4(c / (1 + c) * 1.4, 1); }
float4 psBlur(VO i) : SV_Target { float4 c = 0; [unroll] for (int k = -6; k <= 6; k++) c += tex.Sample(smp, i.t + color.xy * k) * (7 - abs(k)) / 49.0; return c; }
float4 psHeavy(VO i) : SV_Target { float2 z = 0, c = (i.t - float2(.72, .5)) * float2(3.2, 1.8) * color.x; float n = 0; [loop] for (int k = 0; k < 400; k++) { z = float2(z.x * z.x - z.y * z.y, 2 * z.x * z.y) + c; n += dot(z, z) < 4 ? 1 : 0; z = clamp(z, -8, 8); } n /= 400; return float4(n, frac(n * 7), frac(n * 23), 1); }
)";
static const char *compute11 = R"(
Texture2D<float4> src : register(t0); RWTexture2D<float4> dst : register(u0);
[numthreads(8, 8, 1)] void cs(uint3 id : SV_DispatchThreadID) { float4 c = 0; for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) c += src[(id.xy + int2(x, y)) & 1023]; dst[id.xy] = float4(frac(c.rgb / 25 + .003), 1); }
)";
static const char *compute10 = R"(
ByteAddressBuffer src : register(t0); RWByteAddressBuffer dst : register(u0);
[numthreads(64, 1, 1)] void cs(uint3 id : SV_DispatchThreadID) { uint v = id.x; for (int i = 0; i < 64; i++) v = v * 1664525 + src.Load((v & 65535) * 4); dst.Store(id.x * 4, v); }
)";

struct D11 {
  ID3D11Device *d; ID3D11DeviceContext *c; IDXGISwapChain *sc; ID3D11Texture2D *back, *rt, *ds; ID3D11RenderTargetView *rtv; ID3D11DepthStencilView *dsv; D3D_FEATURE_LEVEL fl;
  ID3D11VertexShader *vs, *vsFull; ID3D11InputLayout *il; ID3D11Buffer *cb, *vb, *ib; ID3D11SamplerState *smp, *cmp; ID3D11RasterizerState *rs; vector<ID3D11ShaderResourceView *> tex;
  ID3D11Query *mark[64] = {}; u32 made = 0, seen = 0; double behind = 0; // how many frames the GPU is behind the program, for "flip-" and "full-"
  bool sm5() { return fl >= D3D_FEATURE_LEVEL_11_0; }
  string target(const char *kind) { return string(kind) + (sm5() ? "_5_0" : fl == D3D_FEATURE_LEVEL_10_1 ? "_4_1" : "_4_0"); }
  ID3D11PixelShader *ps(const char *entry) { ID3DBlob *b = hlsl(shaders11, entry, target("ps").c_str()); ID3D11PixelShader *p; OK(d->CreatePixelShader(b->GetBufferPointer(), b->GetBufferSize(), 0, &p)); return p; }
  ID3D11Buffer *buffer(u32 size, u32 bind, bool dynamic, const void *data = 0) { D3D11_BUFFER_DESC b = { size, dynamic ? D3D11_USAGE_DYNAMIC : D3D11_USAGE_DEFAULT, bind, dynamic ? (u32)D3D11_CPU_ACCESS_WRITE : 0u }; D3D11_SUBRESOURCE_DATA s = { data }; ID3D11Buffer *r; OK(d->CreateBuffer(&b, data ? &s : 0, &r)); return r; }
  ID3D11Texture2D *texture(int w, int h, DXGI_FORMAT f, u32 bind, D3D11_USAGE use = D3D11_USAGE_DEFAULT, const void *data = 0, int samples = 1) { D3D11_TEXTURE2D_DESC t = { (u32)w, (u32)h, 1, 1, f, { (u32)samples, 0 }, use, bind, use == D3D11_USAGE_DYNAMIC ? (u32)D3D11_CPU_ACCESS_WRITE : use == D3D11_USAGE_STAGING ? (u32)D3D11_CPU_ACCESS_READ : 0u };
    D3D11_SUBRESOURCE_DATA s = { data, (u32)w * 4 }; ID3D11Texture2D *r; OK(d->CreateTexture2D(&t, data ? &s : 0, &r)); return r; }
  ID3D11ShaderResourceView *srv(ID3D11Resource *r, D3D11_SHADER_RESOURCE_VIEW_DESC *v = 0) { ID3D11ShaderResourceView *s; OK(d->CreateShaderResourceView(r, v, &s)); return s; }
  ID3D11RenderTargetView *target(ID3D11Texture2D *t) { ID3D11RenderTargetView *r; OK(d->CreateRenderTargetView(t, 0, &r)); return r; }
  void init(bool warp, bool flip, bool full) {
    DXGI_SWAP_CHAIN_DESC s = {}; s.BufferDesc.Width = W; s.BufferDesc.Height = H; s.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM; s.SampleDesc.Count = 1; s.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT; s.BufferCount = 1; s.OutputWindow = window(); s.Windowed = TRUE;
    if (full) s.Flags = DXGI_SWAP_CHAIN_FLAG_ALLOW_MODE_SWITCH;
    if (flip) { s.BufferCount = 2; s.SwapEffect = (DXGI_SWAP_EFFECT)4; } // FLIP_DISCARD, as browsers and newer games present
    D3D_FEATURE_LEVEL want[] = { D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0 };
    OK(D3D11CreateDeviceAndSwapChain(0, warp ? D3D_DRIVER_TYPE_WARP : D3D_DRIVER_TYPE_HARDWARE, 0, 0, want, 4, D3D11_SDK_VERSION, &s, &sc, &d, &fl, &c));
    if (full) { s.BufferDesc.RefreshRate = { 60, 1 }; OK(sc->ResizeTarget(&s.BufferDesc));
      HRESULT hr = E_FAIL; for (int i = 0; i < 20 && FAILED(hr); i++) { MSG m; while (PeekMessage(&m, 0, 0, 0, PM_REMOVE)) DispatchMessage(&m); SetForegroundWindow(s.OutputWindow); Sleep(100); hr = sc->SetFullscreenState(TRUE, 0); } OK(hr); OK(sc->ResizeBuffers(0, W, H, DXGI_FORMAT_UNKNOWN, DXGI_SWAP_CHAIN_FLAG_ALLOW_MODE_SWITCH)); }
    OK(sc->GetBuffer(0, __uuidof(ID3D11Texture2D), (void **)&back)); rt = texture(W, H, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE); rtv = target(rt);
    if (flip || full) { D3D11_QUERY_DESC q = { D3D11_QUERY_EVENT }; for (auto &m : mark) OK(d->CreateQuery(&q, &m)); }
    ds = texture(W, H, DXGI_FORMAT_D24_UNORM_S8_UINT, D3D11_BIND_DEPTH_STENCIL); OK(d->CreateDepthStencilView(ds, 0, &dsv));
    ID3DBlob *b = hlsl(shaders11, "vs", target("vs").c_str()); OK(d->CreateVertexShader(b->GetBufferPointer(), b->GetBufferSize(), 0, &vs));
    D3D11_INPUT_ELEMENT_DESC e[] = { { "POSITION", 0, DXGI_FORMAT_R32G32B32_FLOAT, 0, 0 }, { "NORMAL", 0, DXGI_FORMAT_R32G32B32_FLOAT, 0, 12 }, { "TEXCOORD", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 24 } }; OK(d->CreateInputLayout(e, 3, b->GetBufferPointer(), b->GetBufferSize(), &il));
    b = hlsl(shaders11, "vsFull", target("vs").c_str()); OK(d->CreateVertexShader(b->GetBufferPointer(), b->GetBufferSize(), 0, &vsFull));
    vector<V> v; vector<uint16_t> ix; box(v, ix); vb = buffer((u32)(v.size() * sizeof(V)), D3D11_BIND_VERTEX_BUFFER, false, v.data()); ib = buffer((u32)ix.size() * 2, D3D11_BIND_INDEX_BUFFER, false, ix.data()); cb = buffer(256, D3D11_BIND_CONSTANT_BUFFER, true);
    D3D11_SAMPLER_DESC sd = { D3D11_FILTER_MIN_MAG_MIP_LINEAR, D3D11_TEXTURE_ADDRESS_WRAP, D3D11_TEXTURE_ADDRESS_WRAP, D3D11_TEXTURE_ADDRESS_WRAP, 0, 1, D3D11_COMPARISON_NEVER, {}, 0, D3D11_FLOAT32_MAX }; OK(d->CreateSamplerState(&sd, &smp));
    sd.Filter = D3D11_FILTER_COMPARISON_MIN_MAG_LINEAR_MIP_POINT; sd.AddressU = sd.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP; sd.ComparisonFunc = D3D11_COMPARISON_LESS_EQUAL; OK(d->CreateSamplerState(&sd, &cmp));
    D3D11_RASTERIZER_DESC rd = { D3D11_FILL_SOLID, D3D11_CULL_NONE }; rd.DepthClipEnable = TRUE; OK(d->CreateRasterizerState(&rd, &rs));
    for (int i = 0; i < 8; i++) tex.push_back(srv(texture(256, 256, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_SHADER_RESOURCE, D3D11_USAGE_IMMUTABLE, texels(256, 256, i).data()))); }
  struct Obj { M wvp, world, light; float color[4]; };
  void set(const Obj &o) { D3D11_MAPPED_SUBRESOURCE m; OK(c->Map(cb, 0, D3D11_MAP_WRITE_DISCARD, 0, &m)); memcpy(m.pData, &o, sizeof o); c->Unmap(cb, 0); }
  void begin(ID3D11RenderTargetView *r, ID3D11DepthStencilView *z, int w = W, int h = H) { float bg[] = { .1f, .15f, .25f, 1 }; if (r) c->ClearRenderTargetView(r, bg); if (z) c->ClearDepthStencilView(z, D3D11_CLEAR_DEPTH | D3D11_CLEAR_STENCIL, 1, 0); bind(r, z, w, h); }
  void bind(ID3D11RenderTargetView *r, ID3D11DepthStencilView *z, int w, int h) { c->OMSetRenderTargets(r ? 1 : 0, &r, z); D3D11_VIEWPORT p = { 0, 0, (float)w, (float)h, 0, 1 }; c->RSSetViewports(1, &p); }
  void mesh(ID3D11PixelShader *p) { u32 st = sizeof(V), o = 0; c->IASetInputLayout(il); c->IASetVertexBuffers(0, 1, &vb, &st, &o); c->IASetIndexBuffer(ib, DXGI_FORMAT_R16_UINT, 0); c->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST); common(vs, p); }
  void common(ID3D11VertexShader *v, ID3D11PixelShader *p) { c->VSSetShader(v, 0, 0); c->PSSetShader(p, 0, 0); c->VSSetConstantBuffers(0, 1, &cb); c->PSSetConstantBuffers(0, 1, &cb); c->PSSetSamplers(0, 1, &smp); c->PSSetSamplers(1, 1, &cmp); c->RSSetState(rs); }
  void full(ID3D11PixelShader *p, ID3D11ShaderResourceView *s) { c->IASetInputLayout(0); c->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST); common(vsFull, p); c->PSSetShaderResources(0, 1, &s); c->Draw(3, 0); }
  void present() { ID3D11ShaderResourceView *n[2] = {}; c->PSSetShaderResources(0, 2, n); c->CopyResource(back, rt); if (mark[0]) c->End(mark[made++ % 64]); OK(sc->Present(0, 0));
    if (mark[0]) { while (seen < made) { bool done = c->GetData(mark[seen % 64], 0, 0, D3D11_ASYNC_GETDATA_DONOTFLUSH) == S_OK; if (done) seen++; else if (made - seen == 64) Sleep(1); else break; } behind += made - seen; } }
  Obj obj(int i, int n, int frame) { static const M vp = mul(view(-.75f, 0, 0, 34), persp(2.1f, 1, 100)), lp = mul(view(-1.1f, 0, 0, 40), ortho(30, 1, 90)); return { vp, object(i, n, frame), lp, { .5f + (i % 3) * .25f, .5f + (i % 4) * .16f, .5f + (i % 5) * .12f, .7f } }; }

  std::function<void(int)> load(const string &n) {
    if (n == "draws") { auto p = ps("ps"); return [=](int f) { begin(rtv, dsv); mesh(p); for (int i = 0; i < 3000; i++) { set(obj(i, 3000, f)); c->PSSetShaderResources(0, 1, &tex[i & 7]); c->DrawIndexed(36, 0, 0); } present(); }; }
    if (n == "plain") { auto p = ps("ps"); return [=](int f) { begin(rtv, dsv); mesh(p); c->PSSetShaderResources(0, 1, &tex[0]); set(obj(0, 1, f)); for (int i = 0; i < 10000; i++) c->DrawIndexed(6, i % 6 * 6, 0); present(); }; }
    if (n == "states") { ID3D11PixelShader *p[2] = { ps("ps"), ps("ps2") }; ID3D11BlendState *b[2]; ID3D11DepthStencilState *z[2]; ID3D11RasterizerState *r[2] = { rs };
      D3D11_BLEND_DESC bd = {}; bd.RenderTarget[0] = { TRUE, D3D11_BLEND_SRC_ALPHA, D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_OP_ADD, D3D11_BLEND_ONE, D3D11_BLEND_ZERO, D3D11_BLEND_OP_ADD, 15 }; OK(d->CreateBlendState(&bd, &b[1])); bd.RenderTarget[0].BlendEnable = FALSE; OK(d->CreateBlendState(&bd, &b[0]));
      D3D11_DEPTH_STENCIL_DESC zd = { TRUE, D3D11_DEPTH_WRITE_MASK_ALL, D3D11_COMPARISON_LESS }; OK(d->CreateDepthStencilState(&zd, &z[0])); zd.DepthWriteMask = D3D11_DEPTH_WRITE_MASK_ZERO; OK(d->CreateDepthStencilState(&zd, &z[1]));
      D3D11_RASTERIZER_DESC rd = { D3D11_FILL_SOLID, D3D11_CULL_BACK }; rd.DepthClipEnable = TRUE; OK(d->CreateRasterizerState(&rd, &r[1]));
      return [=](int f) { begin(rtv, dsv); mesh(p[0]); for (int i = 0; i < 1500; i++) { set(obj(i, 1500, f)); int k = i % 8; c->PSSetShader(p[k & 1], 0, 0); c->OMSetBlendState(b[k >> 1 & 1], 0, ~0u); c->OMSetDepthStencilState(z[k >> 1 & 1], 0); c->RSSetState(r[k >> 2]); c->PSSetShaderResources(0, 1, &tex[i & 7]); c->PSSetSamplers(0, 1, &smp); c->DrawIndexed(36, 0, 0); } c->OMSetBlendState(0, 0, ~0u); c->OMSetDepthStencilState(0, 0); present(); }; }
    if (n == "vertices") { auto p = ps("ps"); enum { N = 2000, B = 200 }; auto dyn = buffer(N * B * sizeof(V), D3D11_BIND_VERTEX_BUFFER, true); auto src = std::make_shared<vector<V>>(N * B); for (int i = 0; i < N * B; i++) { V &v = (*src)[i]; int q = i / 3; float x = q % 577 * .07f - 20, z = q / 577 * .16f - 18; v = { { x + (i % 3 == 1) * .06f, 0, z + (i % 3 == 2) * .14f }, { 0, 1, 0 }, { x, z } }; }
      return [=](int f) { begin(rtv, dsv); mesh(p); u32 st = sizeof(V), o = 0; c->IASetVertexBuffers(0, 1, &dyn, &st, &o); c->PSSetShaderResources(0, 1, &tex[0]); Obj b = obj(0, 1, 0); b.world = {{ 1,0,0,0, 0,1,0,0, 0,0,1,0, 0,sinf(f * .1f),0,1 }}; set(b);
        for (int i = 0; i < B; i++) { D3D11_MAPPED_SUBRESOURCE m; OK(c->Map(dyn, 0, i ? D3D11_MAP_WRITE_NO_OVERWRITE : D3D11_MAP_WRITE_DISCARD, 0, &m)); memcpy((V *)m.pData + i * N, &(*src)[i * N], N * sizeof(V)); c->Unmap(dyn, 0); c->Draw(N / 3 * 3, i * N); } present(); }; }
    if (n == "textures") { auto p = ps("psCopy"); auto a = texture(2048, 2048, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_SHADER_RESOURCE); auto b = texture(2048, 1024, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_SHADER_RESOURCE, D3D11_USAGE_DYNAMIC); auto as = srv(a), bs = srv(b); auto s = std::make_shared<vector<u32>>(texels(2048, 2064, 3)); // 24 MB a frame
      return [=](int f) { const u32 *q = s->data() + f % 16 * 2048; begin(rtv, 0); c->UpdateSubresource(a, 0, 0, q, 8192, 0); D3D11_MAPPED_SUBRESOURCE m; OK(c->Map(b, 0, D3D11_MAP_WRITE_DISCARD, 0, &m)); for (int y = 0; y < 1024; y++) memcpy((char *)m.pData + y * m.RowPitch, q + y * 2048, 8192); c->Unmap(b, 0);
        Obj o = {}; o.color[0] = o.color[1] = o.color[2] = o.color[3] = 1; set(o); full(p, as); bind(rtv, 0, W / 2, H / 2); full(p, bs); present(); }; }
    if (n == "pixels") { auto p = ps("psHeavy"); auto big = texture(1920, 1080, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE); auto r = target(big); auto s = srv(big); auto q = ps("psCopy");
      return [=](int f) { ID3D11ShaderResourceView *z = 0; c->PSSetShaderResources(0, 1, &z); begin(r, 0, 1920, 1080); Obj o = {}; o.color[0] = 1.f / (1 + f % 50 * .05f); set(o); full(p, 0); bind(rtv, 0, W, H); for (float &x : o.color) x = 1; set(o); full(q, s); present(); }; }
    if (n == "blend") { auto p = ps("psCopy"); ID3D11BlendState *b; D3D11_BLEND_DESC bd = {}; bd.RenderTarget[0] = { TRUE, D3D11_BLEND_SRC_ALPHA, D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_OP_ADD, D3D11_BLEND_ONE, D3D11_BLEND_ZERO, D3D11_BLEND_OP_ADD, 15 }; OK(d->CreateBlendState(&bd, &b));
      return [=](int f) { begin(rtv, 0); Obj o = {}; o.color[0] = o.color[1] = o.color[2] = 1; o.color[3] = .05f + f % 10 * .01f; set(o); c->OMSetBlendState(b, 0, ~0u); for (int i = 0; i < 100; i++) full(p, tex[i & 7]); c->OMSetBlendState(0, 0, ~0u); present(); }; }
    if (n == "msaa") { auto p = ps("ps"); auto mt = texture(W, H, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_RENDER_TARGET, D3D11_USAGE_DEFAULT, 0, 4), mz = texture(W, H, DXGI_FORMAT_D24_UNORM_S8_UINT, D3D11_BIND_DEPTH_STENCIL, D3D11_USAGE_DEFAULT, 0, 4); auto r = target(mt); ID3D11DepthStencilView *z; OK(d->CreateDepthStencilView(mz, 0, &z));
      return [=](int f) { begin(r, z); mesh(p); for (int i = 0; i < 500; i++) { set(obj(i, 500, f)); c->PSSetShaderResources(0, 1, &tex[i & 7]); c->DrawIndexed(36, 0, 0); } c->ResolveSubresource(rt, 0, mt, 0, DXGI_FORMAT_R8G8B8A8_UNORM); present(); }; }
    if (n == "scene") { // what a game does: shadow map, lit objects into a float target with MSAA off, blur at half size, tone mapping
      auto lit = ps("psShadow"), blur = ps("psBlur"), tone = ps("psTone"), copy = ps("psCopy"); auto hdr = DXGI_FORMAT_R16G16B16A16_FLOAT; u32 rs2 = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
      auto st = texture(2048, 2048, DXGI_FORMAT_R32_TYPELESS, D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE); D3D11_DEPTH_STENCIL_VIEW_DESC zd = { DXGI_FORMAT_D32_FLOAT, D3D11_DSV_DIMENSION_TEXTURE2D }; ID3D11DepthStencilView *sz; OK(d->CreateDepthStencilView(st, &zd, &sz)); D3D11_SHADER_RESOURCE_VIEW_DESC sd = { DXGI_FORMAT_R32_FLOAT, D3D11_SRV_DIMENSION_TEXTURE2D }; sd.Texture2D.MipLevels = 1; auto ss = srv(st, &sd);
      ID3D11Texture2D *t[3] = { texture(W, H, hdr, rs2), texture(W / 2, H / 2, hdr, rs2), texture(W / 2, H / 2, hdr, rs2) }; ID3D11RenderTargetView *r[3]; ID3D11ShaderResourceView *s[3]; for (int i = 0; i < 3; i++) { r[i] = target(t[i]); s[i] = srv(t[i]); }
      ID3D11BlendState *add; D3D11_BLEND_DESC bd = {}; bd.RenderTarget[0] = { TRUE, D3D11_BLEND_ONE, D3D11_BLEND_ONE, D3D11_BLEND_OP_ADD, D3D11_BLEND_ONE, D3D11_BLEND_ZERO, D3D11_BLEND_OP_ADD, 15 }; OK(d->CreateBlendState(&bd, &add));
      return [=](int f) { ID3D11ShaderResourceView *z[2] = {}; c->PSSetShaderResources(0, 2, z); begin(0, sz, 2048, 2048); mesh(0); for (int i = 0; i < 600; i++) { Obj o = obj(i, 600, f); o.wvp = o.light; set(o); c->DrawIndexed(36, 0, 0); }
        begin(r[0], dsv); mesh(lit); c->PSSetShaderResources(1, 1, &ss); for (int i = 0; i < 600; i++) { set(obj(i, 600, f)); c->PSSetShaderResources(0, 1, &tex[i & 7]); c->DrawIndexed(36, 0, 0); }
        Obj o = {}; for (float &x : o.color) x = 1; set(o); bind(r[1], 0, W / 2, H / 2); full(copy, s[0]);
        for (int k = 0; k < 4; k++) { c->PSSetShaderResources(0, 1, z); o.color[0] = k & 1 ? 0 : 2.f / W; o.color[1] = k & 1 ? 2.f / H : 0; set(o); bind(r[2 - (k & 1)], 0, W / 2, H / 2); full(blur, s[1 + (k & 1)]); }
        bind(rtv, 0, W, H); full(tone, s[0]); for (float &x : o.color) x = .15f; set(o); c->OMSetBlendState(add, 0, ~0u); full(copy, s[1]); c->OMSetBlendState(0, 0, ~0u); present(); }; }
    if (n == "compute") {
      if (sm5()) { auto b = hlsl(compute11, "cs", "cs_5_0"); ID3D11ComputeShader *cs; OK(d->CreateComputeShader(b->GetBufferPointer(), b->GetBufferSize(), 0, &cs)); auto p = ps("psCopy"); ID3D11ShaderResourceView *s[2]; ID3D11UnorderedAccessView *u[2];
        for (int i = 0; i < 2; i++) { auto t = texture(1024, 1024, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS, D3D11_USAGE_DEFAULT, texels(1024, 1024, 1).data()); s[i] = srv(t); OK(d->CreateUnorderedAccessView(t, 0, &u[i])); }
        auto start = srv(texture(1024, 1024, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_SHADER_RESOURCE, D3D11_USAGE_IMMUTABLE, texels(1024, 1024, 1).data()));
        return [=](int f) { ID3D11UnorderedAccessView *nu = 0; ID3D11ShaderResourceView *ns = 0; c->CSSetShader(cs, 0, 0); for (int i = 0; i < 20; i++) { c->CSSetUnorderedAccessViews(0, 1, &nu, 0); c->CSSetShaderResources(0, 1, i ? &s[i & 1] : &start); c->CSSetUnorderedAccessViews(0, 1, &u[~i & 1], 0); c->Dispatch(128, 128, 1); } c->CSSetUnorderedAccessViews(0, 1, &nu, 0); c->CSSetShaderResources(0, 1, &ns);
          begin(rtv, 0); Obj o = {}; for (float &x : o.color) x = 1; set(o); full(p, s[0]); present(); }; }
      D3D11_FEATURE_DATA_D3D10_X_HARDWARE_OPTIONS x = {}; d->CheckFeatureSupport(D3D11_FEATURE_D3D10_X_HARDWARE_OPTIONS, &x, sizeof x); if (!x.ComputeShaders_Plus_RawAndStructuredBuffers_Via_Shader_4_x) fail("no compute shaders", E_NOTIMPL);
      fail("compute 4.x is there but not tested", E_NOTIMPL); }
    if (n == "readback") { auto p = ps("ps"); auto st = texture(W, H, DXGI_FORMAT_R8G8B8A8_UNORM, 0, D3D11_USAGE_STAGING); auto sink = std::make_shared<vector<char>>(W * 4);
      return [=](int f) { begin(rtv, dsv); mesh(p); for (int i = 0; i < 50; i++) { set(obj(i, 50, f)); c->PSSetShaderResources(0, 1, &tex[i & 7]); c->DrawIndexed(36, 0, 0); } c->CopyResource(st, rt); D3D11_MAPPED_SUBRESOURCE m; OK(c->Map(st, 0, D3D11_MAP_READ, 0, &m)); for (int y = 0; y < H; y++) memcpy(sink->data(), (char *)m.pData + y * m.RowPitch, W * 4); c->Unmap(st, 0); present(); }; }
    fail("unknown load", 0); return {}; }
  void test(const string &n) { vector<double> t; double first, ms; auto f = load(n); run(f, t, first, ms); if (made) { char b[64]; sprintf_s(b, "  GPU %.1f frames behind", behind / made); note = b; } f(7);
    auto st = texture(W, H, DXGI_FORMAT_R8G8B8A8_UNORM, 0, D3D11_USAGE_STAGING); c->CopyResource(st, rt); D3D11_MAPPED_SUBRESOURCE m; OK(c->Map(st, 0, D3D11_MAP_READ, 0, &m));
    vector<uint8_t> bgr(W * H * 4); for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) { const uint8_t *s = (uint8_t *)m.pData + y * m.RowPitch + x * 4; uint8_t *q = &bgr[(y * W + x) * 4]; q[0] = s[2]; q[1] = s[1]; q[2] = s[0]; q[3] = 255; }
    result(t, first, ms, bgr.data(), W * 4); }
  void caps() {
    ID3D11Device *x; IDXGIDevice *g; IDXGIAdapter *a; DXGI_ADAPTER_DESC ad; d->QueryInterface(&g); g->GetAdapter(&a); a->GetDesc(&ad); (void)x; D3D11_FEATURE_DATA_THREADING th; d->CheckFeatureSupport(D3D11_FEATURE_THREADING, &th, sizeof th); D3D11_FEATURE_DATA_D3D11_OPTIONS o = {}; d->CheckFeatureSupport(D3D11_FEATURE_D3D11_OPTIONS, &o, sizeof o);
    printf("D3D11 %ls, level %x, %zu MB, create in threads %d, command lists %d, options", ad.Description, fl, ad.DedicatedVideoMemory >> 20, th.DriverConcurrentCreates, th.DriverCommandLists); for (u32 i = 0; i < sizeof o / 4; i++) printf(" %d", ((BOOL *)&o)[i]); printf("\nformat: support, MSAA 2 4 8\n");
    for (int f = 1; f < 116; f++) { u32 s = 0, q[3] = {}; d->CheckFormatSupport((DXGI_FORMAT)f, &s); for (int k = 0; k < 3; k++) d->CheckMultisampleQualityLevels((DXGI_FORMAT)f, 2 << k, &q[k]); printf("%3d:%08x,%u%u%u%s", f, s, q[0], q[1], q[2], f % 6 ? "  " : "\n"); } puts(""); }
};

// ---------------------------------------------------------------- Direct3D 9
static const char *shaders9 = R"(
float4x4 wvp : register(c0); float4x4 world : register(c4); float4 color : register(c0); sampler2D tex : register(s0);
struct VO { float4 p : POSITION; float3 n : TEXCOORD1; float2 t : TEXCOORD0; };
VO vs(float3 p : POSITION, float3 n : NORMAL, float2 t : TEXCOORD0) { VO o; o.p = mul(mul(float4(p, 1), world), wvp); o.n = mul(n, (float3x3)world); o.t = t; return o; }
float4 ps(VO i) : COLOR { float d = saturate(dot(normalize(i.n), normalize(float3(.4, .8, -.45)))) * .8 + .2; return float4(tex2D(tex, i.t).rgb * color.rgb * d, 1); }
float4 psHeavy(VO i) : COLOR { float2 z = 0, c = (i.t - float2(.72, .5)) * float2(3.2, 1.8) * color.x; float n = 0; [loop] for (int k = 0; k < 200; k++) { z = float2(z.x * z.x - z.y * z.y, 2 * z.x * z.y) + c; n += dot(z, z) < 4 ? 1 : 0; z = clamp(z, -8, 8); } n /= 200; return float4(n, frac(n * 7), frac(n * 23), 1); }
float4 psCopy(VO i) : COLOR { return float4(tex2D(tex, i.t).rgb, 1); }
)";
struct D9 {
  IDirect3D9 *o; IDirect3DDevice9 *d; IDirect3DSurface9 *rt, *back, *sys; IDirect3DVertexDeclaration9 *vd; IDirect3DVertexShader9 *vs; IDirect3DVertexBuffer9 *vb; IDirect3DIndexBuffer9 *ib; vector<IDirect3DTexture9 *> tex;
  void init(bool full) { o = Direct3DCreate9(D3D_SDK_VERSION); D3DPRESENT_PARAMETERS p = {}; p.BackBufferWidth = W; p.BackBufferHeight = H; p.BackBufferFormat = D3DFMT_X8R8G8B8; p.BackBufferCount = 1; p.SwapEffect = D3DSWAPEFFECT_DISCARD; p.hDeviceWindow = window(); p.Windowed = !full; p.EnableAutoDepthStencil = TRUE; p.AutoDepthStencilFormat = D3DFMT_D24S8; p.PresentationInterval = D3DPRESENT_INTERVAL_IMMEDIATE;
    OK(o->CreateDevice(0, D3DDEVTYPE_HAL, p.hDeviceWindow, D3DCREATE_HARDWARE_VERTEXPROCESSING | D3DCREATE_FPU_PRESERVE, &p, &d)); OK(d->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &back)); OK(d->CreateRenderTarget(W, H, D3DFMT_X8R8G8B8, D3DMULTISAMPLE_NONE, 0, FALSE, &rt, 0)); OK(d->CreateOffscreenPlainSurface(W, H, D3DFMT_X8R8G8B8, D3DPOOL_SYSTEMMEM, &sys, 0));
    D3DVERTEXELEMENT9 e[] = { { 0, 0, D3DDECLTYPE_FLOAT3, 0, D3DDECLUSAGE_POSITION, 0 }, { 0, 12, D3DDECLTYPE_FLOAT3, 0, D3DDECLUSAGE_NORMAL, 0 }, { 0, 24, D3DDECLTYPE_FLOAT2, 0, D3DDECLUSAGE_TEXCOORD, 0 }, D3DDECL_END() }; OK(d->CreateVertexDeclaration(e, &vd)); OK(d->CreateVertexShader((DWORD *)hlsl(shaders9, "vs", "vs_3_0")->GetBufferPointer(), &vs));
    vector<V> v; vector<uint16_t> ix; box(v, ix); void *q; OK(d->CreateVertexBuffer((u32)(v.size() * sizeof(V)), D3DUSAGE_WRITEONLY, 0, D3DPOOL_DEFAULT, &vb, 0)); vb->Lock(0, 0, &q, 0); memcpy(q, v.data(), v.size() * sizeof(V)); vb->Unlock(); OK(d->CreateIndexBuffer((u32)ix.size() * 2, D3DUSAGE_WRITEONLY, D3DFMT_INDEX16, D3DPOOL_DEFAULT, &ib, 0)); ib->Lock(0, 0, &q, 0); memcpy(q, ix.data(), ix.size() * 2); ib->Unlock();
    for (int i = 0; i < 8; i++) { IDirect3DTexture9 *t; OK(d->CreateTexture(256, 256, 1, 0, D3DFMT_A8R8G8B8, D3DPOOL_MANAGED, &t, 0)); auto x = texels(256, 256, i); D3DLOCKED_RECT r; t->LockRect(0, &r, 0, 0); for (int y = 0; y < 256; y++) memcpy((char *)r.pBits + y * r.Pitch, &x[y * 256], 1024); t->UnlockRect(0); tex.push_back(t); } }
  IDirect3DPixelShader9 *ps(const char *e) { IDirect3DPixelShader9 *p; OK(d->CreatePixelShader((DWORD *)hlsl(shaders9, e, "ps_3_0")->GetBufferPointer(), &p)); return p; }
  void begin(bool shaders, IDirect3DPixelShader9 *p, IDirect3DSurface9 *to = 0) { d->SetRenderTarget(0, to ? to : rt); d->Clear(0, 0, D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER, 0xff1a2640, 1, 0); d->BeginScene(); d->SetVertexDeclaration(vd); d->SetVertexShader(shaders ? vs : 0); d->SetPixelShader(p); d->SetStreamSource(0, vb, 0, sizeof(V)); d->SetIndices(ib); d->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE); d->SetRenderState(D3DRS_LIGHTING, !shaders);
    d->SetSamplerState(0, D3DSAMP_MINFILTER, D3DTEXF_LINEAR); d->SetSamplerState(0, D3DSAMP_MAGFILTER, D3DTEXF_LINEAR); }
  void present() { d->EndScene(); d->StretchRect(rt, 0, back, 0, D3DTEXF_NONE); OK(d->Present(0, 0, 0, 0)); }
  static const M &vp() { static const M m = mul(view(-.75f, 0, 0, 34), persp(2.1f, 1, 100)); return m; }
  static M t(const M &a) { M r; for (int i = 0; i < 16; i++) r.m[i] = a.m[(i & 3) * 4 + i / 4]; return r; }
  void place(const M &world, int i) { M a = t(vp()), b = t(world); d->SetVertexShaderConstantF(0, a.m, 4); d->SetVertexShaderConstantF(4, b.m, 4); float c[] = { .5f + (i % 3) * .25f, .5f + (i % 4) * .16f, .5f + (i % 5) * .12f, 1 }; d->SetPixelShaderConstantF(0, c, 1); }
  void fill() { M id = {{ 1,0,0,0, 0,1,0,0, 0,0,0,0, 0,0,.5f,1 }}; id = t(id); d->SetVertexShaderConstantF(0, id.m, 4); M one = {{ 1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1 }}; d->SetVertexShaderConstantF(4, one.m, 4); d->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 24, 24, 2); }
  std::function<void(int)> load(const string &n) {
    if (n == "9-draws") { auto p = ps("ps"); return [=](int f) { begin(true, p); for (int i = 0; i < 3000; i++) { place(object(i, 3000, f), i); d->SetTexture(0, tex[i & 7]); d->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 24, 0, 12); } present(); }; }
    if (n == "9-fixed") return [=](int f) { begin(false, 0); d->SetTransform(D3DTS_VIEW, (D3DMATRIX *)&vp()); M id = {{ 1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1 }}; d->SetTransform(D3DTS_PROJECTION, (D3DMATRIX *)&id); D3DLIGHT9 l = { D3DLIGHT_DIRECTIONAL, { 1, 1, 1, 1 }, {}, { .2f, .2f, .2f, 1 }, {}, { -.4f, -.8f, .45f } }; d->SetLight(0, &l); d->LightEnable(0, TRUE);
        for (int i = 0; i < 2000; i++) { M w = object(i, 2000, f); d->SetTransform(D3DTS_WORLD, (D3DMATRIX *)&w); D3DMATERIAL9 m = { { .5f + (i % 3) * .25f, .5f + (i % 4) * .16f, .5f + (i % 5) * .12f, 1 }, { 1, 1, 1, 1 } }; d->SetMaterial(&m); d->SetTexture(0, tex[i & 7]); d->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 24, 0, 12); } present(); };
    if (n == "9-vertices") { auto p = ps("ps"); enum { N = 1998, B = 200 }; IDirect3DVertexBuffer9 *dyn; OK(d->CreateVertexBuffer(N * B * sizeof(V), D3DUSAGE_DYNAMIC | D3DUSAGE_WRITEONLY, 0, D3DPOOL_DEFAULT, &dyn, 0)); auto src = std::make_shared<vector<V>>(N * B); for (int i = 0; i < N * B; i++) { V &v = (*src)[i]; int q = i / 3; float x = q % 577 * .07f - 20, z = q / 577 * .16f - 18; v = { { x + (i % 3 == 1) * .06f, 0, z + (i % 3 == 2) * .14f }, { 0, 1, 0 }, { x, z } }; }
      return [=](int f) { begin(true, p); d->SetStreamSource(0, dyn, 0, sizeof(V)); d->SetTexture(0, tex[0]); place({{ 1,0,0,0, 0,1,0,0, 0,0,1,0, 0,sinf(f * .1f),0,1 }}, 0); for (int i = 0; i < B; i++) { void *q; OK(dyn->Lock(i * N * sizeof(V), N * sizeof(V), &q, i ? D3DLOCK_NOOVERWRITE : D3DLOCK_DISCARD)); memcpy(q, &(*src)[i * N], N * sizeof(V)); dyn->Unlock(); d->DrawPrimitive(D3DPT_TRIANGLELIST, i * N, N / 3); } present(); }; }
    if (n == "9-textures") { auto p = ps("ps"); IDirect3DTexture9 *a, *b; OK(d->CreateTexture(2048, 2048, 1, D3DUSAGE_DYNAMIC, D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &a, 0)); OK(d->CreateTexture(2048, 1024, 1, 0, D3DFMT_A8R8G8B8, D3DPOOL_MANAGED, &b, 0)); auto s = std::make_shared<vector<u32>>(texels(2048, 2064, 3));
      return [=](int f) { const u32 *q = s->data() + f % 16 * 2048; D3DLOCKED_RECT r; OK(a->LockRect(0, &r, 0, D3DLOCK_DISCARD)); for (int y = 0; y < 2048; y++) memcpy((char *)r.pBits + y * r.Pitch, q + y * 2048, 8192); a->UnlockRect(0); OK(b->LockRect(0, &r, 0, 0)); for (int y = 0; y < 1024; y++) memcpy((char *)r.pBits + y * r.Pitch, q + y * 2048, 8192); b->UnlockRect(0);
        begin(true, p); for (int i = 0; i < 2; i++) { place(object(i, 2, f), i); d->SetTexture(0, i ? b : a); d->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 24, 0, 12); } present(); }; }
    if (n == "9-pixels") { auto p = ps("psHeavy"); return [=](int f) { begin(true, p); float c[] = { 1.f / (1 + f % 50 * .05f), 0, 0, 0 }; d->SetPixelShaderConstantF(0, c, 1); fill(); present(); }; }
    if (n == "9-float") { auto p = ps("ps"), q = ps("psCopy"); IDirect3DTexture9 *a; IDirect3DSurface9 *b; OK(d->CreateTexture(W, H, 1, D3DUSAGE_RENDERTARGET, D3DFMT_A16B16G16R16F, D3DPOOL_DEFAULT, &a, 0)); OK(a->GetSurfaceLevel(0, &b));
      return [=](int f) { begin(true, p, b); for (int i = 0; i < 300; i++) { place(object(i, 300, f), i); d->SetTexture(0, tex[i & 7]); d->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 24, 0, 12); } d->EndScene(); d->SetTexture(0, 0); begin(true, q); d->SetTexture(0, a); fill(); d->SetTexture(0, 0); present(); }; }
    if (n == "9-readback") { auto p = ps("ps"); return [=](int f) { begin(true, p); for (int i = 0; i < 50; i++) { place(object(i, 50, f), i); d->SetTexture(0, tex[i & 7]); d->DrawIndexedPrimitive(D3DPT_TRIANGLELIST, 0, 0, 24, 0, 12); } OK(d->GetRenderTargetData(rt, sys)); D3DLOCKED_RECT r; OK(sys->LockRect(&r, 0, D3DLOCK_READONLY)); char line[W * 4]; for (int y = 0; y < H; y++) memcpy(line, (char *)r.pBits + y * r.Pitch, W * 4); sys->UnlockRect(); present(); }; }
    fail("unknown load", 0); return {}; }
  void test(const string &n) { vector<double> t; double first, ms; auto f = load(n); run(f, t, first, ms); f(7); OK(d->GetRenderTargetData(rt, sys)); D3DLOCKED_RECT r; OK(sys->LockRect(&r, 0, D3DLOCK_READONLY)); vector<uint8_t> p(W * H * 4); for (int y = 0; y < H; y++) memcpy(&p[y * W * 4], (char *)r.pBits + y * r.Pitch, W * 4); for (size_t i = 3; i < p.size(); i += 4) p[i] = 255; result(t, first, ms, p.data(), W * 4); }
  void caps() { D3DCAPS9 c; D3DADAPTER_IDENTIFIER9 id; o->GetAdapterIdentifier(0, 0, &id); d->GetDeviceCaps(&c); printf("D3D9 %s, vs %x ps %x, caps2 %08x devcaps %08x tex %ux%u, targets %u, MSAA", id.Description, c.VertexShaderVersion & 0xffff, c.PixelShaderVersion & 0xffff, c.Caps2, c.DevCaps, c.MaxTextureWidth, c.MaxTextureHeight, c.NumSimultaneousRTs); for (int s : { 2, 4, 8 }) printf(" %d:%d", s, SUCCEEDED(o->CheckDeviceMultiSampleType(0, D3DDEVTYPE_HAL, D3DFMT_A8R8G8B8, TRUE, (D3DMULTISAMPLE_TYPE)s, 0))); puts(""); }
};

int main(int n, char **a) {
  the_name = n > 1 ? a[1] : "caps"; if (n > 2) seconds = atof(a[2]); if (the_name == "busy") for (double e = now() + seconds * 1000; now() < e;); if (the_name == "busy") return 0; if (n > 3) picture_file = a[3]; SetProcessDPIAware();
  string how = the_name.substr(0, 5), t = the_name; bool warp = how == "warp-", flip = how == "flip-", full = how == "full-"; if (warp || flip || full) t = t.substr(5);
  if (t != "caps" && t[0] != '9') { D11 *d = new D11; d->init(warp, flip, full); d->test(t); if (full) d->sc->SetFullscreenState(FALSE, 0); }
  else if (t != "caps") { D9 *d = new D9; d->init(full); d->test(t); d->d->Release(); }
  else { D11 *d = new D11; d->init(warp, false, false); d->caps(); if (!warp) { D9 *e = new D9; e->init(false); e->caps(); } }
  fflush(stdout); ExitProcess(0); }
