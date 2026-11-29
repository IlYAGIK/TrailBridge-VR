// Reads a constant buffer with a dynamic index past its declared size. The
// pixel shader declares 16 vectors and the bound buffer holds 32: inside the
// declared size the draw returns the first color, past it the second.
//
// "default": Direct3D 11 reads the bound buffer up to its end, and so does the
// Basalt DXMT fork unless asked otherwise, so index 20 returns the second color.
// "zero": with d3d11.zeroCbufferPastDeclaredSize (patch 0018; DXMT turns it on
// for hlvr.exe), every read at or past the declared size returns zero, as the
// eye shader of Half-Life: Alyx gets from Windows for reads past its buffer.
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <initializer_list>

namespace {

const char kShaders[] = R"(
cbuffer Values : register(b0) { float4 values[16]; };
cbuffer Pick : register(b1) { uint4 pick; };
float4 vs_main(uint id : SV_VertexID) : SV_Position {
  float2 p = float2((id << 1) & 2, id & 2);
  return float4(p * float2(2, -2) + float2(-1, 1), 0.5, 1);
}
float4 ps_main() : SV_Target { return values[pick.x]; }
)";

const UINT kSize = 4;
const UINT kDeclared = 16;
const UINT kBound = 32;

ID3DBlob *compile(const char *entry, const char *target) {
    ID3DBlob *code = nullptr;
    ID3DBlob *errors = nullptr;
    if (FAILED(D3DCompile(kShaders, sizeof(kShaders) - 1, "cbuffer_bounds", nullptr, nullptr, entry, target, 0,
                          0, &code, &errors))) {
        std::fprintf(stderr, "FAIL: compile %s: %s\n", entry,
                     errors ? static_cast<const char *>(errors->GetBufferPointer()) : "unknown error");
        return nullptr;
    }
    return code;
}

} // namespace

int main(int argc, char **argv) {
    const bool zero = argc > 1 && std::strcmp(argv[1], "zero") == 0;
    if (argc < 2 || (!zero && std::strcmp(argv[1], "default") != 0)) {
        std::fprintf(stderr, "usage: dxmt_cbuffer_bounds_probe default|zero\n");
        return 2;
    }

    ID3D11Device *device = nullptr;
    ID3D11DeviceContext *context = nullptr;
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
    if (FAILED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, &level, 1, D3D11_SDK_VERSION,
                                 &device, nullptr, &context))) {
        std::fprintf(stderr, "FAIL: D3D11CreateDevice\n");
        return 1;
    }
    ID3DBlob *vsCode = compile("vs_main", "vs_5_0");
    ID3DBlob *psCode = compile("ps_main", "ps_5_0");
    if (!vsCode || !psCode)
        return 1;
    ID3D11VertexShader *vs = nullptr;
    ID3D11PixelShader *ps = nullptr;
    device->CreateVertexShader(vsCode->GetBufferPointer(), vsCode->GetBufferSize(), nullptr, &vs);
    device->CreatePixelShader(psCode->GetBufferPointer(), psCode->GetBufferSize(), nullptr, &ps);

    // Inside the declared size: (0.25, 0.5, 0.75, 1). Past it, still inside
    // the bound buffer: (1, 0, 1, 1).
    float values[kBound][4];
    for (UINT index = 0; index < kBound; ++index) {
        const bool declared = index < kDeclared;
        values[index][0] = declared ? 0.25f : 1.0f;
        values[index][1] = declared ? 0.5f : 0.0f;
        values[index][2] = declared ? 0.75f : 1.0f;
        values[index][3] = 1.0f;
    }
    D3D11_BUFFER_DESC bufferDesc{};
    bufferDesc.ByteWidth = sizeof(values);
    bufferDesc.Usage = D3D11_USAGE_DEFAULT;
    bufferDesc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    D3D11_SUBRESOURCE_DATA initial{values, 0, 0};
    ID3D11Buffer *valueBuffer = nullptr;
    device->CreateBuffer(&bufferDesc, &initial, &valueBuffer);
    bufferDesc.ByteWidth = 16;
    ID3D11Buffer *pickBuffer = nullptr;
    device->CreateBuffer(&bufferDesc, nullptr, &pickBuffer);

    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = kSize;
    desc.Height = kSize;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    ID3D11Texture2D *target = nullptr;
    ID3D11RenderTargetView *view = nullptr;
    device->CreateTexture2D(&desc, nullptr, &target);
    if (target)
        device->CreateRenderTargetView(target, nullptr, &view);
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    ID3D11Texture2D *staging = nullptr;
    device->CreateTexture2D(&desc, nullptr, &staging);
    if (!vs || !ps || !valueBuffer || !pickBuffer || !view || !staging) {
        std::fprintf(stderr, "FAIL: shaders, buffers or targets\n");
        return 1;
    }

    D3D11_VIEWPORT viewport{0, 0, kSize, kSize, 0, 1};
    ID3D11Buffer *buffers[2] = {valueBuffer, pickBuffer};
    context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    context->VSSetShader(vs, nullptr, 0);
    context->PSSetShader(ps, nullptr, 0);
    context->PSSetConstantBuffers(0, 2, buffers);
    context->RSSetViewports(1, &viewport);
    context->OMSetRenderTargets(1, &view, nullptr);

    // Draws with values[index] and checks the center pixel.
    auto drawsColor = [&](UINT index, const uint8_t expected[4]) {
        const uint32_t pick[4] = {index, 0, 0, 0};
        context->UpdateSubresource(pickBuffer, 0, nullptr, pick, 0, 0);
        const float clear[4] = {0.5f, 0.5f, 0.5f, 0.5f};
        context->ClearRenderTargetView(view, clear);
        context->Draw(3, 0);
        context->CopyResource(staging, target);
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (FAILED(context->Map(staging, 0, D3D11_MAP_READ, 0, &mapped))) {
            std::fprintf(stderr, "FAIL: map the render target copy\n");
            return false;
        }
        const uint8_t *pixel =
            static_cast<const uint8_t *>(mapped.pData) + (kSize / 2) * mapped.RowPitch + (kSize / 2) * 4;
        uint8_t got[4];
        std::memcpy(got, pixel, sizeof(got));
        context->Unmap(staging, 0);
        for (int channel = 0; channel < 4; ++channel) {
            if (std::abs(int(got[channel]) - int(expected[channel])) > 1) {
                std::fprintf(stderr, "FAIL: values[%u] drew %u,%u,%u,%u, expected %u,%u,%u,%u\n", index, got[0],
                             got[1], got[2], got[3], expected[0], expected[1], expected[2], expected[3]);
                return false;
            }
        }
        return true;
    };

    const uint8_t declaredColor[4] = {64, 128, 191, 255};
    const uint8_t pastDeclaredColor[4] = {255, 0, 255, 255};
    const uint8_t zeroColor[4] = {0, 0, 0, 0};
    if (!drawsColor(5, declaredColor))
        return 1;
    if (!zero) {
        if (!drawsColor(20, pastDeclaredColor))
            return 1;
        std::puts("PASS: a dynamic constant buffer index past the declared size reads the bound buffer");
        return 0;
    }
    // Past the declared size, inside and far outside the bound buffer.
    for (UINT index : {kDeclared, 20u, 3000u, 0xffffffffu}) {
        if (!drawsColor(index, zeroColor))
            return 1;
    }
    if (!drawsColor(kDeclared - 1, declaredColor))
        return 1;
    std::puts("PASS: with zeroCbufferPastDeclaredSize a constant buffer read past the declared size is zero");
    return 0;
}
