// hang.exe ROUNDS [compute] : a pixel shader over a full picture that turns ROUNDS times 65536 loops in each pixel, then a check with
// a compute shader that the graphics card still answers right. A huge number makes the GPU hang, as a broken shader in a game does.
// "compute" makes a compute shader hang instead. macOS stops an endless pixel shader at once, an endless compute shader never.
#include <d3d11.h>
#include <d3dcompiler.h>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

static const char *code =
    "cbuffer c : register(b0) { uint rounds; uint add; };\n"
    "RWStructuredBuffer<uint> b : register(u0);\n"
    "[numthreads(64, 1, 1)] void main(uint3 i : SV_DispatchThreadID) {\n"
    "  uint x = i.x + add;\n"
    "  [loop] for (uint r = 0; r < rounds; r++) [loop] for (uint n = 0; n < 65536; n++) x = x * 1664525u + 1013904223u + n;\n"
    "  b[i.x] = x;\n"
    "}\n";

static uint32_t expected(uint32_t i, uint32_t rounds, uint32_t add) {
  uint32_t x = i + add;
  for (uint32_t r = 0; r < rounds; r++) for (uint32_t n = 0; n < 65536; n++) x = x * 1664525u + 1013904223u + n;
  return x;
}

// Returns the number of wrong answers, or -1 with a message.
static int round_trip(uint32_t rounds, bool check) {
  ID3D11Device *d = nullptr; ID3D11DeviceContext *c = nullptr;
  HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, nullptr, 0, D3D11_SDK_VERSION, &d, nullptr, &c);
  if (FAILED(hr)) { printf("no device 0x%08lx\n", (unsigned long)hr); return -1; }
  ID3DBlob *blob = nullptr, *err = nullptr;
  if (FAILED(D3DCompile(code, strlen(code), nullptr, nullptr, nullptr, "main", "cs_5_0", 0, 0, &blob, &err))) {
    printf("shader: %s\n", err ? (const char *)err->GetBufferPointer() : "?"); return -1;
  }
  ID3D11ComputeShader *cs = nullptr; ID3D11Buffer *buf = nullptr, *back = nullptr, *cb = nullptr; ID3D11UnorderedAccessView *u = nullptr;
  const UINT count = 65536; const uint32_t constants[4] = {rounds, 7, 0, 0};
  D3D11_BUFFER_DESC bd = {count * 4, D3D11_USAGE_DEFAULT, D3D11_BIND_UNORDERED_ACCESS, 0, D3D11_RESOURCE_MISC_BUFFER_STRUCTURED, 4};
  D3D11_BUFFER_DESC sd = {count * 4, D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0, 0};
  D3D11_BUFFER_DESC kd = {16, D3D11_USAGE_DEFAULT, D3D11_BIND_CONSTANT_BUFFER, 0, 0, 0}; D3D11_SUBRESOURCE_DATA ki = {constants, 0, 0};
  d->CreateComputeShader(blob->GetBufferPointer(), blob->GetBufferSize(), nullptr, &cs);
  d->CreateBuffer(&bd, nullptr, &buf); d->CreateBuffer(&sd, nullptr, &back); d->CreateBuffer(&kd, &ki, &cb);
  if (!cs || !buf || !back || !cb || FAILED(d->CreateUnorderedAccessView(buf, nullptr, &u))) { printf("no objects\n"); return -1; }
  c->CSSetShader(cs, nullptr, 0); c->CSSetConstantBuffers(0, 1, &cb); c->CSSetUnorderedAccessViews(0, 1, &u, nullptr);
  ULONGLONG t = GetTickCount64();
  c->Dispatch(count / 64, 1, 1); c->CopyResource(back, buf);
  D3D11_MAPPED_SUBRESOURCE m = {};
  hr = c->Map(back, 0, D3D11_MAP_READ, 0, &m);
  printf("rounds %u: map 0x%08lx, device 0x%08lx, %llu ms\n", rounds, (unsigned long)hr,
         (unsigned long)d->GetDeviceRemovedReason(), (unsigned long long)(GetTickCount64() - t));
  int wrong = 0;
  if (SUCCEEDED(hr)) {
    if (check) for (UINT i = 0; i < count; i += 257) wrong += ((const uint32_t *)m.pData)[i] != expected(i, rounds, 7);
    c->Unmap(back, 0);
  } else wrong = -1;
  fflush(stdout);
  u->Release(); cb->Release(); back->Release(); buf->Release(); cs->Release(); c->Release(); d->Release();
  return wrong;
}

// Draws the picture with the long pixel shader and reads one pixel back.
static void draw(uint32_t rounds) {
  static const char *text =
      "cbuffer c : register(b0) { uint rounds; };\n"
      "float4 vs(uint i : SV_VertexID) : SV_Position { return float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, 0, 1); }\n"
      "float4 ps(float4 p : SV_Position) : SV_Target { uint x = (uint)p.x;\n"
      "  [loop] for (uint r = 0; r < rounds; r++) [loop] for (uint n = 0; n < 65536; n++) x = x * 1664525u + 1013904223u + n;\n"
      "  return (x & 255) / 255.0; }\n";
  ID3D11Device *d = nullptr; ID3D11DeviceContext *c = nullptr; ID3DBlob *v = nullptr, *p = nullptr;
  if (FAILED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, nullptr, 0, D3D11_SDK_VERSION, &d, nullptr, &c)) ||
      FAILED(D3DCompile(text, strlen(text), nullptr, nullptr, nullptr, "vs", "vs_4_0", 0, 0, &v, nullptr)) ||
      FAILED(D3DCompile(text, strlen(text), nullptr, nullptr, nullptr, "ps", "ps_4_0", 0, 0, &p, nullptr))) { printf("draw: no device or shader\n"); return; }
  const UINT constants[4] = {rounds, 0, 0, 0}; D3D11_SUBRESOURCE_DATA ki = {constants, 0, 0};
  D3D11_BUFFER_DESC kd = {16, D3D11_USAGE_DEFAULT, D3D11_BIND_CONSTANT_BUFFER, 0, 0, 0};
  D3D11_TEXTURE2D_DESC td = {1920, 1080, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, {1, 0}, D3D11_USAGE_DEFAULT, D3D11_BIND_RENDER_TARGET, 0, 0}, sd = td;
  sd.Usage = D3D11_USAGE_STAGING; sd.BindFlags = 0; sd.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  ID3D11VertexShader *vs = nullptr; ID3D11PixelShader *ps = nullptr; ID3D11Buffer *cb = nullptr; ID3D11Texture2D *t = nullptr, *back = nullptr;
  ID3D11RenderTargetView *rt = nullptr; d->CreateVertexShader(v->GetBufferPointer(), v->GetBufferSize(), nullptr, &vs);
  d->CreatePixelShader(p->GetBufferPointer(), p->GetBufferSize(), nullptr, &ps); d->CreateBuffer(&kd, &ki, &cb);
  d->CreateTexture2D(&td, nullptr, &t); d->CreateTexture2D(&sd, nullptr, &back);
  if (!vs || !ps || !cb || !t || !back || FAILED(d->CreateRenderTargetView(t, nullptr, &rt))) { printf("draw: no objects\n"); return; }
  D3D11_VIEWPORT vp = {0, 0, 1920, 1080, 0, 1}; c->RSSetViewports(1, &vp); c->OMSetRenderTargets(1, &rt, nullptr);
  c->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST); c->VSSetShader(vs, nullptr, 0); c->PSSetShader(ps, nullptr, 0);
  c->PSSetConstantBuffers(0, 1, &cb); ULONGLONG b = GetTickCount64(); c->Draw(3, 0); c->CopyResource(back, t);
  D3D11_MAPPED_SUBRESOURCE m = {}; HRESULT hr = c->Map(back, 0, D3D11_MAP_READ, 0, &m);
  printf("draw, rounds %u: map 0x%08lx, device 0x%08lx, %llu ms\n", rounds, (unsigned long)hr,
         (unsigned long)d->GetDeviceRemovedReason(), (unsigned long long)(GetTickCount64() - b));
  if (rounds == 1 && SUCCEEDED(hr)) printf("draw: %s\n", *(const uint8_t *)m.pData == (expected(0, 1, 0) & 255) ? "right" : "WRONG"); // pixel 0
  fflush(stdout);
}

int main(int n, char **a) {
  uint32_t rounds = n > 1 ? strtoul(a[1], nullptr, 10) : 1;
  printf("before: wrong %d\n", round_trip(1, true));
  if (n > 2 && !strcmp(a[2], "compute")) round_trip(rounds, false); else draw(rounds);
  Sleep(rounds > 1 ? 3000 : 0);
  for (int i = 0; i < 5; i++) {
    int w = round_trip(1, true);
    printf("after: wrong %d\n", w); fflush(stdout);
    if (w == 0) break;
    Sleep(3000);
  }
}
