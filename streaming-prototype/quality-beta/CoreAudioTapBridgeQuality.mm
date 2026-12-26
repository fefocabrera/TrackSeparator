#import <AppKit/AppKit.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <Foundation/Foundation.h>

#include "CoreAudioTapBridge.h"
#include "StereoRing.h"

#include <cstdio>
#include <cstring>
#include <algorithm>
#include <vector>
#include <string>
#include <libproc.h>
#include <sys/proc.h>

namespace {
struct TapContext {
  // Absorb short CPU scheduling spikes before declaring a tap overrun.
  void* ring{ts_ring_create(48000U * 32U)};
  AudioObjectID tapID{kAudioObjectUnknown};
  AudioObjectID aggregateID{kAudioObjectUnknown};
  AudioDeviceIOProcID ioProcID{nullptr};
  char includedProcesses[256]{"none"};
};

void setError(char* out, size_t capacity, const char* message, OSStatus status = noErr) {
  if (out == nullptr || capacity == 0U) return;
  if (status == noErr)
    std::snprintf(out, capacity, "%s", message);
  else
    std::snprintf(out, capacity, "%s (Core Audio %d)", message,
                  static_cast<int>(status));
  out[capacity - 1U] = '\0';
}

bool getProcessObject(pid_t pid, AudioObjectID& processObject) {
  AudioObjectPropertyAddress address{kAudioHardwarePropertyTranslatePIDToProcessObject,
                                     kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain};
  UInt32 size = sizeof(processObject);
  return AudioObjectGetPropertyData(kAudioObjectSystemObject, &address,
                                    sizeof(pid), &pid, &size, &processObject) == noErr &&
         processObject != kAudioObjectUnknown;
}

struct SafariCandidate {
  pid_t pid;
  AudioObjectID processObject;
  std::string name;
};

std::vector<SafariCandidate> sourceAudioProcesses(NSArray<NSRunningApplication*>* spotifyApps) {
  std::vector<SafariCandidate> found;
  int byteCount = proc_listpids(PROC_ALL_PIDS, 0, nullptr, 0);
  if (byteCount <= 0) return found;
  std::vector<pid_t> pids(static_cast<size_t>(byteCount) / sizeof(pid_t) + 32U);
  byteCount = proc_listpids(PROC_ALL_PIDS, 0, pids.data(),
                            static_cast<int>(pids.size() * sizeof(pid_t)));
  if (byteCount <= 0) return found;
  const auto count = static_cast<size_t>(byteCount) / sizeof(pid_t);
  for (size_t index = 0; index < count; ++index) {
    const pid_t pid = pids[index];
    if (pid <= 0) continue;
    char name[PROC_PIDPATHINFO_MAXSIZE]{};
    if (proc_name(pid, name, sizeof(name)) <= 0) continue;
    const bool safari = std::strstr(name, "WebKit") != nullptr ||
                        std::strstr(name, "Safari") != nullptr;
    bool spotify = false;
    if (std::strstr(name, "Spotify") != nullptr) {
      char path[PROC_PIDPATHINFO_MAXSIZE]{};
      if (proc_pidpath(pid, path, sizeof(path)) > 0) {
        NSString* executable = [NSString stringWithUTF8String:path];
        for (NSRunningApplication* app in spotifyApps) {
          NSString* bundle = app.bundleURL.path;
          if (bundle && [executable hasPrefix:[bundle stringByAppendingString:@"/Contents/"]]) {
            spotify = true;
            break;
          }
        }
      }
    }
    if (!safari && !spotify) continue;
    AudioObjectID processObject = kAudioObjectUnknown;
    static_cast<void>(getProcessObject(pid, processObject));
    found.push_back({pid, processObject, spotify ? "Spotify" : name});
  }
  return found;
}

OSStatus inputCallback(AudioObjectID, const AudioTimeStamp*,
                       const AudioBufferList* inputData, const AudioTimeStamp*,
                       AudioBufferList*, const AudioTimeStamp*, void* clientData) {
  auto* context = static_cast<TapContext*>(clientData);
  if (context == nullptr || inputData == nullptr || inputData->mNumberBuffers == 0U)
    return noErr;
  const auto* buffers = inputData;
  if (buffers->mNumberBuffers == 1U) {
    const auto& buffer = buffers->mBuffers[0];
    if (buffer.mData == nullptr || buffer.mNumberChannels < 2U) return noErr;
    const auto frames = static_cast<size_t>(buffer.mDataByteSize / (sizeof(float) * buffer.mNumberChannels));
    static_cast<void>(ts_ring_push_interleaved(context->ring,
        static_cast<const float*>(buffer.mData), frames));
  } else if (buffers->mNumberBuffers >= 2U) {
    const auto& left = buffers->mBuffers[0];
    const auto& right = buffers->mBuffers[1];
    if (left.mData == nullptr || right.mData == nullptr) return noErr;
    const auto frames = static_cast<size_t>(std::min(left.mDataByteSize, right.mDataByteSize) / sizeof(float));
    static_cast<void>(ts_ring_push_planar(context->ring,
        static_cast<const float*>(left.mData), static_cast<const float*>(right.mData), frames));
  }
  return noErr;
}

void stopContext(TapContext* context) {
  if (context == nullptr) return;
  if (context->aggregateID != kAudioObjectUnknown && context->ioProcID != nullptr)
    static_cast<void>(AudioDeviceStop(context->aggregateID, context->ioProcID));
  if (context->aggregateID != kAudioObjectUnknown && context->ioProcID != nullptr)
    static_cast<void>(AudioDeviceDestroyIOProcID(context->aggregateID, context->ioProcID));
  context->ioProcID = nullptr;
  if (context->aggregateID != kAudioObjectUnknown)
    static_cast<void>(AudioHardwareDestroyAggregateDevice(context->aggregateID));
  context->aggregateID = kAudioObjectUnknown;
  if (context->tapID != kAudioObjectUnknown)
    static_cast<void>(AudioHardwareDestroyProcessTap(context->tapID));
  context->tapID = kAudioObjectUnknown;
}

bool outputDeviceHasOutput(AudioObjectID device) {
  AudioObjectPropertyAddress address{kAudioDevicePropertyStreamConfiguration,
                                     kAudioDevicePropertyScopeOutput,
                                     kAudioObjectPropertyElementMain};
  UInt32 size = 0;
  if (AudioObjectGetPropertyDataSize(device, &address, 0, nullptr, &size) != noErr || size == 0U)
    return false;
  std::vector<uint8_t> storage(size);
  auto* list = reinterpret_cast<AudioBufferList*>(storage.data());
  if (AudioObjectGetPropertyData(device, &address, 0, nullptr, &size, list) != noErr)
    return false;
  for (UInt32 i = 0; i < list->mNumberBuffers; ++i)
    if (list->mBuffers[i].mNumberChannels > 0U) return true;
  return false;
}

}  // namespace

extern "C" {
void* ts_tap_create(void) { return new TapContext(); }

int32_t ts_tap_start(void* handle, char* error, size_t errorCapacity) {
  auto* context = static_cast<TapContext*>(handle);
  if (context == nullptr || context->ring == nullptr) {
    setError(error, errorCapacity, "Audio ring buffer could not be allocated");
    return -1;
  }
  if (@available(macOS 14.2, *)) {
    @autoreleasepool {
      NSArray<NSRunningApplication*>* spotifyApps =
          [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.spotify.client"];
      AudioObjectID processObject = kAudioObjectUnknown;
      NSMutableArray<NSNumber*>* includedProcesses = [NSMutableArray array];
      std::string includedDescription;
      if (spotifyApps.count > 0 &&
          getProcessObject(spotifyApps.firstObject.processIdentifier, processObject)) {
        [includedProcesses addObject:@(processObject)];
        includedDescription = "Spotify";
      }
      const auto candidates = sourceAudioProcesses(spotifyApps);
      size_t usableSafariProcessCount = 0;
      for (const auto& candidate : candidates) {
        const pid_t pid = candidate.pid;
        const AudioObjectID safariObject = candidate.processObject;
        if (safariObject == kAudioObjectUnknown) continue;
        if (safariObject == processObject) continue;
        BOOL duplicate = NO;
        for (NSNumber* item in includedProcesses)
          if (item.unsignedIntValue == safariObject) { duplicate = YES; break; }
        if (duplicate) continue;
        [includedProcesses addObject:@(safariObject)];
        if (!includedDescription.empty()) includedDescription += ",";
        const bool spotify = candidate.name == "Spotify";
        includedDescription += std::string(spotify ? "Spotify(pid=" : "Safari/WebKit(pid=") +
                               std::to_string(pid) + ")";
        if (!spotify) ++usableSafariProcessCount;
      }
      if (includedProcesses.count == 0) {
        setError(error, errorCapacity, "Poné audio en Spotify o en Safari antes de iniciar el filtro");
        return -1;
      }
      if (usableSafariProcessCount == 0U)
        includedDescription += "; Safari/WebKit candidates=0 capturados";
      std::snprintf(context->includedProcesses, sizeof(context->includedProcesses), "%s",
                    includedDescription.c_str());

      CATapDescription* description = [[CATapDescription alloc]
          initStereoMixdownOfProcesses:includedProcesses];
      description.name = @"Spotify and Safari Stem Filter process tap";
      description.privateTap = YES;
      description.muteBehavior = CATapMuted;
      OSStatus status = AudioHardwareCreateProcessTap(description, &context->tapID);
      if (status != noErr) {
        context->tapID = kAudioObjectUnknown;
        setError(error, errorCapacity, "Could not create Spotify/Safari allowlist process tap", status);
        return -1;
      }

      AudioObjectPropertyAddress formatAddress{kAudioTapPropertyFormat,
                                               kAudioObjectPropertyScopeGlobal,
                                               kAudioObjectPropertyElementMain};
      AudioStreamBasicDescription format{};
      UInt32 formatSize = sizeof(format);
      status = AudioObjectGetPropertyData(context->tapID, &formatAddress, 0, nullptr,
                                          &formatSize, &format);
      const bool float32 = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0U;
      if (status != noErr || format.mSampleRate != 48000.0 ||
          format.mChannelsPerFrame != 2U || format.mBitsPerChannel != 32U || !float32) {
        stopContext(context);
        setError(error, errorCapacity,
                 "Beta requires Spotify capture in 48 kHz Float32 stereo", status);
        return -1;
      }

      CFStringRef tapUID = nullptr;
      AudioObjectPropertyAddress uidAddress{kAudioTapPropertyUID,
                                            kAudioObjectPropertyScopeGlobal,
                                            kAudioObjectPropertyElementMain};
      UInt32 uidSize = sizeof(tapUID);
      status = AudioObjectGetPropertyData(context->tapID, &uidAddress, 0, nullptr,
                                          &uidSize, &tapUID);
      if (status != noErr || tapUID == nullptr) {
        stopContext(context);
        setError(error, errorCapacity, "Core Audio did not return the tap UID", status);
        return -1;
      }
      NSString* tapUIDString = (__bridge NSString*)tapUID;
      NSDictionary* tapEntry = @{
        @kAudioSubTapUIDKey: tapUIDString,
        @kAudioSubTapDriftCompensationKey: @YES,
      };
      NSString* aggregateUID = [NSString stringWithFormat:@"com.trackseparator.%@",
                                                          NSUUID.UUID.UUIDString];
      NSDictionary* aggregateDescription = @{
        @kAudioAggregateDeviceNameKey: @"Live Track Separator private capture",
        @kAudioAggregateDeviceUIDKey: aggregateUID,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceIsStackedKey: @NO,
        @kAudioAggregateDeviceTapListKey: @[tapEntry],
        @kAudioAggregateDeviceTapAutoStartKey: @YES,
      };
      status = AudioHardwareCreateAggregateDevice(
          (__bridge CFDictionaryRef)aggregateDescription, &context->aggregateID);
      CFRelease(tapUID);
      if (status != noErr) {
        context->aggregateID = kAudioObjectUnknown;
        stopContext(context);
        setError(error, errorCapacity, "Could not create private tap device", status);
        return -1;
      }

      status = AudioDeviceCreateIOProcID(context->aggregateID, inputCallback, context,
                                         &context->ioProcID);
      if (status != noErr) {
        stopContext(context);
        setError(error, errorCapacity, "Could not prepare Spotify tap stream", status);
        return -1;
      }
      status = AudioDeviceStart(context->aggregateID, context->ioProcID);
      if (status != noErr) {
        stopContext(context);
        setError(error, errorCapacity, "Could not start Spotify tap stream", status);
        return -1;
      }
      return 0;
    }
  }
  setError(error, errorCapacity, "Core Audio process taps require macOS 14.2 or newer");
  return -1;
}

void ts_tap_stop(void* handle) { stopContext(static_cast<TapContext*>(handle)); }

void ts_tap_destroy(void* handle) {
  auto* context = static_cast<TapContext*>(handle);
  if (context == nullptr) return;
  stopContext(context);
  ts_ring_destroy(context->ring);
  delete context;
}

size_t ts_tap_available(void* handle) {
  auto* context = static_cast<TapContext*>(handle);
  return context == nullptr ? 0U : ts_ring_available(context->ring);
}

size_t ts_tap_read(void* handle, float* output, size_t frames) {
  auto* context = static_cast<TapContext*>(handle);
  return context == nullptr ? 0U : ts_ring_pop_interleaved(context->ring, output, frames);
}

uint64_t ts_tap_dropped(void* handle) {
  auto* context = static_cast<TapContext*>(handle);
  return context == nullptr ? 0U : ts_ring_dropped(context->ring);
}

const char* ts_tap_included_processes(void* handle) {
  auto* context = static_cast<TapContext*>(handle);
  return context == nullptr ? "none" : context->includedProcesses;
}

void* ts_capture_ring_create(void) { return ts_ring_create(48000U * 32U); }
void ts_capture_ring_destroy(void* ring) { ts_ring_destroy(ring); }
size_t ts_capture_ring_push_planar(void* ring, const float* left, const float* right, size_t frames) {
  return ts_ring_push_planar(ring, left, right, frames);
}
size_t ts_capture_ring_push_interleaved(void* ring, const float* input, size_t frames) {
  return ts_ring_push_interleaved(ring, input, frames);
}
size_t ts_capture_ring_available(const void* ring) { return ts_ring_available(ring); }
size_t ts_capture_ring_pop(void* ring, float* output, size_t frames) {
  return ts_ring_pop_interleaved(ring, output, frames);
}
uint64_t ts_capture_ring_dropped(const void* ring) { return ts_ring_dropped(ring); }

static std::vector<AudioObjectID> outputDevices() {
  AudioObjectPropertyAddress address{kAudioHardwarePropertyDevices,
                                     kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain};
  UInt32 bytes = 0;
  if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, nullptr,
                                     &bytes) != noErr || bytes == 0U)
    return {};
  std::vector<AudioObjectID> ids(bytes / sizeof(AudioObjectID));
  if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, nullptr,
                                 &bytes, ids.data()) != noErr)
    return {};
  std::vector<AudioObjectID> found;
  found.reserve(ids.size());
  for (const auto id : ids) {
    if (!outputDeviceHasOutput(id)) continue;
    found.push_back(id);
  }
  return found;
}

size_t ts_audio_output_device_count(void) { return outputDevices().size(); }

uint32_t ts_audio_output_device_id(size_t index) {
  const auto devices = outputDevices();
  return index < devices.size() ? devices[index] : 0U;
}

int32_t ts_audio_output_device_name(uint32_t device, char* name, size_t capacity) {
  if (name == nullptr || capacity == 0U) return -1;
  AudioObjectPropertyAddress nameAddress{kAudioObjectPropertyName,
                                         kAudioObjectPropertyScopeGlobal,
                                         kAudioObjectPropertyElementMain};
  CFStringRef value = nullptr;
  UInt32 size = sizeof(value);
  if (AudioObjectGetPropertyData(device, &nameAddress, 0, nullptr, &size,
                                 &value) != noErr || value == nullptr) {
    std::snprintf(name, capacity, "Audio device %u", device);
    return -1;
  }
  const bool converted = CFStringGetCString(value, name, capacity,
                                           kCFStringEncodingUTF8);
  CFRelease(value);
  return converted ? 0 : -1;
}

uint32_t ts_audio_default_output(void) {
  AudioObjectPropertyAddress address{kAudioHardwarePropertyDefaultOutputDevice,
                                     kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain};
  AudioObjectID device = kAudioObjectUnknown;
  UInt32 size = sizeof(device);
  if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, nullptr,
                                 &size, &device) != noErr)
    return 0U;
  return device;
}
}
