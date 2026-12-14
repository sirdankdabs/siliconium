// Offscreen i686 D3D11 regression test. Each column needs a distinct pipeline.
// Clear to black, draw once per pipeline, and read back before any retry.
#include <d3d11.h>
#include <d3dcompiler.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <array>

static void check(HRESULT hr, int line) {
    if (FAILED(hr)) {
        std::fprintf(stderr, "line %d HRESULT %08lx\n", line, static_cast<unsigned long>(hr));
        std::exit(2);
    }
}
#define CHECK(x) check((x), __LINE__)
static ID3DBlob *compile(const char *source, const char *target) {
    ID3DBlob *code = nullptr, *errors = nullptr;
    HRESULT hr = D3DCompile(source, std::strlen(source), nullptr, nullptr, nullptr, "main", target, 0, 0, &code, &errors);
    if (errors) {
        std::fprintf(stderr, "%s\n", (char *)errors->GetBufferPointer());
        errors->Release();
    }
    CHECK(hr);
    return code;
}
static double now() {
    LARGE_INTEGER ticks, freq;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&ticks);
    return ticks.QuadPart * 1000.0 / freq.QuadPart;
}
int main() {
    constexpr unsigned n = 24, repeats = 100;
    ID3D11Device *dev = nullptr;
    ID3D11DeviceContext *ctx = nullptr;
    CHECK(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, nullptr, 0,
                            D3D11_SDK_VERSION, &dev, nullptr, &ctx));
    D3D11_TEXTURE2D_DESC desc = {};
    desc.Width = n; desc.Height = 1; desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    ID3D11Texture2D *rt, *staging;
    ID3D11RenderTargetView *view;
    CHECK(dev->CreateTexture2D(&desc, nullptr, &rt));
    CHECK(dev->CreateRenderTargetView(rt, nullptr, &view));
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    CHECK(dev->CreateTexture2D(&desc, nullptr, &staging));
    auto *v = compile("float4 main(uint i:SV_VertexID):SV_Position {"
                      "return float4(float(i & 1u)*4.0-1.0,1.0-float(i & 2u)*2.0,0.5,1.0);}", "vs_5_0");
    ID3D11VertexShader *vs;
    CHECK(dev->CreateVertexShader(v->GetBufferPointer(), v->GetBufferSize(), nullptr, &vs));
    v->Release();
    // Change the expected color for independent first-use runs without
    // removing a user's Metal cache. Green always distinguishes a drawn pixel.
    auto *seed = std::getenv("BO2_TEST_BLUE");
    unsigned blue = seed ? std::strtoul(seed, nullptr, 10) & 255u : 0;
    const bool textured = std::getenv("BO2_TEST_TEXTURE") != nullptr;
    ID3D11ShaderResourceView *srv = nullptr;
    ID3D11SamplerState *sampler = nullptr;
    ID3D11Buffer *indices = nullptr, *args = nullptr;
    if (textured) {
        const unsigned char texel[] = {255,173,255,255};
        desc.Width = desc.Height = 1;
        desc.Usage = D3D11_USAGE_IMMUTABLE;
        desc.CPUAccessFlags = 0;
        desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        D3D11_SUBRESOURCE_DATA init{texel,4,0};
        ID3D11Texture2D *texture;
        CHECK(dev->CreateTexture2D(&desc, &init, &texture));
        CHECK(dev->CreateShaderResourceView(texture, nullptr, &srv));
        texture->Release();
        D3D11_SAMPLER_DESC sd{};
        sd.AddressU = sd.AddressV = sd.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
        sd.Filter = D3D11_FILTER_MIN_MAG_MIP_POINT;
        sd.ComparisonFunc = D3D11_COMPARISON_NEVER;
        sd.MaxAnisotropy = 1;
        CHECK(dev->CreateSamplerState(&sd, &sampler));
        ctx->PSSetShaderResources(0, 1, &srv);
        ctx->PSSetSamplers(0, 1, &sampler);
        const UINT indexData[] = {0,1,2};
        D3D11_BUFFER_DESC bd{};
        bd.ByteWidth = sizeof(indexData);
        bd.BindFlags = D3D11_BIND_INDEX_BUFFER;
        init = {indexData,0,0};
        CHECK(dev->CreateBuffer(&bd, &init, &indices));
        ctx->IASetIndexBuffer(indices, DXGI_FORMAT_R32_UINT, 0);
        const UINT drawArgs[] = {3,1,0,0,0};
        bd.ByteWidth = sizeof(drawArgs);
        bd.BindFlags = 0;
        bd.MiscFlags = D3D11_RESOURCE_MISC_DRAWINDIRECT_ARGS;
        init = {drawArgs,0,0};
        CHECK(dev->CreateBuffer(&bd, &init, &args));
    }
    ID3D11PixelShader *ps[n];
    for (unsigned i=0; i<n; ++i) {
        char source[300];
        std::snprintf(source, sizeof(source),
            "%sfloat4 main():SV_Target {return %sfloat4(%u.0/255.0,1.0,%u.0/255.0,1.0);}",
            textured ? "Texture2D tex : register(t0); SamplerState samp : register(s0); " : "",
            textured ? "tex.Sample(samp,float2(0.5,0.5))*" : "",8*i+1,blue);
        auto *p = compile(source, "ps_5_0");
        CHECK(dev->CreatePixelShader(p->GetBufferPointer(), p->GetBufferSize(), nullptr, &ps[i]));
        p->Release();
    }
    ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ctx->VSSetShader(vs, nullptr, 0);
    ctx->OMSetRenderTargets(1, &view, nullptr);
    const float black[4] = {};
    unsigned failures = 0;
    std::array<double, repeats> warm{};
    for (unsigned frame=0; frame<=repeats; ++frame) {
        double start = now();
        ctx->ClearRenderTargetView(view, black);
        for (unsigned i=0; i<n; ++i) {
            D3D11_VIEWPORT vp{float(i), 0, 1, 1, 0, 1};
            ctx->RSSetViewports(1, &vp);
            ctx->PSSetShader(ps[i], nullptr, 0);
            switch (textured ? i%6 : 0) {
                case 0: ctx->Draw(3, 0); break;
                case 1: ctx->DrawIndexed(3, 0, 0); break;
                case 2: ctx->DrawInstanced(3, 1, 0, 0); break;
                case 3: ctx->DrawIndexedInstanced(3, 1, 0, 0, 0); break;
                case 4: ctx->DrawInstancedIndirect(args, 0); break;
                case 5: ctx->DrawIndexedInstancedIndirect(args, 0); break;
            }
        }
        ctx->CopyResource(staging, rt);
        D3D11_MAPPED_SUBRESOURCE map;
        CHECK(ctx->Map(staging, 0, D3D11_MAP_READ, 0, &map));
        double elapsed = now()-start;
        auto *data = static_cast<unsigned char *>(map.pData);
        unsigned missing = 0, wrong = 0;
        for (unsigned i=0; i<n; ++i) {
            auto *pixel = data + i*4;
            if (!pixel[0] && !pixel[1] && !pixel[2]) ++missing;
            else if (pixel[0]!=8*i+1 || pixel[1]!=(textured ? 173 : 255) || pixel[2]!=blue || pixel[3]!=255) ++wrong;
        }
        ctx->Unmap(staging, 0);
        if (frame==0 || frame==repeats)
            std::printf("batch %u black %u wrong %u of %u readback_ms %.3f\n",frame,missing,wrong,n,elapsed);
        if (frame) warm[frame-1]=elapsed;
        failures += missing+wrong;
    }
    std::sort(warm.begin(),warm.end());
    std::printf("total_errors %u of %u repeat_ms p50 %.3f p99 %.3f\n",failures,n*(repeats+1),warm[49],warm[98]);
    ctx->ClearState();
    if (textured) {
        srv->Release(); sampler->Release(); indices->Release(); args->Release();
    }
    for (auto *p: ps) p->Release();
    vs->Release(); view->Release(); staging->Release(); rt->Release(); ctx->Release(); dev->Release();
    return failures ? 1 : 0;
}
