// Draws with constants that were set once, and presents a stretched picture in between: the graphics card of WVM has to put
// the constants back after a present. Prints how many pictures had a wrong quarter. Started by present.ps1.
#define NOMINMAX
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <string.h>
#include <initializer_list>
#define OK(x) do { HRESULT h_=(x); if (FAILED(h_)) { printf("FAILED %s %08x\n", #x, (unsigned)h_); fflush(stdout); ExitProcess(1); } } while (0)
enum { W = 320, H = 240 };
static const char *src = R"(
cbuffer V : register(b0) { float4 rect; };
cbuffer P : register(b0) { float4 color; };
float4 vs(float2 p : POSITION) : SV_Position { return float4(p * rect.xy + rect.zw, 0, 1); }
float4 ps() : SV_Target { return color; } )";
int main(int argc, char **argv)
{
    double secs = argc > 1 ? atof(argv[1]) : 10;
    WNDCLASSA wc = { 0, DefWindowProcA, 0, 0, GetModuleHandle(0), 0, 0, 0, 0, "wvm-present" };
    RegisterClassA(&wc);
    HWND win = CreateWindowExA(WS_EX_NOACTIVATE, "wvm-present", "present", WS_POPUP | WS_VISIBLE, 40, 40, 2 * W, 2 * H, 0, 0, wc.hInstance, 0);
    DXGI_SWAP_CHAIN_DESC sd = {};
    sd.BufferDesc.Width = W; sd.BufferDesc.Height = H; sd.BufferDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    sd.SampleDesc.Count = 1; sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT; sd.BufferCount = 1; sd.OutputWindow = win; sd.Windowed = TRUE;
    ID3D11Device *d; ID3D11DeviceContext *c; IDXGISwapChain *sc; D3D_FEATURE_LEVEL fl;
    OK(D3D11CreateDeviceAndSwapChain(0, D3D_DRIVER_TYPE_HARDWARE, 0, 0, 0, 0, D3D11_SDK_VERSION, &sd, &sc, &d, &fl, &c));
    ID3DBlob *vb, *pb, *er = 0;
    OK(D3DCompile(src, strlen(src), 0, 0, 0, "vs", "vs_4_0", 0, 0, &vb, &er));
    OK(D3DCompile(src, strlen(src), 0, 0, 0, "ps", "ps_4_0", 0, 0, &pb, &er));
    ID3D11VertexShader *vs; ID3D11PixelShader *ps; ID3D11InputLayout *il;
    OK(d->CreateVertexShader(vb->GetBufferPointer(), vb->GetBufferSize(), 0, &vs));
    OK(d->CreatePixelShader(pb->GetBufferPointer(), pb->GetBufferSize(), 0, &ps));
    D3D11_INPUT_ELEMENT_DESC ie = { "POSITION", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0 };
    OK(d->CreateInputLayout(&ie, 1, vb->GetBufferPointer(), vb->GetBufferSize(), &il));
    ID3D11Texture2D *bb, *st; ID3D11RenderTargetView *rv;
    OK(sc->GetBuffer(0, __uuidof(ID3D11Texture2D), (void **)&bb));
    OK(d->CreateRenderTargetView(bb, 0, &rv));
    D3D11_TEXTURE2D_DESC td; bb->GetDesc(&td);
    td.Usage = D3D11_USAGE_STAGING; td.BindFlags = 0; td.CPUAccessFlags = D3D11_CPU_ACCESS_READ; td.MiscFlags = 0;
    OK(d->CreateTexture2D(&td, 0, &st));
    static const float quad[12] = { 0, 1, 1, 0, 0, 0, 0, 1, 1, 1, 1, 0 }, rect[4] = { 2, 2, -1, -1 }, color[4] = { 0, 1, 0, 1 };
    D3D11_BUFFER_DESC bd = { sizeof(quad), D3D11_USAGE_IMMUTABLE, D3D11_BIND_VERTEX_BUFFER };
    D3D11_SUBRESOURCE_DATA sr = { quad }; ID3D11Buffer *q, *cv, *cp;
    OK(d->CreateBuffer(&bd, &sr, &q));
    bd.ByteWidth = 16; bd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    sr.pSysMem = rect; OK(d->CreateBuffer(&bd, &sr, &cv));
    sr.pSysMem = color; OK(d->CreateBuffer(&bd, &sr, &cp));
    D3D11_RASTERIZER_DESC rd = { D3D11_FILL_SOLID, D3D11_CULL_NONE }; rd.DepthClipEnable = 1;
    ID3D11RasterizerState *rs; OK(d->CreateRasterizerState(&rd, &rs)); c->RSSetState(rs);
    D3D11_VIEWPORT vp = { 0, 0, W, H, 0, 1 }; UINT stride = 8, off = 0;
    c->RSSetViewports(1, &vp); c->IASetInputLayout(il); c->IASetVertexBuffers(0, 1, &q, &stride, &off);
    c->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    c->VSSetShader(vs, 0, 0); c->PSSetShader(ps, 0, 0); c->VSSetConstantBuffers(0, 1, &cv); c->PSSetConstantBuffers(0, 1, &cp);
    unsigned n = 0, bad = 0; DWORD t0 = GetTickCount();
    while (GetTickCount() - t0 < secs * 1000) {
        float black[4] = { 0, 0, 0, 1 }; D3D11_MAPPED_SUBRESOURCE m; MSG msg; unsigned got[4], i = 0, wrong = 0;
        while (PeekMessageA(&msg, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
        c->OMSetRenderTargets(1, &rv, 0); c->ClearRenderTargetView(rv, black); c->Draw(6, 0);
        c->CopyResource(st, bb); OK(c->Map(st, 0, D3D11_MAP_READ, 0, &m));
        for (int y : { H / 4, 3 * H / 4 }) for (int x : { W / 4, 3 * W / 4 }) {
            got[i] = *(unsigned *)((char *)m.pData + y * m.RowPitch + x * 4); wrong |= (got[i] != 0xff00ff00u) << i; i++;
        }
        c->Unmap(st, 0); n++;
        if (wrong && bad++ < 3) printf("picture %u wrong quarters %x: %08x %08x %08x %08x\n", n, wrong, got[0], got[1], got[2], got[3]);
        OK(sc->Present(0, 0));
    }
    printf("pictures %u wrong %u\n", n, bad);
    return bad != 0;
}
