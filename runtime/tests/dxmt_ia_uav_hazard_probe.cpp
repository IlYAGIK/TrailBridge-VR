// Draws a triangle from a vertex buffer and an index buffer that are also
// bound as output-merger UAVs, as GORN 2 does with one mesh in its fights.
// Direct3D 11 keeps both input bindings; the Basalt DXMT fork (patch 0015)
// does too. The pixel shader also writes both buffers, past the bytes the
// draws read, so every draw reads in the vertex stage a buffer that the
// fragment stage writes: a barrier a Metal render pass cannot express, which
// DXMT reports once (patch 0016). Each pass draws twice, with the UAVs bound
// after the input buffers and with the input buffers bound after the UAVs.
// Each time the render target must show the triangle, and the shader's writes
// must land.
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <cstdint>
#include <cstdio>

namespace {

const char kShaders[] = R"(
float4 vs_main(float4 p : POSITION) : SV_Position { return p; }
RWBuffer<uint> vertexWrites : register(u1);
RWBuffer<uint> indexWrites : register(u2);
float4 ps_main() : SV_Target {
  vertexWrites[12] = 1;
  indexWrites[3] = 1;
  return float4(0, 1, 0, 1);
}
)";

const UINT kSize = 16;

ID3DBlob *compile(const char *entry, const char *target) {
    ID3DBlob *code = nullptr;
    ID3DBlob *errors = nullptr;
    if (FAILED(D3DCompile(kShaders, sizeof(kShaders) - 1, "ia_uav", nullptr, nullptr, entry, target, 0, 0,
                          &code, &errors))) {
        std::fprintf(stderr, "FAIL: compile %s: %s\n", entry,
                     errors ? static_cast<const char *>(errors->GetBufferPointer()) : "unknown error");
        return nullptr;
    }
    return code;
}

/// A buffer the input assembler reads and a pixel shader may write, made the
/// way Unity makes a mesh buffer with a raw GraphicsBuffer target.
ID3D11Buffer *rawBuffer(ID3D11Device *device, UINT bind, const void *data, UINT size) {
    D3D11_BUFFER_DESC desc{};
    desc.ByteWidth = size;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = bind | D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS;
    desc.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_ALLOW_RAW_VIEWS;
    D3D11_SUBRESOURCE_DATA initial{data, 0, 0};
    ID3D11Buffer *buffer = nullptr;
    return SUCCEEDED(device->CreateBuffer(&desc, &initial, &buffer)) ? buffer : nullptr;
}

/// A typed view, so the pixel shader can write the buffer with Wine's HLSL
/// compiler, which has no RWByteAddressBuffer stores.
ID3D11UnorderedAccessView *writeView(ID3D11Device *device, ID3D11Buffer *buffer, UINT size) {
    D3D11_UNORDERED_ACCESS_VIEW_DESC desc{};
    desc.Format = DXGI_FORMAT_R32_UINT;
    desc.ViewDimension = D3D11_UAV_DIMENSION_BUFFER;
    desc.Buffer.NumElements = size / 4;
    ID3D11UnorderedAccessView *view = nullptr;
    return SUCCEEDED(device->CreateUnorderedAccessView(buffer, &desc, &view)) ? view : nullptr;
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
    ID3D11InputLayout *layout = nullptr;
    D3D11_INPUT_ELEMENT_DESC element{"POSITION", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 0,
                                     D3D11_INPUT_PER_VERTEX_DATA, 0};
    device->CreateVertexShader(vsCode->GetBufferPointer(), vsCode->GetBufferSize(), nullptr, &vs);
    device->CreatePixelShader(psCode->GetBufferPointer(), psCode->GetBufferSize(), nullptr, &ps);
    device->CreateInputLayout(&element, 1, vsCode->GetBufferPointer(), vsCode->GetBufferSize(), &layout);

    // A triangle that covers the whole target; the last 16 bytes of the
    // vertex buffer and the last index are only written by the pixel shader.
    const float vertices[] = {-1, -1, 0.5f, 1, -1, 3, 0.5f, 1, 3, -1, 0.5f, 1, 0, 0, 0, 0};
    const uint32_t indices[] = {0, 1, 2, 0};
    ID3D11Buffer *vertexBuffer = rawBuffer(device, D3D11_BIND_VERTEX_BUFFER, vertices, sizeof(vertices));
    ID3D11Buffer *indexBuffer = rawBuffer(device, D3D11_BIND_INDEX_BUFFER, indices, sizeof(indices));
    ID3D11UnorderedAccessView *uavs[2] = {
        vertexBuffer ? writeView(device, vertexBuffer, sizeof(vertices)) : nullptr,
        indexBuffer ? writeView(device, indexBuffer, sizeof(indices)) : nullptr,
    };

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
    if (!vs || !ps || !layout || !vertexBuffer || !indexBuffer || !uavs[0] || !uavs[1] || !view || !staging) {
        std::fprintf(stderr, "FAIL: shaders, buffers, views or targets\n");
        return 1;
    }

    D3D11_VIEWPORT viewport{0, 0, kSize, kSize, 0, 1};
    const UINT stride = 16;
    const UINT offset = 0;
    auto bindInputs = [&] {
        context->IASetInputLayout(layout);
        context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        context->IASetVertexBuffers(0, 1, &vertexBuffer, &stride, &offset);
        context->IASetIndexBuffer(indexBuffer, DXGI_FORMAT_R32_UINT, 0);
    };
    auto bindOutputs = [&] {
        context->OMSetRenderTargetsAndUnorderedAccessViews(1, &view, nullptr, 1, 2, uavs, nullptr);
    };

    const char *orders[] = {"UAVs bound after the input buffers", "input buffers bound after the UAVs"};
    for (int order = 0; order < 2; ++order) {
        const float black[4] = {0, 0, 0, 0};
        context->ClearState();
        context->ClearRenderTargetView(view, black);
        context->RSSetViewports(1, &viewport);
        context->VSSetShader(vs, nullptr, 0);
        context->PSSetShader(ps, nullptr, 0);
        if (order == 0) {
            bindInputs();
            bindOutputs();
        } else {
            bindOutputs();
            bindInputs();
        }
        context->DrawIndexed(3, 0, 0);
        context->DrawIndexed(3, 0, 0);
        context->CopyResource(staging, target);
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (FAILED(context->Map(staging, 0, D3D11_MAP_READ, 0, &mapped))) {
            std::fprintf(stderr, "FAIL: map the render target copy\n");
            return 1;
        }
        auto *row = static_cast<const uint8_t *>(mapped.pData) + (kSize / 2) * mapped.RowPitch;
        const uint8_t *pixel = row + (kSize / 2) * 4;
        bool drawn = pixel[0] == 0 && pixel[1] == 255 && pixel[2] == 0 && pixel[3] == 255;
        std::printf("%s: center pixel %u,%u,%u,%u\n", orders[order], pixel[0], pixel[1], pixel[2], pixel[3]);
        context->Unmap(staging, 0);
        if (!drawn) {
            std::fprintf(stderr, "FAIL: the draw was dropped with %s\n", orders[order]);
            return 1;
        }
    }
    // The shader's writes landed in the index buffer, past the indices.
    D3D11_BUFFER_DESC copyDesc{};
    copyDesc.ByteWidth = sizeof(indices);
    copyDesc.Usage = D3D11_USAGE_STAGING;
    copyDesc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    ID3D11Buffer *indexCopy = nullptr;
    D3D11_MAPPED_SUBRESOURCE mappedIndices{};
    if (FAILED(device->CreateBuffer(&copyDesc, nullptr, &indexCopy))) {
        std::fprintf(stderr, "FAIL: index buffer copy\n");
        return 1;
    }
    context->CopyResource(indexCopy, indexBuffer);
    if (FAILED(context->Map(indexCopy, 0, D3D11_MAP_READ, 0, &mappedIndices))) {
        std::fprintf(stderr, "FAIL: map the index buffer copy\n");
        return 1;
    }
    const uint32_t *written = static_cast<const uint32_t *>(mappedIndices.pData);
    bool kept = written[0] == 0 && written[1] == 1 && written[2] == 2;
    uint32_t mark = written[3];
    context->Unmap(indexCopy, 0);
    std::printf("value the pixel shader wrote past the indices: %u\n", mark);
    if (!kept || mark != 1) {
        std::fprintf(stderr, "FAIL: the pixel shader's UAV writes did not land past the indices\n");
        return 1;
    }
    std::printf("PASS: vertex and index buffers stay bound beside output-merger UAVs\n");
    return 0;
}
