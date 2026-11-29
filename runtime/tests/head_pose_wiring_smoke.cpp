// SPDX-License-Identifier: MIT
// Head packets in, frame tags out, through the runtime's own control.cpp,
// space.cpp and frame.cpp: xrLocateViews, xrLocateSpace, xrWaitFrame,
// xrBeginFrame and xrEndFrame are the real entry points. Only the daemon
// connection (control.cpp's test seam), handle validation, swapchains and
// actions are stand-ins. No D3D, headset or game prefix is involved.
#include "runtime.hpp"
#include "control.hpp"
#include "frame_trace.hpp"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

namespace {
const auto session = reinterpret_cast<XrSession>(uintptr_t(1));
const auto instance = reinterpret_cast<XrInstance>(uintptr_t(2));
XrSpace localSpace = XR_NULL_HANDLE;
XrSpace viewSpace = XR_NULL_HANDLE;

void require(bool value, const char* message) {
    if (!value) { std::fprintf(stderr, "FAIL: %s\n", message); std::exit(1); }
}

// One HeadPose message: Quest timestamp, orientation, position. Each packet
// puts the head `timestamp` millimetres along x, so a pose names its packet.
void headPacket(uint64_t timestamp) {
    uint8_t payload[8 + 7 * sizeof(float)]{};
    const float values[7] = {0, 0, 0, 1, static_cast<float>(timestamp) / 1000.0f, 1.5f, 0};
    std::memcpy(payload, &timestamp, sizeof(timestamp));
    std::memcpy(payload + sizeof(timestamp), values, sizeof(values));
    require(basalt::controlTestReceive(BASALT_MSG_HEAD_POSE, payload, sizeof(payload)), "head packet accepted");
}

constexpr XrViewStateFlags kTracked =
    XR_VIEW_STATE_ORIENTATION_TRACKED_BIT | XR_VIEW_STATE_POSITION_TRACKED_BIT;
constexpr XrViewStateFlags kValid =
    XR_VIEW_STATE_ORIENTATION_VALID_BIT | XR_VIEW_STATE_POSITION_VALID_BIT;

// The packet the eye poses xrLocateViews returns for `time` came from.
// LOCAL starts at the first packet (1000), and the eyes sit around the head.
uint64_t viewsPacket(XrTime time, XrViewStateFlags* flags = nullptr, uint32_t capacity = 2) {
    XrViewLocateInfo info{}; info.type = XR_TYPE_VIEW_LOCATE_INFO;
    info.viewConfigurationType = XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO;
    info.displayTime = time; info.space = localSpace;
    XrViewState state{}; state.type = XR_TYPE_VIEW_STATE;
    XrView views[2]{}; views[0].type = views[1].type = XR_TYPE_VIEW;
    uint32_t count = 0;
    require(basalt::locateViews(session, &info, &state, capacity, &count, views) == XR_SUCCESS &&
            count == 2, "xrLocateViews");
    if (flags != nullptr) *flags = state.viewStateFlags;
    if (capacity == 0) return 0;
    const float middle = (views[0].pose.position.x + views[1].pose.position.x) / 2;
    return static_cast<uint64_t>(middle * 1000.0f + 1000.5f);
}

// The same for xrLocateSpace of VIEW in LOCAL.
uint64_t headPacketAt(XrTime time) {
    XrSpaceLocation location{}; location.type = XR_TYPE_SPACE_LOCATION;
    require(basalt::locateSpace(viewSpace, localSpace, time, &location) == XR_SUCCESS, "xrLocateSpace");
    require((location.locationFlags & XR_SPACE_LOCATION_POSITION_TRACKED_BIT) != 0, "head tracked");
    return static_cast<uint64_t>(location.pose.position.x * 1000.0f + 1000.5f);
}

XrTime waitAndBegin() {
    XrFrameState state{}; state.type = XR_TYPE_FRAME_STATE;
    require(basalt::waitFrame(session, nullptr, &state) == XR_SUCCESS, "wait frame");
    require(basalt::beginFrame(session, nullptr) == XR_SUCCESS, "begin frame");
    return state.predictedDisplayTime;
}

void end(XrTime displayTime) {
    XrCompositionLayerProjectionView eyes[2]{};
    for (auto& eye : eyes) {
        eye.type = XR_TYPE_COMPOSITION_LAYER_PROJECTION_VIEW;
        eye.pose.orientation.w = 1;
        eye.fov = {-.7f, .7f, .7f, -.7f};
        eye.subImage.swapchain = reinterpret_cast<XrSwapchain>(uintptr_t(4));
        eye.subImage.imageRect.extent = {64, 64};
    }
    XrCompositionLayerProjection projection{}; projection.type = XR_TYPE_COMPOSITION_LAYER_PROJECTION;
    projection.space = localSpace; projection.viewCount = 2; projection.views = eyes;
    const XrCompositionLayerBaseHeader* layer =
        reinterpret_cast<const XrCompositionLayerBaseHeader*>(&projection);
    XrFrameEndInfo info{}; info.type = XR_TYPE_FRAME_END_INFO;
    info.displayTime = displayTime;
    info.environmentBlendMode = XR_ENVIRONMENT_BLEND_MODE_OPAQUE;
    info.layerCount = 1; info.layers = &layer;
    require(basalt::endFrame(session, &info) == XR_SUCCESS, "end frame");
}

XrSpace referenceSpace(XrReferenceSpaceType type) {
    XrReferenceSpaceCreateInfo info{}; info.type = XR_TYPE_REFERENCE_SPACE_CREATE_INFO;
    info.referenceSpaceType = type; info.poseInReferenceSpace.orientation.w = 1;
    XrSpace space = XR_NULL_HANDLE;
    require(basalt::createReferenceSpace(session, &info, &space) == XR_SUCCESS, "reference space");
    return space;
}
}

// Stand-ins for the parts of the runtime this test does not link.
namespace basalt {
bool isValidSession(XrSession value) { return value == session; }
bool isValidInstance(XrInstance value) { return value == instance; }
bool isDisplayRefreshRateExtensionEnabled(XrInstance) { return false; }
bool getSwapchainSubmitState(XrSwapchain, XrSession* s, uint32_t* w, uint32_t* h,
                            uint32_t* a, bool* exportable, bool* released, uint32_t* index) {
    *s = session; *w = *h = 64; *a = 1; *exportable = true; *released = true; *index = 0;
    return true;
}
bool prepareSwapchainViewForExport(ID3D11DeviceContext*, ControlFrameView*) { return true; }
bool isKnownPath(XrPath) { return false; }
bool getActionForSpace(XrAction, XrActionType*, bool*, XrPath) { return false; }
bool getActionPoseSource(XrSession, XrAction, XrPath, uint32_t*, bool*) { return false; }
}

int main(int argc, char** argv) {
    using namespace basalt;
    require(argc == 2, "trace path argument");
    DeleteFileA(argv[1]);
    SetEnvironmentVariableA("BASALT_FRAME_TRACE", argv[1]);
    frameTraceStart();
    require(frameTraceEnabled(), "frame trace on");
    initializeSessionLifecycle(instance, session);
    XrSessionBeginInfo start{}; start.type = XR_TYPE_SESSION_BEGIN_INFO;
    start.primaryViewConfigurationType = XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO;
    require(beginSession(session, &start) == XR_SUCCESS, "begin session");
    controlTestConnect(session);
    localSpace = referenceSpace(XR_REFERENCE_SPACE_TYPE_LOCAL);
    viewSpace = referenceSpace(XR_REFERENCE_SPACE_TYPE_VIEW);
    std::vector<uint64_t> expected;
    XrViewStateFlags flags = 0;

    // The head moves while a frame renders: every locate of the frame keeps
    // the first packet, and the frame is tagged with it.
    headPacket(1000);
    XrTime time = waitAndBegin();
    require(viewsPacket(time, &flags) == 1000 && (flags & kTracked) == kTracked, "first locate reads the newest packet");
    headPacket(2000);
    require(viewsPacket(time) == 1000, "xrLocateViews repeats the frame's head pose");
    require(headPacketAt(time) == 1000, "xrLocateSpace repeats the frame's head pose");
    require(headPacketAt(time + 1) == 2000, "a time xrWaitFrame never returned reads the newest packet");
    end(time); expected.push_back(1000);
    require(viewsPacket(time) == 2000, "the freeze ends with the frame");

    // A frame that only uses xrLocateSpace is frozen and tagged the same way.
    time = waitAndBegin();
    require(headPacketAt(time) == 2000, "xrLocateSpace latches");
    headPacket(3000);
    require(headPacketAt(time) == 2000, "xrLocateSpace stays frozen");
    end(time); expected.push_back(2000);

    // A size query latches packet 3000, then tracking stops. The poses the
    // application gets are the held ones, computed from packet 2000, and
    // that is the pose the frame is tagged with.
    time = waitAndBegin();
    viewsPacket(time, &flags, 0);
    require((flags & kTracked) == kTracked, "size query sees tracking");
    Sleep(600);
    require(viewsPacket(time, &flags) == 2000 && (flags & kTracked) == 0 && (flags & kValid) == kValid,
        "held eye poses through a tracking gap");
    end(time); expected.push_back(2000);

    // A frame that stalls past the freshness limit while packets keep coming
    // does not report its old pose as tracked: it moves to the newest one.
    headPacket(4000);
    time = waitAndBegin();
    require(viewsPacket(time) == 4000, "stalling frame latched");
    Sleep(600);
    headPacket(5000);
    require(viewsPacket(time, &flags) == 5000 && (flags & kTracked) == kTracked, "a stale frozen pose is replaced");
    headPacket(5500);
    require(viewsPacket(time) == 5000, "and frozen again");
    end(time); expected.push_back(5000);

    // The headset reconnects before the frame ends: its Quest clock restarts,
    // so the frame carries no timestamp from the old one.
    headPacket(6000);
    time = waitAndBegin();
    require(viewsPacket(time) == 6000, "located before the reset");
    require(controlTestReceive(BASALT_MSG_INPUT_RESET, nullptr, 0), "input reset accepted");
    end(time); expected.push_back(0);
    headPacket(10);
    time = waitAndBegin();
    require(viewsPacket(time) == 10, "tracking resumes on the new clock");
    end(time); expected.push_back(10);

    // Frame B is waited for and located while frame A is still begun, and A
    // ends naming B's time. That must end A's freeze, not B's.
    headPacket(20);
    const XrTime timeA = waitAndBegin();
    require(viewsPacket(timeA) == 20, "frame A latched");
    XrFrameState stateB{}; stateB.type = XR_TYPE_FRAME_STATE;
    require(waitFrame(session, nullptr, &stateB) == XR_SUCCESS, "wait frame B");
    const XrTime timeB = stateB.predictedDisplayTime;
    require(viewsPacket(timeB) == 20, "frame B latched");
    headPacket(30);
    end(timeB); expected.push_back(20);
    require(viewsPacket(timeB) == 20, "ending frame A leaves frame B frozen");
    require(viewsPacket(timeA) == 30, "and ends frame A's freeze");
    require(beginFrame(session, nullptr) == XR_SUCCESS, "begin frame B");
    end(timeB); expected.push_back(20);

    // A frame submitted again under its old time, located only with
    // xrLocateSpace, keeps the timestamp it was submitted with.
    headPacket(40);
    time = waitAndBegin();
    require(headPacketAt(time) == 40, "xrLocateSpace-only frame");
    end(time); expected.push_back(40);
    headPacket(50);
    waitAndBegin();
    end(time); expected.push_back(40);

    invalidateSessionLifecycle(session);
    frameTraceFlush(); frameTraceStop();
    std::ifstream file(argv[1]);
    std::string line;
    std::vector<uint64_t> tags;
    while (std::getline(file, line)) {
        if (line.find("frame,") != 0) continue;
        std::vector<std::string> cells;
        std::istringstream stream(line);
        for (std::string cell; std::getline(stream, cell, ',');) cells.push_back(cell);
        require(cells.size() == 39, "whole frame row");
        tags.push_back(std::stoull(cells[38]));
    }
    require(tags == expected, "each frame is tagged with the head packet its poses came from");
    std::puts("PASS: head packets through xrLocateViews, xrLocateSpace and xrEndFrame freeze and tag each frame");
}
