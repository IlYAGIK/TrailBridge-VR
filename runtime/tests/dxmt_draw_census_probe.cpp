// Draws a triangle for about 300 ms and issues one indexed draw without an
// index buffer, which DXMT drops. Run with DXMT_BASALT_DRAW_CENSUS set, the
// Basalt DXMT fork writes these draws to the census file (patch 0014); the
// test script checks the file. Without the variable no file may appear.
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <chrono>
#include <cstdio>
#include <cstring>

namespace {

const char kShaders[] = R"(
float4 vs_main(uint id : SV_VertexID) : SV_Position {
  float2 p = float2((id << 1) & 2, id & 2);
  return float4(p * 2.0 - 1.0, 0.5, 1.0);
}
float4 ps_main() : SV_Target { return float4(1, 0, 0, 1); }
)";

ID3DBlob *compile(const char *entry, const char *target) {
    ID3DBlob *code = nullptr;
    ID3DBlob *errors = nullptr;
    if (FAILED(D3DCompile(kShaders, sizeof(kShaders) - 1, "census", nullptr, nullptr, entry, target, 0, 0,
                          &code, &errors))) {
        std::fprintf(stderr, "FAIL: compile %s: %s\n", entry,
                     errors ? static_cast<const char *>(errors->GetBufferPointer()) : "unknown error");
        return nullptr;
    }
    return code;
}

} // namespace

int main() {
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

    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = 16;
    desc.Height = 16;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    ID3D11Texture2D *target = nullptr;
    ID3D11RenderTargetView *view = nullptr;
    if (!vs || !ps || FAILED(device->CreateTexture2D(&desc, nullptr, &target)) ||
        FAILED(device->CreateRenderTargetView(target, nullptr, &view))) {
        std::fprintf(stderr, "FAIL: shaders or render target\n");
        return 1;
    }

    D3D11_VIEWPORT viewport{0, 0, 16, 16, 0, 1};
    context->OMSetRenderTargets(1, &view, nullptr);
    context->RSSetViewports(1, &viewport);
    context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    context->VSSetShader(vs, nullptr, 0);
    context->PSSetShader(ps, nullptr, 0);

    int draws = 0;
    auto start = std::chrono::steady_clock::now();
    while (std::chrono::steady_clock::now() - start < std::chrono::milliseconds(300)) {
        context->Draw(3, 0);
        if (draws == 3)
            context->DrawIndexed(3, 0, 0); // no index buffer: DXMT drops it
        context->Flush();
        ++draws;
        Sleep(5);
    }
    std::printf("PASS: draw census probe issued %d draws\n", draws);
    return 0;
}
