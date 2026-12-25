import CoreAudio
import CoreMediaIO
import Foundation
import os

/// Reports when any app uses the microphone or camera. macOS then shows a dot beside the Mac's camera and draws it
/// over everything else. This only asks whether they are in use; it never listens or looks itself.
@MainActor
final class IndicatorMonitor {
    var onChange: (Bool) -> Void = { _ in }
    private var active = false
    private var watched: Set<AudioObjectID> = []
    private var microphones: Set<AudioObjectID> = []
    private var recheck: Timer?
    private let log = Logger(subsystem: "local.agentwatch", category: "indicator")
    private var cameras: Set<CMIOObjectID> = []
    private var off: Task<Void, Never>?

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let cameraSystem = CMIOObjectID(kCMIOObjectSystemObject)

    func start() {
        var processes = Self.audio(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(Self.system, &processes, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        var inputs = Self.audio(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(Self.system, &inputs, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        var devices = Self.camera(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        CMIOObjectAddPropertyListenerBlock(Self.cameraSystem, &devices, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        // macOS never announces changes to IsRunningInput itself, only to IsRunning and to devices. So those are the
        // cue to look, and IsRunningInput is only read.
        let processes = Set(Self.objects(kAudioHardwarePropertyProcessObjectList))
        for id in processes.subtracting(watched) {
            var address = Self.audio(kAudioProcessPropertyIsRunning)
            AudioObjectAddPropertyListenerBlock(id, &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.check() }
            }
        }
        watched = processes
        let inputs = Set(Self.objects(kAudioHardwarePropertyDevices).filter { Self.hasStreams($0, kAudioObjectPropertyScopeInput) })
        for id in inputs.subtracting(microphones) {
            var address = Self.audio(kAudioDevicePropertyDeviceIsRunningSomewhere)
            AudioObjectAddPropertyListenerBlock(id, &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.check() }
            }
        }
        microphones = inputs
        let devices = Set(Self.cameraDevices())
        for id in devices.subtracting(cameras) {
            var address = Self.camera(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            CMIOObjectAddPropertyListenerBlock(id, &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.check() }
            }
        }
        cameras = devices
        check()
    }

    private func check() {
        let now = watched.contains(where: Self.records) || microphones.contains(where: Self.listens)
            || cameras.contains(where: Self.films)
        if now {
            off?.cancel()
            off = nil
            set(true)
        } else if active, off == nil {
            // The dot stays a little longer than the recording.
            off = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { self?.off = nil; self?.set(false) }
            }
        }
    }

    private func set(_ value: Bool) {
        guard value != active else { return }
        active = value
        log.notice("Microphone or camera \(value ? "in use" : "off", privacy: .public)")
        // Not every way of stopping is announced, so keep looking until it's over.
        recheck?.invalidate()
        recheck = value ? .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        } : nil
        onChange(value)
    }

    private static func audio(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func camera(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        .init(mSelector: selector, mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
              mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = audio(selector), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == 0 else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func hasStreams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        var address = audio(kAudioDevicePropertyStreams), size: UInt32 = 0
        address.mScope = scope
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == 0 && size > 0
    }

    /// Only for devices that can't play sound: a headset playing music also counts as running.
    private static func listens(_ device: AudioObjectID) -> Bool {
        guard !hasStreams(device, kAudioObjectPropertyScopeOutput) else { return false }
        var address = audio(kAudioDevicePropertyDeviceIsRunningSomewhere), value: UInt32 = 0, size: UInt32 = 4
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == 0 && value != 0
    }

    private static func records(_ process: AudioObjectID) -> Bool {
        var address = audio(kAudioProcessPropertyIsRunningInput), value: UInt32 = 0, size: UInt32 = 4
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == 0 && value != 0
    }

    private static func cameraDevices() -> [CMIOObjectID] {
        var address = camera(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices)), size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(cameraSystem, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(cameraSystem, &address, 0, nil, size, &used, &ids) == 0 else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func films(_ device: CMIOObjectID) -> Bool {
        var address = camera(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        var value: UInt32 = 0, used: UInt32 = 0
        return CMIOObjectGetPropertyData(device, &address, 0, nil, 4, &used, &value) == 0 && value != 0
    }
}
