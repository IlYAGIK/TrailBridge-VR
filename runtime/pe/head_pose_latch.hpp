#pragma once

#include <openxr/openxr.h>

#include <cstddef>
#include <cstdint>

namespace basalt {

// One received head sample: the Quest-space pose, the Quest clock value that
// identifies it to the headset, and when the runtime received it.
struct HeadPoseSample {
    XrPosef rawPose;
    uint64_t questTimestamp;
    XrTime arrival;
};

// Freezes the head pose of each frame. The runtime does not predict: a locate
// returns the newest received sample whatever time it names. A frame that is
// located more than once would therefore see the head move between calls,
// and the frame would be tagged with a newer sample than the one it was
// rendered with, so the headset would reproject it from the wrong pose.
//
// xrWaitFrame registers its predictedDisplayTime. The first locate for a
// registered time latches the newest sample, and every later locate for that
// time returns the same one until the frame ends. A latched sample that has
// grown stale is replaced by the newest one, so a frozen pose is never older
// than the caller's freshness limit. After the frame ends the time follows
// the newest sample again; the entry stays, remembering the last sample
// returned, so a later xrEndFrame naming that time can still be tagged. A
// time xrWaitFrame never returned has no entry and reads the newest sample.
// Not thread-safe: the owner serializes access.
class HeadPoseLatch {
public:
    // More than the frames an application can have between xrWaitFrame and
    // xrEndFrame, plus a few ended ones for resubmission.
    static constexpr size_t kCapacity = 8;

    void reset() {
        for (Entry& entry : entries_) {
            entry = {};
        }
        next_ = 0;
    }

    // Registers a predictedDisplayTime, replacing the oldest registration.
    void notePredicted(XrTime displayTime) {
        if (displayTime <= 0 || find(displayTime) != nullptr) {
            return;
        }
        entries_[next_] = {displayTime, true, false, {}};
        next_ = (next_ + 1) % kCapacity;
    }

    // The sample a locate for displayTime uses. `live` is the newest sample;
    // a latched sample that arrived before oldestFreshArrival is stale.
    HeadPoseSample resolve(
        XrTime displayTime, const HeadPoseSample& live, XrTime oldestFreshArrival) {
        Entry* entry = find(displayTime);
        if (entry == nullptr) {
            return live;
        }
        if (!entry->frozen || !entry->located ||
            entry->sample.arrival < oldestFreshArrival) {
            entry->sample = live;
            entry->located = true;
        }
        return entry->sample;
    }

    // Ends the frame registered for displayTime: its time is no longer frozen.
    void endFrame(XrTime displayTime) {
        if (Entry* entry = find(displayTime)) {
            entry->frozen = false;
        }
    }

    // The Quest timestamp of the sample last returned for a registered time.
    // False when the time was never registered or never located.
    bool located(XrTime displayTime, uint64_t* questTimestamp) const {
        for (const Entry& entry : entries_) {
            if (displayTime > 0 && entry.displayTime == displayTime && entry.located) {
                *questTimestamp = entry.sample.questTimestamp;
                return true;
            }
        }
        return false;
    }

private:
    struct Entry {
        XrTime displayTime = 0;  // 0 marks a free slot.
        bool frozen = false;
        bool located = false;
        HeadPoseSample sample{};
    };

    Entry* find(XrTime displayTime) {
        if (displayTime <= 0) {
            return nullptr;
        }
        for (Entry& entry : entries_) {
            if (entry.displayTime == displayTime) {
                return &entry;
            }
        }
        return nullptr;
    }

    Entry entries_[kCapacity]{};
    size_t next_ = 0;
};

}  // namespace basalt
