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
//
// It then draws from an index buffer and a vertex buffer created without their
// input-assembler bind flags, as Unity's Graphics.RenderPrimitivesIndexed may
// pass a structured GraphicsBuffer: DXVK binds them, and so does the fork
// (patch 0017). A dynamic vertex buffer without its bind flag must be read
// from its new allocation after each WRITE_DISCARD map. Last, SOSetTargets
// with fewer buffers must leave the remaining stream-output slots empty, as
// Direct3D 11 specifies.
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <cstdint>
#include <cstdio>
#include <cstring>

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
float4 ps_plain() : SV_Target { return float4(0, 1, 0, 1); }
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
    ID3DBlob *plainCode = compile("ps_plain", "ps_5_0");
    if (!vsCode || !psCode || !plainCode)
        return 1;
    ID3D11VertexShader *vs = nullptr;
    ID3D11PixelShader *ps = nullptr;
    ID3D11PixelShader *plain = nullptr;
    ID3D11InputLayout *layout = nullptr;
    D3D11_INPUT_ELEMENT_DESC element{"POSITION", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 0,
                                     D3D11_INPUT_PER_VERTEX_DATA, 0};
    device->CreateVertexShader(vsCode->GetBufferPointer(), vsCode->GetBufferSize(), nullptr, &vs);
    device->CreatePixelShader(psCode->GetBufferPointer(), psCode->GetBufferSize(), nullptr, &ps);
    device->CreatePixelShader(plainCode->GetBufferPointer(), plainCode->GetBufferSize(), nullptr, &plain);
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
    if (!vs || !ps || !plain || !layout || !vertexBuffer || !indexBuffer || !uavs[0] || !uavs[1] || !view ||
        !staging) {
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

    // Copies the target and reports whether its center pixel is the triangle's green.
    auto centerIsGreen = [&](const char *label) {
        context->CopyResource(staging, target);
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (FAILED(context->Map(staging, 0, D3D11_MAP_READ, 0, &mapped))) {
            std::fprintf(stderr, "FAIL: map the render target copy\n");
            return false;
        }
        auto *row = static_cast<const uint8_t *>(mapped.pData) + (kSize / 2) * mapped.RowPitch;
        const uint8_t *pixel = row + (kSize / 2) * 4;
        bool drawn = pixel[0] == 0 && pixel[1] == 255 && pixel[2] == 0 && pixel[3] == 255;
        std::printf("%s: center pixel %u,%u,%u,%u\n", label, pixel[0], pixel[1], pixel[2], pixel[3]);
        context->Unmap(staging, 0);
        if (!drawn)
            std::fprintf(stderr, "FAIL: the draw was dropped with %s\n", label);
        return drawn;
    };

    const float black[4] = {0, 0, 0, 0};
    const char *orders[] = {"UAVs bound after the input buffers", "input buffers bound after the UAVs"};
    for (int order = 0; order < 2; ++order) {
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
        if (!centerIsGreen(orders[order]))
            return 1;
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

    // A structured index buffer and a raw vertex buffer, neither with its
    // input-assembler bind flag.
    D3D11_BUFFER_DESC plainDesc{};
    plainDesc.ByteWidth = sizeof(indices);
    plainDesc.Usage = D3D11_USAGE_DEFAULT;
    plainDesc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    plainDesc.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_STRUCTURED;
    plainDesc.StructureByteStride = sizeof(uint32_t);
    D3D11_SUBRESOURCE_DATA indexData{indices, 0, 0};
    ID3D11Buffer *structuredIndices = nullptr;
    device->CreateBuffer(&plainDesc, &indexData, &structuredIndices);
    plainDesc.ByteWidth = sizeof(vertices);
    plainDesc.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_ALLOW_RAW_VIEWS;
    plainDesc.StructureByteStride = 0;
    D3D11_SUBRESOURCE_DATA vertexData{vertices, 0, 0};
    ID3D11Buffer *rawVertices = nullptr;
    device->CreateBuffer(&plainDesc, &vertexData, &rawVertices);
    if (!structuredIndices || !rawVertices) {
        std::fprintf(stderr, "FAIL: buffers without input-assembler bind flags\n");
        return 1;
    }
    context->ClearState();
    context->ClearRenderTargetView(view, black);
    context->RSSetViewports(1, &viewport);
    context->VSSetShader(vs, nullptr, 0);
    context->PSSetShader(plain, nullptr, 0);
    context->IASetInputLayout(layout);
    context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    context->IASetVertexBuffers(0, 1, &rawVertices, &stride, &offset);
    context->IASetIndexBuffer(structuredIndices, DXGI_FORMAT_R32_UINT, 0);
    context->OMSetRenderTargets(1, &view, nullptr);
    context->DrawIndexed(3, 0, 0);
    if (!centerIsGreen("buffers without input-assembler bind flags"))
        return 1;
    std::printf("PASS: index and vertex buffers without their bind flags are drawn from\n");

    // A dynamic vertex buffer without its bind flag, refilled with
    // WRITE_DISCARD between two draws: the first draw covers the left side of
    // the target, the second the right side.
    D3D11_BUFFER_DESC dynamicDesc{};
    dynamicDesc.ByteWidth = sizeof(vertices);
    dynamicDesc.Usage = D3D11_USAGE_DYNAMIC;
    dynamicDesc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    dynamicDesc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    ID3D11Buffer *dynamicVertices = nullptr;
    device->CreateBuffer(&dynamicDesc, nullptr, &dynamicVertices);
    if (!dynamicVertices) {
        std::fprintf(stderr, "FAIL: dynamic vertex buffer without its bind flag\n");
        return 1;
    }
    const float left[] = {-1, -1, 0.5f, 1, -1, 3, 0.5f, 1, 0, -1, 0.5f, 1};
    const float right[] = {1, -1, 0.5f, 1, 0, -1, 0.5f, 1, 1, 3, 0.5f, 1}; // clockwise, as the others
    auto refill = [&](const float *data) {
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (FAILED(context->Map(dynamicVertices, 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped)))
            return false;
        std::memcpy(mapped.pData, data, sizeof(left));
        context->Unmap(dynamicVertices, 0);
        return true;
    };
    auto isGreenAt = [&](unsigned x, unsigned y) {
        context->CopyResource(staging, target);
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (FAILED(context->Map(staging, 0, D3D11_MAP_READ, 0, &mapped)))
            return false;
        const uint8_t *pixel = static_cast<const uint8_t *>(mapped.pData) + y * mapped.RowPitch + x * 4;
        bool green = pixel[0] == 0 && pixel[1] == 255 && pixel[2] == 0 && pixel[3] == 255;
        context->Unmap(staging, 0);
        return green;
    };
    context->ClearRenderTargetView(view, black);
    context->IASetVertexBuffers(0, 1, &dynamicVertices, &stride, &offset);
    if (!refill(left))
        return 1;
    context->Draw(3, 0);
    if (!refill(right))
        return 1;
    context->Draw(3, 0);
    bool leftDrawn = isGreenAt(kSize / 4, kSize / 2);
    bool rightDrawn = isGreenAt(kSize * 3 / 4, kSize / 2);
    std::printf("dynamic vertex buffer without its bind flag: left %s, right %s\n", leftDrawn ? "drawn" : "missing",
                rightDrawn ? "drawn" : "missing");
    if (!leftDrawn || !rightDrawn) {
        std::fprintf(stderr, "FAIL: a draw after WRITE_DISCARD read the old vertex data\n");
        return 1;
    }
    std::printf("PASS: a dynamic vertex buffer without its bind flag is read after WRITE_DISCARD\n");

    // SOSetTargets with one buffer empties the second slot.
    D3D11_BUFFER_DESC soDesc{};
    soDesc.ByteWidth = 256;
    soDesc.Usage = D3D11_USAGE_DEFAULT;
    soDesc.BindFlags = D3D11_BIND_STREAM_OUTPUT | D3D11_BIND_VERTEX_BUFFER;
    ID3D11Buffer *targets[2] = {};
    device->CreateBuffer(&soDesc, nullptr, &targets[0]);
    device->CreateBuffer(&soDesc, nullptr, &targets[1]);
    if (!targets[0] || !targets[1]) {
        std::fprintf(stderr, "FAIL: stream-output buffers\n");
        return 1;
    }
    const UINT soOffsets[2] = {0, 0};
    context->SOSetTargets(2, targets, soOffsets);
    context->SOSetTargets(1, targets, soOffsets);
    ID3D11Buffer *bound[2] = {};
    context->SOGetTargets(2, bound);
    bool cleared = bound[0] == targets[0] && bound[1] == nullptr;
    for (ID3D11Buffer *buffer : bound) {
        if (buffer)
            buffer->Release();
    }
    context->SOSetTargets(0, nullptr, nullptr);
    if (!cleared) {
        std::fprintf(stderr, "FAIL: SOSetTargets with one buffer left the second slot bound\n");
        return 1;
    }
    std::printf("PASS: SOSetTargets empties the slots past the buffers it is given\n");
    return 0;
}
