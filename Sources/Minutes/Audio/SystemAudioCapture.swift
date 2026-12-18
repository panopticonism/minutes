import AVFoundation
import AudioToolbox
import CoreAudio
import MinutesAudio
import os

/// Records everything the Mac plays (the other people in a Zoom/Meet/Teams call) with a Core Audio process tap.
/// No bot joins the call and no screen-recording permission is needed: macOS asks once for
/// "System Audio Recording Only".
final class SystemAudioCapture {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "minutes.system-audio", qos: .userInitiated)
    private var device: AudioObjectID?
    private var deviceRate: Double?
    /// When audio last arrived (or capture started). Arrives all the time, also while nothing plays.
    private let lastSound = OSAllocatedUnfairLock(initialState: Date())
    private var rateListener: AudioObjectPropertyListenerBlock?

    /// The Mac's output changed (or runs at a new rate, as Bluetooth headsets do when their microphone
    /// turns on): the capture is tied to the old one and has to be set up again.
    /// Nil while all is well, otherwise what happened.
    var staleReason: String? {
        guard let now = AudioDevices.defaultOutput else { return "no output device" }
        if now != device { return "the output changed" }
        if AudioDevices.sampleRate(now) != deviceRate { return "the output's rate changed" }
        return Date().timeIntervalSince(lastSound.withLock { $0 }) > 4 ? "nothing arrived for 4 s" : nil
    }

    func start(handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        do { try startTap(handler: handler) } catch {
            stop()
            throw error
        }
    }

    private func startTap(handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        guard let output = AudioDevices.defaultOutput, let outputUID = AudioDevices.uid(output) else {
            throw CaptureError.noOutput
        }
        device = output
        deviceRate = AudioDevices.sampleRate(output)

        // 1. A private, global stereo tap on all processes' output. Audio keeps playing normally.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "Minutes"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "create the system audio tap")
        tapID = tap

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd), "read the tap's audio format")
        guard let format = AVAudioFormat(streamDescription: &asbd) else { throw CaptureError.badFormat }

        // 2. A private aggregate device around the default output device, with the tap attached.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Minutes System Audio",
            kAudioAggregateDeviceUIDKey: "minutes-tap-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            // Don't wait for something to play: audio arrives from the start, so silence means trouble.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg), "create the capture device")
        aggregateID = agg

        // 3. Read the tapped audio.
        // The tap's rate follows the device's, also while recording (a Bluetooth headset drops to 16 or 24 kHz
        // when its microphone turns on). Reading it once would label those samples wrongly and speed up the audio.
        let rate = LiveFormat(format, rate: AudioDevices.sampleRate(aggregateID))
        let listener: AudioObjectPropertyListenerBlock = { [aggregateID] _, _ in
            rate.update(AudioDevices.sampleRate(aggregateID))
        }
        var rateAddress = AudioDevices.address(kAudioDevicePropertyNominalSampleRate)
        try check(AudioObjectAddPropertyListenerBlock(aggregateID, &rateAddress, queue, listener), "follow the audio format")
        rateListener = listener

        lastSound.withLock { $0 = Date() }
        var proc: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [lastSound] _, inputData, _, _, _ in
            lastSound.withLock { $0 = Date() }
            guard let buffer = TapStreams.tapped(in: inputData, format: rate.format),
                  let mono = AudioUtil.monoCopy(of: buffer) else { return }
            handler(mono)
        }, "attach to the capture device")
        procID = proc
        try check(AudioDeviceStart(aggregateID, procID), "start system audio capture")
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let rateListener {
                var address = AudioDevices.address(kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(aggregateID, &address, queue, rateListener)
            }
            rateListener = nil
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            procID = nil
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit { stop() }
}

/// The tap's format with the rate it runs at now. Used on the capture queue only.
private final class LiveFormat: @unchecked Sendable {
    private(set) var format: AVAudioFormat

    init(_ format: AVAudioFormat, rate: Double?) {
        self.format = format
        update(rate)
    }

    func update(_ rate: Double?) {
        guard let rate, rate > 0, rate != format.sampleRate else { return }
        var asbd = format.streamDescription.pointee
        asbd.mSampleRate = rate
        if let f = AVAudioFormat(streamDescription: &asbd) { format = f }
    }
}

private func check(_ status: OSStatus, _ what: String) throws {
    guard status == noErr else { throw CaptureError.coreAudio(what, status) }
}
