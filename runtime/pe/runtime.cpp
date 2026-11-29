// Declares XR_KHR_win32_convert_performance_counter_time in this file only.
#define XR_USE_PLATFORM_WIN32
#include "runtime.hpp"
#include "frame_trace.hpp"

#include <windows.h>

#include <openxr/openxr_reflection.h>

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>

namespace {

constexpr uintptr_t kFirstInstanceHandle = static_cast<uintptr_t>(0x10000);
constexpr uintptr_t kInstanceHandleStride = static_cast<uintptr_t>(0x10);
constexpr int64_t kNanosecondsPerSecond = 1'000'000'000;

SRWLOCK gInstanceLock = SRWLOCK_INIT;
uintptr_t gNextInstanceHandle = kFirstInstanceHandle;
XrInstance gLiveInstance = XR_NULL_HANDLE;
bool gD3D11ExtensionEnabled = false;
bool gPerformanceCounterExtensionEnabled = false;
bool gDisplayRefreshRateExtensionEnabled = false;

// Whether an engine name names Unreal Engine, ignoring ASCII case. Unreal's
// OpenXR plugin reports "Unreal Engine".
bool isUnrealEngine(const char* engineName) {
    static constexpr char kUnreal[] = "unreal";
    for (const char* start = engineName; *start != '\0'; ++start) {
        size_t index = 0;
        while (kUnreal[index] != '\0') {
            const char letter = start[index];
            const char lower = letter >= 'A' && letter <= 'Z' ? static_cast<char>(letter - 'A' + 'a') : letter;
            if (lower != kUnreal[index]) {
                break;
            }
            ++index;
        }
        if (kUnreal[index] == '\0') {
            return true;
        }
    }
    return false;
}

// Unreal Engine 5 draws both eyes in one pass (instanced stereo) and closes at
// start, with "Unable to use Instanced Stereo Rendering", unless its Direct3D
// 11 device reports that any shader stage can choose the viewport and the
// render-target array slice. TrailBridge's DXMT build reports that only when
// this variable asks (runtime/dxmt-fork, patch 0004): Unity keeps single-pass
// shaders whenever it is reported and then lights one eye only. Unreal asks
// OpenXR for the adapter before it creates its device, so the request reaches
// the device in time. The variable stays set for the rest of the process and
// its children; a process that never creates an Unreal Engine instance, such
// as a Unity game or one that reaches OpenXR through OpenComposite, never
// sets it.
void requestArrayIndexFromAnyShader() {
    static std::atomic<bool> logged{false};
    if (SetEnvironmentVariableW(L"DXMT_BASALT_ARRAY_INDEX_FROM_ANY_SHADER", L"1") &&
        !logged.exchange(true)) {
        std::fprintf(stderr,
                     "Basalt OpenXR: Unreal Engine game; Direct3D 11 reports viewport and "
                     "render-target array indices from any shader, which its instanced stereo needs\n");
    }
}

XrResult XRAPI_CALL basaltEnumerateInstanceExtensionProperties(
    const char* layerName,
    uint32_t propertyCapacityInput,
    uint32_t* propertyCountOutput,
    XrExtensionProperties* properties) {
    if (propertyCountOutput == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    if (layerName != nullptr) {
        return XR_ERROR_API_LAYER_NOT_PRESENT;
    }

    // D3D11 only where DXMT supplies the device. Converting
    // QueryPerformanceCounter values needs nothing else, and Unity's OpenXR
    // plugin requires that extension on Windows: without it the loader
    // refuses xrCreateInstance and the game falls back to the desktop.
    // Valve's refresh-rate feature for Unity holds BONELAB on its loading
    // splash until the display refresh rate extension answers.
    struct Advertised {
        const char* name;
        uint32_t version;
    };
    Advertised advertised[3]{};
    uint32_t count = 0;
    if (basalt::isD3D11RuntimeAvailable()) {
        advertised[count++] = {XR_KHR_D3D11_ENABLE_EXTENSION_NAME, XR_KHR_D3D11_enable_SPEC_VERSION};
    }
    advertised[count++] = {
        XR_KHR_WIN32_CONVERT_PERFORMANCE_COUNTER_TIME_EXTENSION_NAME,
        XR_KHR_win32_convert_performance_counter_time_SPEC_VERSION};
    advertised[count++] = {
        XR_FB_DISPLAY_REFRESH_RATE_EXTENSION_NAME,
        XR_FB_display_refresh_rate_SPEC_VERSION};

    *propertyCountOutput = count;
    if (propertyCapacityInput == 0) {
        return XR_SUCCESS;
    }
    if (properties == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    if (propertyCapacityInput < count) {
        return XR_ERROR_SIZE_INSUFFICIENT;
    }
    for (uint32_t index = 0; index < count; ++index) {
        if (properties[index].type != XR_TYPE_EXTENSION_PROPERTIES) {
            return XR_ERROR_VALIDATION_FAILURE;
        }
    }
    for (uint32_t index = 0; index < count; ++index) {
        std::strncpy(
            properties[index].extensionName,
            advertised[index].name,
            XR_MAX_EXTENSION_NAME_SIZE - 1);
        properties[index].extensionName[XR_MAX_EXTENSION_NAME_SIZE - 1] = '\0';
        properties[index].extensionVersion = advertised[index].version;
    }
    return XR_SUCCESS;
}

XrResult XRAPI_CALL basaltEnumerateApiLayerProperties(
    uint32_t propertyCapacityInput,
    uint32_t* propertyCountOutput,
    XrApiLayerProperties* properties) {
    if (propertyCountOutput == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    *propertyCountOutput = 0;
    if (propertyCapacityInput > 0 && properties == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    return XR_SUCCESS;
}

XrResult XRAPI_CALL basaltCreateInstance(
    const XrInstanceCreateInfo* createInfo,
    XrInstance* instance) {
    if (instance == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    *instance = XR_NULL_HANDLE;
    if (createInfo == nullptr || createInfo->type != XR_TYPE_INSTANCE_CREATE_INFO) {
        return XR_ERROR_VALIDATION_FAILURE;
    }

    if (createInfo->createFlags != 0 ||
        (createInfo->enabledApiLayerCount != 0 && createInfo->enabledApiLayerNames == nullptr) ||
        (createInfo->enabledExtensionCount != 0 && createInfo->enabledExtensionNames == nullptr)) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    if (createInfo->applicationInfo.applicationName[0] == '\0' ||
        std::memchr(createInfo->applicationInfo.applicationName, '\0', XR_MAX_APPLICATION_NAME_SIZE) == nullptr ||
        std::memchr(createInfo->applicationInfo.engineName, '\0', XR_MAX_ENGINE_NAME_SIZE) == nullptr) {
        std::fprintf(stderr, "Basalt OpenXR: xrCreateInstance rejected an invalid application or engine name\n");
        return XR_ERROR_NAME_INVALID;
    }

    const XrVersion requestedVersion = createInfo->applicationInfo.apiVersion;
    if (requestedVersion < XR_MAKE_VERSION(1, 0, 0) ||
        requestedVersion >= XR_MAKE_VERSION(1, 1, 0)) {
        std::fprintf(
            stderr,
            "Basalt OpenXR: unsupported application API version %u.%u.%u (runtime supports OpenXR 1.0)\n",
            XR_VERSION_MAJOR(requestedVersion),
            XR_VERSION_MINOR(requestedVersion),
            XR_VERSION_PATCH(requestedVersion));
        return XR_ERROR_API_VERSION_UNSUPPORTED;
    }
    bool enableD3D11 = false;
    bool enablePerformanceCounter = false;
    bool enableDisplayRefreshRate = false;
    for (uint32_t index = 0; index < createInfo->enabledExtensionCount; ++index) {
        const char* extensionName = createInfo->enabledExtensionNames[index];
        if (extensionName == nullptr) {
            std::fprintf(stderr, "Basalt OpenXR: null enabled extension name at index %u\n", index);
            return XR_ERROR_VALIDATION_FAILURE;
        }
        if (std::strcmp(extensionName, XR_KHR_WIN32_CONVERT_PERFORMANCE_COUNTER_TIME_EXTENSION_NAME) == 0) {
            enablePerformanceCounter = true;
            continue;
        }
        if (std::strcmp(extensionName, XR_FB_DISPLAY_REFRESH_RATE_EXTENSION_NAME) == 0) {
            enableDisplayRefreshRate = true;
            continue;
        }
        if (std::strcmp(extensionName, XR_KHR_D3D11_ENABLE_EXTENSION_NAME) != 0) {
            std::fprintf(stderr, "Basalt OpenXR: unsupported enabled extension '%s'\n", extensionName);
            return XR_ERROR_EXTENSION_NOT_PRESENT;
        }
        if (!basalt::isD3D11RuntimeAvailable()) {
            std::fprintf(stderr, "Basalt OpenXR: D3D11 runtime support is unavailable\n");
            return XR_ERROR_EXTENSION_NOT_PRESENT;
        }
        enableD3D11 = true;
    }

    AcquireSRWLockExclusive(&gInstanceLock);
    if (gLiveInstance != XR_NULL_HANDLE) {
        ReleaseSRWLockExclusive(&gInstanceLock);
        return XR_ERROR_LIMIT_REACHED;
    }
    if (gNextInstanceHandle > UINTPTR_MAX - kInstanceHandleStride) {
        ReleaseSRWLockExclusive(&gInstanceLock);
        return XR_ERROR_LIMIT_REACHED;
    }
    gLiveInstance = reinterpret_cast<XrInstance>(gNextInstanceHandle);
    gD3D11ExtensionEnabled = enableD3D11;
    gPerformanceCounterExtensionEnabled = enablePerformanceCounter;
    gDisplayRefreshRateExtensionEnabled = enableDisplayRefreshRate;
    gNextInstanceHandle += kInstanceHandleStride;
    *instance = gLiveInstance;
    ReleaseSRWLockExclusive(&gInstanceLock);
    if (isUnrealEngine(createInfo->applicationInfo.engineName)) {
        requestArrayIndexFromAnyShader();
    }
    basalt::frameTraceStart();
    return XR_SUCCESS;
}

XrResult XRAPI_CALL basaltDestroyInstance(XrInstance instance) {
    if (instance == XR_NULL_HANDLE) {
        return XR_ERROR_HANDLE_INVALID;
    }

    AcquireSRWLockExclusive(&gInstanceLock);
    if (instance != gLiveInstance) {
        ReleaseSRWLockExclusive(&gInstanceLock);
        return XR_ERROR_HANDLE_INVALID;
    }
    gLiveInstance = XR_NULL_HANDLE;
    gD3D11ExtensionEnabled = false;
    gPerformanceCounterExtensionEnabled = false;
    gDisplayRefreshRateExtensionEnabled = false;
    ReleaseSRWLockExclusive(&gInstanceLock);
    basalt::invalidateSessionForInstance(instance);
    basalt::invalidateInputForInstance(instance);
    basalt::invalidatePathsForInstance(instance);
    basalt::frameTraceStop();
    return XR_SUCCESS;
}

XrResult XRAPI_CALL basaltResultToString(
    XrInstance instance,
    XrResult value,
    char buffer[XR_MAX_RESULT_STRING_SIZE]) {
    if (!basalt::isValidInstance(instance)) {
        return XR_ERROR_HANDLE_INVALID;
    }
    if (buffer == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }

    const char* known = nullptr;
#define BASALT_RESULT_ENTRY(name, unused_value) \
    if (known == nullptr && value == name) {    \
        known = #name;                          \
    }
    XR_LIST_ENUM_XrResult(BASALT_RESULT_ENTRY)
#undef BASALT_RESULT_ENTRY
    if (known != nullptr) {
        std::strncpy(buffer, known, XR_MAX_RESULT_STRING_SIZE - 1);
        buffer[XR_MAX_RESULT_STRING_SIZE - 1] = '\0';
    } else {
        std::snprintf(
            buffer,
            XR_MAX_RESULT_STRING_SIZE,
            XR_FAILED(value) ? "XR_UNKNOWN_FAILURE_VALUE_%d" : "XR_UNKNOWN_SUCCESS_VALUE_%d",
            static_cast<int>(value));
    }
    return XR_SUCCESS;
}

XrResult XRAPI_CALL basaltStructureTypeToString(
    XrInstance instance,
    XrStructureType value,
    char buffer[XR_MAX_STRUCTURE_NAME_SIZE]) {
    if (!basalt::isValidInstance(instance)) {
        return XR_ERROR_HANDLE_INVALID;
    }
    if (buffer == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }

    const char* known = nullptr;
#define BASALT_STRUCTURE_ENTRY(name, unused_value) \
    if (known == nullptr && value == name) {       \
        known = #name;                             \
    }
    XR_LIST_ENUM_XrStructureType(BASALT_STRUCTURE_ENTRY)
#undef BASALT_STRUCTURE_ENTRY
    if (known != nullptr) {
        std::strncpy(buffer, known, XR_MAX_STRUCTURE_NAME_SIZE - 1);
        buffer[XR_MAX_STRUCTURE_NAME_SIZE - 1] = '\0';
    } else {
        std::snprintf(
            buffer,
            XR_MAX_STRUCTURE_NAME_SIZE,
            "XR_UNKNOWN_STRUCTURE_TYPE_%d",
            static_cast<int>(value));
    }
    return XR_SUCCESS;
}

XrResult XRAPI_CALL basaltGetInstanceProperties(
    XrInstance instance,
    XrInstanceProperties* instanceProperties) {
    if (!basalt::isValidInstance(instance)) {
        return XR_ERROR_HANDLE_INVALID;
    }
    if (instanceProperties == nullptr ||
        instanceProperties->type != XR_TYPE_INSTANCE_PROPERTIES) {
        return XR_ERROR_VALIDATION_FAILURE;
    }

    instanceProperties->runtimeVersion = basalt::kRuntimeVersion;
    std::strncpy(
        instanceProperties->runtimeName,
        "BasaltVR M4 prototype",
        XR_MAX_RUNTIME_NAME_SIZE - 1);
    instanceProperties->runtimeName[XR_MAX_RUNTIME_NAME_SIZE - 1] = '\0';
    return XR_SUCCESS;
}

bool isPerformanceCounterExtensionEnabled(XrInstance instance) {
    if (instance == XR_NULL_HANDLE) {
        return false;
    }
    AcquireSRWLockShared(&gInstanceLock);
    const bool enabled = instance == gLiveInstance && gPerformanceCounterExtensionEnabled;
    ReleaseSRWLockShared(&gInstanceLock);
    return enabled;
}

// XR_KHR_win32_convert_performance_counter_time. The runtime's XrTime is the
// QueryPerformanceCounter value in nanoseconds with no offset: frame.cpp,
// input.cpp and control.cpp all scale the counter exactly this way. So a
// converted counter lands on the same clock as xrWaitFrame's
// predictedDisplayTime, and converting back inverts the same scaling.
XrResult checkPerformanceCounterCall(XrInstance instance, const void* output, int64_t* frequency) {
    if (!basalt::isValidInstance(instance)) {
        return XR_ERROR_HANDLE_INVALID;
    }
    if (!isPerformanceCounterExtensionEnabled(instance)) {
        return XR_ERROR_FUNCTION_UNSUPPORTED;
    }
    if (output == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    LARGE_INTEGER value{};
    if (!QueryPerformanceFrequency(&value) || value.QuadPart <= 0) {
        return XR_ERROR_RUNTIME_FAILURE;
    }
    *frequency = value.QuadPart;
    return XR_SUCCESS;
}

XrResult XRAPI_CALL basaltConvertWin32PerformanceCounterToTime(
    XrInstance instance,
    const LARGE_INTEGER* performanceCounter,
    XrTime* time) {
    int64_t frequency = 0;
    const XrResult check = checkPerformanceCounterCall(instance, time, &frequency);
    if (check != XR_SUCCESS) {
        return check;
    }
    if (performanceCounter == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    const int64_t counter = performanceCounter->QuadPart;
    if (counter <= 0) {
        return XR_ERROR_TIME_INVALID;
    }
    const int64_t seconds = counter / frequency;
    const int64_t remainder = counter % frequency;
    // remainder < frequency, so the product fits for any counter frequency
    // up to 9.2 GHz, the same bound the runtime clock itself relies on.
    if (seconds > INT64_MAX / kNanosecondsPerSecond ||
        remainder > INT64_MAX / kNanosecondsPerSecond) {
        return XR_ERROR_TIME_INVALID;
    }
    const int64_t whole = seconds * kNanosecondsPerSecond;
    const int64_t fraction = (remainder * kNanosecondsPerSecond) / frequency;
    if (whole > INT64_MAX - fraction || whole + fraction <= 0) {
        return XR_ERROR_TIME_INVALID;
    }
    *time = static_cast<XrTime>(whole + fraction);
    return XR_SUCCESS;
}

XrResult XRAPI_CALL basaltConvertTimeToWin32PerformanceCounter(
    XrInstance instance,
    XrTime time,
    LARGE_INTEGER* performanceCounter) {
    int64_t frequency = 0;
    const XrResult check = checkPerformanceCounterCall(instance, performanceCounter, &frequency);
    if (check != XR_SUCCESS) {
        return check;
    }
    if (time <= 0) {
        return XR_ERROR_TIME_INVALID;
    }
    const int64_t seconds = time / kNanosecondsPerSecond;
    const int64_t nanoseconds = time % kNanosecondsPerSecond;
    if (seconds > INT64_MAX / frequency || frequency > INT64_MAX / kNanosecondsPerSecond) {
        return XR_ERROR_TIME_INVALID;
    }
    const int64_t whole = seconds * frequency;
    const int64_t fraction = (nanoseconds * frequency) / kNanosecondsPerSecond;
    if (whole > INT64_MAX - fraction) {
        return XR_ERROR_TIME_INVALID;
    }
    performanceCounter->QuadPart = static_cast<LONGLONG>(whole + fraction);
    return XR_SUCCESS;
}

template <typename Function>
PFN_xrVoidFunction asVoidFunction(Function function) {
    return reinterpret_cast<PFN_xrVoidFunction>(function);
}

}  // namespace

namespace basalt {

bool isValidInstance(XrInstance instance) {
    if (instance == XR_NULL_HANDLE) {
        return false;
    }
    AcquireSRWLockShared(&gInstanceLock);
    const bool valid = instance == gLiveInstance;
    ReleaseSRWLockShared(&gInstanceLock);
    return valid;
}

bool isD3D11ExtensionEnabled(XrInstance instance) {
    if (instance == XR_NULL_HANDLE) {
        return false;
    }
    AcquireSRWLockShared(&gInstanceLock);
    const bool enabled = instance == gLiveInstance && gD3D11ExtensionEnabled;
    ReleaseSRWLockShared(&gInstanceLock);
    return enabled;
}

bool isDisplayRefreshRateExtensionEnabled(XrInstance instance) {
    if (instance == XR_NULL_HANDLE) {
        return false;
    }
    AcquireSRWLockShared(&gInstanceLock);
    const bool enabled = instance == gLiveInstance && gDisplayRefreshRateExtensionEnabled;
    ReleaseSRWLockShared(&gInstanceLock);
    return enabled;
}

XrResult XRAPI_CALL getInstanceProcAddr(
    XrInstance instance,
    const char* name,
    PFN_xrVoidFunction* function) {
    if (function == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }
    *function = nullptr;
    if (name == nullptr) {
        return XR_ERROR_VALIDATION_FAILURE;
    }

    if (std::strcmp(name, "xrGetInstanceProcAddr") == 0) {
        *function = asVoidFunction(getInstanceProcAddr);
    } else if (std::strcmp(name, "xrEnumerateInstanceExtensionProperties") == 0) {
        *function = asVoidFunction(basaltEnumerateInstanceExtensionProperties);
    } else if (std::strcmp(name, "xrEnumerateApiLayerProperties") == 0) {
        *function = asVoidFunction(basaltEnumerateApiLayerProperties);
    } else if (std::strcmp(name, "xrCreateInstance") == 0) {
        *function = asVoidFunction(basaltCreateInstance);
    } else if (std::strcmp(name, "xrDestroyInstance") == 0) {
        *function = asVoidFunction(basaltDestroyInstance);
    } else if (std::strcmp(name, "xrGetInstanceProperties") == 0) {
        *function = asVoidFunction(basaltGetInstanceProperties);
    } else if (std::strcmp(name, "xrResultToString") == 0) {
        *function = asVoidFunction(basaltResultToString);
    } else if (std::strcmp(name, "xrStructureTypeToString") == 0) {
        *function = asVoidFunction(basaltStructureTypeToString);
    } else if (std::strcmp(name, "xrStringToPath") == 0) {
        *function = asVoidFunction(stringToPath);
    } else if (std::strcmp(name, "xrPathToString") == 0) {
        *function = asVoidFunction(pathToString);
    } else if (std::strcmp(name, "xrCreateActionSet") == 0) {
        *function = asVoidFunction(createActionSet);
    } else if (std::strcmp(name, "xrDestroyActionSet") == 0) {
        *function = asVoidFunction(destroyActionSet);
    } else if (std::strcmp(name, "xrCreateAction") == 0) {
        *function = asVoidFunction(createAction);
    } else if (std::strcmp(name, "xrDestroyAction") == 0) {
        *function = asVoidFunction(destroyAction);
    } else if (std::strcmp(name, "xrSuggestInteractionProfileBindings") == 0) {
        *function = asVoidFunction(suggestInteractionProfileBindings);
    } else if (std::strcmp(name, "xrAttachSessionActionSets") == 0) {
        *function = asVoidFunction(attachSessionActionSets);
    } else if (std::strcmp(name, "xrGetCurrentInteractionProfile") == 0) {
        *function = asVoidFunction(getCurrentInteractionProfile);
    } else if (std::strcmp(name, "xrSyncActions") == 0) {
        *function = asVoidFunction(syncActions);
    } else if (std::strcmp(name, "xrGetActionStateBoolean") == 0) {
        *function = asVoidFunction(getActionStateBoolean);
    } else if (std::strcmp(name, "xrGetActionStateFloat") == 0) {
        *function = asVoidFunction(getActionStateFloat);
    } else if (std::strcmp(name, "xrGetActionStateVector2f") == 0) {
        *function = asVoidFunction(getActionStateVector2f);
    } else if (std::strcmp(name, "xrGetActionStatePose") == 0) {
        *function = asVoidFunction(getActionStatePose);
    } else if (std::strcmp(name, "xrEnumerateBoundSourcesForAction") == 0) {
        *function = asVoidFunction(enumerateBoundSourcesForAction);
    } else if (std::strcmp(name, "xrGetInputSourceLocalizedName") == 0) {
        *function = asVoidFunction(getInputSourceLocalizedName);
    } else if (std::strcmp(name, "xrApplyHapticFeedback") == 0) {
        *function = asVoidFunction(applyHapticFeedback);
    } else if (std::strcmp(name, "xrStopHapticFeedback") == 0) {
        *function = asVoidFunction(stopHapticFeedback);
    } else if (std::strcmp(name, "xrCreateActionSpace") == 0) {
        *function = asVoidFunction(createActionSpace);
    } else if (std::strcmp(name, "xrLocateSpace") == 0) {
        *function = asVoidFunction(locateSpace);
    } else if (std::strcmp(name, "xrLocateViews") == 0) {
        *function = asVoidFunction(locateViews);
    } else if (std::strcmp(name, "xrGetReferenceSpaceBoundsRect") == 0) {
        *function = asVoidFunction(getReferenceSpaceBoundsRect);
    } else if (std::strcmp(name, "xrGetSystem") == 0) {
        *function = asVoidFunction(getSystem);
    } else if (std::strcmp(name, "xrGetSystemProperties") == 0) {
        *function = asVoidFunction(getSystemProperties);
    } else if (std::strcmp(name, "xrEnumerateEnvironmentBlendModes") == 0) {
        *function = asVoidFunction(enumerateEnvironmentBlendModes);
    } else if (std::strcmp(name, "xrEnumerateViewConfigurations") == 0) {
        *function = asVoidFunction(enumerateViewConfigurations);
    } else if (std::strcmp(name, "xrGetViewConfigurationProperties") == 0) {
        *function = asVoidFunction(getViewConfigurationProperties);
    } else if (std::strcmp(name, "xrEnumerateViewConfigurationViews") == 0) {
        *function = asVoidFunction(enumerateViewConfigurationViews);
    } else if (std::strcmp(name, "xrGetD3D11GraphicsRequirementsKHR") == 0 &&
               isD3D11ExtensionEnabled(instance)) {
        *function = asVoidFunction(getD3D11GraphicsRequirements);
    } else if (std::strcmp(name, "xrConvertWin32PerformanceCounterToTimeKHR") == 0 &&
               isPerformanceCounterExtensionEnabled(instance)) {
        *function = asVoidFunction(basaltConvertWin32PerformanceCounterToTime);
    } else if (std::strcmp(name, "xrConvertTimeToWin32PerformanceCounterKHR") == 0 &&
               isPerformanceCounterExtensionEnabled(instance)) {
        *function = asVoidFunction(basaltConvertTimeToWin32PerformanceCounter);
    } else if (std::strcmp(name, "xrEnumerateDisplayRefreshRatesFB") == 0 &&
               isDisplayRefreshRateExtensionEnabled(instance)) {
        *function = asVoidFunction(enumerateDisplayRefreshRates);
    } else if (std::strcmp(name, "xrGetDisplayRefreshRateFB") == 0 &&
               isDisplayRefreshRateExtensionEnabled(instance)) {
        *function = asVoidFunction(getDisplayRefreshRate);
    } else if (std::strcmp(name, "xrRequestDisplayRefreshRateFB") == 0 &&
               isDisplayRefreshRateExtensionEnabled(instance)) {
        *function = asVoidFunction(requestDisplayRefreshRate);
    } else if (std::strcmp(name, "xrCreateSession") == 0) {
        *function = asVoidFunction(createSession);
    } else if (std::strcmp(name, "xrDestroySession") == 0) {
        *function = asVoidFunction(destroySession);
    } else if (std::strcmp(name, "xrPollEvent") == 0) {
        *function = asVoidFunction(pollEvent);
    } else if (std::strcmp(name, "xrBeginSession") == 0) {
        *function = asVoidFunction(beginSession);
    } else if (std::strcmp(name, "xrEndSession") == 0) {
        *function = asVoidFunction(endSession);
    } else if (std::strcmp(name, "xrRequestExitSession") == 0) {
        *function = asVoidFunction(requestExitSession);
    } else if (std::strcmp(name, "xrWaitFrame") == 0) {
        *function = asVoidFunction(waitFrame);
    } else if (std::strcmp(name, "xrBeginFrame") == 0) {
        *function = asVoidFunction(beginFrame);
    } else if (std::strcmp(name, "xrEndFrame") == 0) {
        *function = asVoidFunction(endFrame);
    } else if (std::strcmp(name, "xrEnumerateReferenceSpaces") == 0) {
        *function = asVoidFunction(enumerateReferenceSpaces);
    } else if (std::strcmp(name, "xrCreateReferenceSpace") == 0) {
        *function = asVoidFunction(createReferenceSpace);
    } else if (std::strcmp(name, "xrDestroySpace") == 0) {
        *function = asVoidFunction(destroySpace);
    } else if (std::strcmp(name, "xrEnumerateSwapchainFormats") == 0) {
        *function = asVoidFunction(enumerateSwapchainFormats);
    } else if (std::strcmp(name, "xrCreateSwapchain") == 0) {
        *function = asVoidFunction(createSwapchain);
    } else if (std::strcmp(name, "xrDestroySwapchain") == 0) {
        *function = asVoidFunction(destroySwapchain);
    } else if (std::strcmp(name, "xrEnumerateSwapchainImages") == 0) {
        *function = asVoidFunction(enumerateSwapchainImages);
    } else if (std::strcmp(name, "xrAcquireSwapchainImage") == 0) {
        *function = asVoidFunction(acquireSwapchainImage);
    } else if (std::strcmp(name, "xrWaitSwapchainImage") == 0) {
        *function = asVoidFunction(waitSwapchainImage);
    } else if (std::strcmp(name, "xrReleaseSwapchainImage") == 0) {
        *function = asVoidFunction(releaseSwapchainImage);
    }

    const bool globalCommand = std::strcmp(name, "xrEnumerateInstanceExtensionProperties") == 0 ||
                               std::strcmp(name, "xrEnumerateApiLayerProperties") == 0 ||
                               std::strcmp(name, "xrCreateInstance") == 0;
    if (instance == XR_NULL_HANDLE && !globalCommand) {
        *function = nullptr;
        return XR_ERROR_HANDLE_INVALID;
    }
    if (instance != XR_NULL_HANDLE && !isValidInstance(instance)) {
        *function = nullptr;
        return XR_ERROR_HANDLE_INVALID;
    }
    if (*function == nullptr) {
        return XR_ERROR_FUNCTION_UNSUPPORTED;
    }
    return XR_SUCCESS;
}

}  // namespace basalt
