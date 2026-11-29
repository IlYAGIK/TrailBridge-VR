#pragma once

#include <windows.h>

#include <d3d11.h>

#include <openxr/openxr.h>

#include <cstdint>

// Control-socket client to the native streamer daemon (docs/DXMT-INTEROP.md
// §4). Every entry point is a safe no-op when the daemon handoff is not
// active: without the DXMT_BASALT_IOSURFACE gate, the fork's IOSurfaceID
// private data, or a reachable daemon, the runtime behaves exactly as before
// (headless, shouldRender false). A socket failure after connection
// disconnects and returns to that behavior; it never fails an OpenXR call.

namespace basalt {

// Queries the Basalt DXMT fork's IOSurfaceID for a texture; 0 when absent.
uint32_t queryTextureIOSurfaceId(ID3D11Texture2D* texture);

// Third capability probe plus daemon handshake; called after session
// creation succeeds. Headless on any failure.
void controlSessionCreated(XrSession session, ID3D11Device* device);
void controlSessionDestroyed(XrSession session);

// True only while the daemon handshake is complete for the live session.
bool controlActive(XrSession session);

// Reads the optional per-eye render size from the BASALT_CONTROL handoff.
// This is available before session creation so OpenXR system/view queries can
// advertise the stream's actual target size to the application.
bool controlConfiguredViewSize(uint32_t* width, uint32_t* height);

// Snapshotted at session creation; missing/invalid rate retains 72 Hz.
XrDuration controlConfiguredDisplayPeriod();

// Blocks frame production while two submitted frames are still unconsumed by
// the daemon (an app that calls xrWaitFrame(N+1) before xrEndFrame(N) can
// have one more in flight). This is the end-to-end backpressure boundary: it
// covers the GPU fence, control socket, compositor, and encoder admission
// instead of allowing latency to accumulate in any of those queues.
bool controlWaitForFrameBudget(XrSession session);
// Records a predictedDisplayTime returned by xrWaitFrame, so a later recenter
// takes effect only after every frame the application may be rendering.
// It also registers the time with the head pose latch: until that frame
// ends, every locate for the time returns the head sample the first of them
// read (see head_pose_latch.hpp).
void controlNotePredictedDisplayTime(XrSession session, XrTime predictedDisplayTime);

// Names the head sample a pose was computed from. Quest timestamps restart
// when the headset reconnects, so a timestamp only means something within
// the tracking generation it was read in. Zero is "no sample".
struct ControlPoseTag {
    uint64_t questTimestamp = 0;
    uint64_t generation = 0;
};

// The tag of a frame submitted for displayTime: viewsTag, the sample its
// xrLocateViews returned, while that is of the current tracking generation;
// otherwise the sample last located for a time xrWaitFrame returned (a frame
// that only used xrLocateSpace); otherwise zero.
ControlPoseTag controlFramePoseTag(
    XrSession session, XrTime displayTime, const ControlPoseTag& viewsTag);
// Ends the head pose freeze of the frame xrWaitFrame returned
// predictedDisplayTime for: at its xrEndFrame, or when it is discarded.
void controlEndFramePose(XrSession session, XrTime predictedDisplayTime);

// The LOCAL definition (LOCAL-from-Quest) that a locate uses. valid is false
// while the session has no control connection or no LOCAL origin yet.
struct ControlLocalDefinition {
    bool valid;
    XrPosef localFromQuest;
};

// Returns the fresh ALVR head pose (LOCAL-from-HEAD) for locateTime: the
// sample latched for an xrWaitFrame predictedDisplayTime (the newest one at
// the first locate of that frame), else the newest one. It selects the
// previous LOCAL definition for locateTime values before a pending recenter's
// changeTime. The Quest timestamp is preserved only for ordering because it is
// not in the runtime's XrTime clock domain; tag, when given, receives it with
// its tracking generation. False means disconnected, missing, or stale
// tracking: a frozen sample older than the freshness limit is never returned. A zero locateTime selects the current definition.
// localDefinition, when given, receives the definition selected for
// locateTime under the same lock, also while the head pose itself is stale.
bool controlHeadPose(
    XrSession session,
    XrTime locateTime,
    ControlPoseTag* tag,
    XrPosef* poseInLocal,
    bool traceLocate = false,
    ControlLocalDefinition* localDefinition = nullptr);

enum class ControlHand : uint32_t {
    kLeft = 0,
    kRight = 1,
};

constexpr uint32_t kControlButtonCapacity = 64;

struct ControlControllerState {
    bool poseActive;
    bool profileActive;
    uint64_t questTimestampNanoseconds;
    uint64_t profileId;
    XrPosef poseInLocal;
    // ALVR's already-predicted motion velocities, expressed in LOCAL.
    // They are exposed through XrSpaceVelocity but never used to extrapolate
    // the received pose a second time.
    XrVector3f linearVelocity;
    XrVector3f angularVelocity;
};

struct ControlButtonState {
    uint64_t pathId;
    uint32_t valueType;
    float value;
    XrTime lastChangeTime;
};

// valueType 0 is a digital 0/1 button; 1 is an analog value pressed at 0.5.
inline bool controlButtonPressed(uint32_t valueType, float value) {
    return valueType == 0 ? value != 0.0f : value >= 0.5f;
}

// The same for a boolean action that reads an analog value, with the
// hysteresis OpenXR asks for: pressed from 0.55, and once pressed released
// below 0.45, so a trigger or grip held near half travel does not flicker
// between grab and drop.
inline bool controlButtonPressed(uint32_t valueType, float value, bool wasPressed) {
    if (valueType == 0) {
        return value != 0.0f;
    }
    return wasPressed ? value >= 0.45f : value >= 0.55f;
}

struct ControlInputSnapshot {
    ControlControllerState controllers[2];
    uint32_t buttonCount;
    ControlButtonState buttons[kControlButtonCapacity];
};

// Returns the latest calibrated Quest eye geometry. False means the daemon
// has not supplied it yet; callers retain conservative prototype defaults.
bool controlViewConfig(
    XrSession session,
    float* ipdMeters,
    XrFovf fov[2]);

// Atomically copies the live controller/profile/button state used by one
// xrSyncActions call. Controller pose activity includes the freshness gate;
// sparse button values persist until the control connection is replaced.
bool controlInputSnapshot(
    XrSession session,
    ControlInputSnapshot* snapshot,
    XrTime locateTime = 0);

// Sends one resolved OpenXR haptic command to the streamer. A zero duration
// and amplitude is the stop representation.
bool controlSendHaptic(
    XrSession session,
    ControlHand hand,
    uint64_t durationNanoseconds,
    float frequency,
    float amplitude);

// Registers a swapchain's images; on daemon rejection or socket failure the
// runtime disconnects and continues headless.
void controlRegisterSwapchain(
    XrSwapchain swapchain,
    uint32_t width,
    uint32_t height,
    int64_t dxgiFormat,
    const uint32_t* iosurfaceIds,
    uint32_t imageCount);

// Sends DestroySwapchain and waits for the ack (bounded) so the caller may
// release the D3D11 textures afterwards; the daemon holds surface retains
// until this exchange or the socket closes.
void controlUnregisterSwapchain(XrSwapchain swapchain);

struct ControlFrameView {
    uint64_t swapchainId;
    uint32_t imageIndex;
    uint32_t imageArrayIndex;
    XrRect2Di rect;
    XrPosef pose;
    XrFovf fov;
};

// Copies one submitted array slice into its IOSurface-backed 2D export
// texture and rewrites imageIndex to the flattened registered-surface index.
// Simple non-array swapchains remain direct and are only normalized.
bool prepareSwapchainViewForExport(
    ID3D11DeviceContext* context,
    ControlFrameView* view);

// Queues FrameReady: signals the session fence with a monotonic frame
// number on the caller's thread (must be the xrEndFrame thread, which owns
// the immediate context per XR_KHR_D3D11_enable), and a waiter thread sends
// the message only after the fence completes (Phase 1 frame-done contract).
// A poseTag of an earlier tracking generation is sent as no timestamp.
void controlFrameReady(
    int64_t displayTime,
    const ControlPoseTag& poseTag,
    const ControlFrameView* views,
    uint32_t viewCount,
    uint64_t traceFrame = 0);

#ifdef BASALT_CONTROL_TEST_SEAM
// See control.cpp. Marks the session connected without a daemon, and feeds
// one HeadPose or InputReset message to the receiver's own parsers.
void controlTestConnect(XrSession session);
bool controlTestReceive(uint16_t type, const uint8_t* payload, size_t payloadLength);
#endif

}  // namespace basalt
