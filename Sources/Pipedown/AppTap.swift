import CoreAudio
import Foundation

/// What the sound thread works with. Plain memory, so that thread never touches a Swift object.
struct TapShared {
    /// The level asked for, written on the main thread.
    var target: Float = 1
    /// The level the last buffer ended on; the sound thread's own. Each buffer glides from it to `target`.
    var current: Float = 1
    /// Output channels the stereo pair goes to, counted from 0.
    var left: Int32 = 0
    var right: Int32 = 1
    // Counters for the self-test, filled only while `measure` is on.
    var measure = false
    var calls: Int64 = 0
    var frames: Int64 = 0
    var heardFrames: Int64 = 0
    var peakIn: Float = 0
    var peakOut: Float = 0
    var firstHeard: UInt64 = 0
}

/// One app's sound taken from the system and played back at another level.
///
/// The system gives the app's sound to a tap and keeps it away from the speakers; a private device
/// made of the tap and the real output plays it back, multiplied by the level. The playback runs
/// only while the app is making sound, so a silent app costs nothing.
///
/// The playback is started when the app starts playing, and loses nothing of the sound that way
/// (measured with `--self-test`: every sample of a one-second tone arrives). A tap keeps nothing
/// for later: a start that came late would cut the beginning, never delay the sound. The system can
/// also start the playback by itself (`kAudioAggregateDeviceTapAutoStartKey`), but that does delay
/// the sound, by 0.2 s.
///
/// Everything except `gain` is called on `AppTap.queue`.
final class AppTap {
    static let queue = DispatchQueue(label: "app.pipedown.taps", qos: .userInitiated)
    /// Apps often stop and start again between two sounds; the playback outlives pauses this long.
    /// Not longer: macOS shows its purple recording mark for exactly as long as the playback runs
    /// (seen on screen: no mark while the tap only exists, or holds a muted app), and starting
    /// again costs nothing.
    private static let linger: TimeInterval = 1

    let shared: UnsafeMutablePointer<TapShared>
    private var description: CATapDescription?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var processes: [AudioObjectID] = []
    private var running = false
    private var wanted = false
    private var stopTicket = 0

    init(gain: Float) {
        shared = .allocate(capacity: 1)
        shared.initialize(to: TapShared(target: gain, current: gain))
    }

    deinit {
        shared.deinitialize(count: 1)
        shared.deallocate()
    }

    /// The level, from 0 to 1. Safe from any thread: one number the sound thread reads.
    var gain: Float {
        get { shared.pointee.target }
        set { shared.pointee.target = newValue }
    }

    var isOpen: Bool { tapID != kAudioObjectUnknown }

    /// Brings the tap in line with the app: which processes play for it and whether any is playing now.
    /// False when the system refused, and then nothing of the app is held back.
    @discardableResult
    func update(processes: [AudioObjectID], playing: Bool) -> Bool {
        guard !processes.isEmpty else {
            close()
            return true
        }
        if !isOpen {
            guard open(processes) else {
                close()
                return false
            }
        } else if processes != self.processes {
            retarget(processes)
        }
        // At level 0 there is nothing to play: the app's own sound is held back already.
        setWanted(playing && gain > 0)
        return true
    }

    /// The output device changed: the private device is rebuilt around the new one.
    func outputChanged() {
        guard isOpen else { return }
        let was = wanted
        closeDevice()
        guard openDevice() else {
            close()
            return
        }
        if was { start() }
    }

    func close() {
        closeDevice()
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        description = nil
        processes = []
        wanted = false
    }

    // MARK: - Tap

    private func open(_ processes: [AudioObjectID]) -> Bool {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "Pipedown"
        description.isPrivate = true
        // The app's own sound stays away from the speakers for as long as the tap exists.
        description.muteBehavior = .muted
        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &id)
        guard status == noErr, id != kAudioObjectUnknown else {
            Log.error("tap: not created (\(status))")
            return false
        }
        tapID = id
        self.description = description
        self.processes = processes
        return openDevice()
    }

    /// The app started or ended a helper process: the same tap follows the new set.
    private func retarget(_ processes: [AudioObjectID]) {
        guard let description else { return }
        description.processes = processes
        var address = CA.address(kAudioTapPropertyDescription)
        var value = description
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(tapID, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        if status == noErr {
            self.processes = processes
        } else {
            // The slow way: a new tap.
            Log.debug("tap: could not be retargeted (\(status)), making a new one")
            let was = wanted
            close()
            if open(processes), was { setWanted(true) }
        }
    }

    // MARK: - Playback device

    private func openDevice() -> Bool {
        guard let description, let output = CA.outputDevice, let outputUID = CA.uid(of: output) else { return false }
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Pipedown",
            kAudioAggregateDeviceUIDKey: "app.pipedown.Pipedown." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device)
        guard status == noErr, device != kAudioObjectUnknown else {
            Log.error("tap: no playback device (\(status))")
            return false
        }
        deviceID = device

        // Where the stereo pair goes on this output (the first two channels on nearly every device).
        let pair = CA.list(output, kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput, of: UInt32(0))
        shared.pointee.left = pair.count == 2 && pair[0] > 0 ? Int32(pair[0]) - 1 : 0
        shared.pointee.right = pair.count == 2 && pair[1] > 0 ? Int32(pair[1]) - 1 : 1

        let shared = self.shared
        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, output, _ in
            renderTap(shared, input, output)
        }
        guard status == noErr, let proc else {
            Log.error("tap: no playback callback (\(status))")
            closeDevice()
            return false
        }
        procID = proc
        return true
    }

    private func closeDevice() {
        stopTicket += 1
        guard deviceID != kAudioObjectUnknown else { return }
        if let procID {
            if running { AudioDeviceStop(deviceID, procID) }
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        AudioHardwareDestroyAggregateDevice(deviceID)
        deviceID = AudioObjectID(kAudioObjectUnknown)
        procID = nil
        running = false
    }

    // MARK: - Running

    private func setWanted(_ wanted: Bool) {
        self.wanted = wanted
        stopTicket += 1
        if wanted {
            start()
        } else if running {
            let ticket = stopTicket
            AppTap.queue.asyncAfter(deadline: .now() + Self.linger) { [weak self] in
                guard let self, self.stopTicket == ticket, !self.wanted else { return }
                self.stop()
            }
        }
    }

    private func start() {
        guard !running, deviceID != kAudioObjectUnknown, let procID else { return }
        shared.pointee.current = shared.pointee.target
        let status = AudioDeviceStart(deviceID, procID)
        if status == noErr {
            running = true
            Log.debug("tap: playing")
        } else {
            // Never leave the app silent: without playback the tap goes too.
            Log.error("tap: playback did not start (\(status))")
            close()
        }
    }

    private func stop() {
        guard running, deviceID != kAudioObjectUnknown, let procID else { return }
        AudioDeviceStop(deviceID, procID)
        running = false
        Log.debug("tap: resting")
    }
}

// MARK: - The sound thread

/// One channel of a buffer list: where its first sample is, how far apart its samples are, and how many.
@inline(__always)
private func channel(_ list: UnsafeMutableAudioBufferListPointer, _ index: Int) -> (data: UnsafeMutablePointer<Float>, stride: Int, frames: Int)? {
    var first = 0
    for buffer in list {
        let count = Int(buffer.mNumberChannels)
        if index < first + count {
            guard count > 0, let data = buffer.mData else { return nil }
            return (data.assumingMemoryBound(to: Float.self) + (index - first), count, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * count))
        }
        first += count
    }
    return nil
}

/// Copies the tap's stereo pair to the output at the level asked for. Runs on the system's sound
/// thread: no allocation, no locks, no Swift objects.
private func renderTap(_ shared: UnsafeMutablePointer<TapShared>, _ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
    let outs = UnsafeMutableAudioBufferListPointer(output)
    var outChannels = 0
    for buffer in outs {
        outChannels += Int(buffer.mNumberChannels)
        if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
    }
    let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    var inChannels = 0
    for buffer in ins { inChannels += Int(buffer.mNumberChannels) }

    // The tap's channels come last, after the output device's own inputs if it has any.
    guard inChannels > 0, outChannels > 0,
          let inL = channel(ins, max(0, inChannels - 2)), let inR = channel(ins, inChannels - 1),
          let outL = channel(outs, min(Int(shared.pointee.left), outChannels - 1)) else { return }
    let outR = outChannels > 1 ? channel(outs, min(Int(shared.pointee.right), outChannels - 1)) : nil
    let frames = min(min(inL.frames, inR.frames), min(outL.frames, outR?.frames ?? .max))
    guard frames > 0 else { return }

    let from = shared.pointee.current, to = shared.pointee.target
    let step = (to - from) / Float(frames)
    var gain = from
    if let outR {
        for i in 0..<frames {
            gain += step
            outL.data[i * outL.stride] = inL.data[i * inL.stride] * gain
            outR.data[i * outR.stride] = inR.data[i * inR.stride] * gain
        }
    } else {
        for i in 0..<frames {
            gain += step
            outL.data[i * outL.stride] = (inL.data[i * inL.stride] + inR.data[i * inR.stride]) * 0.5 * gain
        }
    }
    shared.pointee.current = to

    if shared.pointee.measure {
        var peakIn: Float = 0, peakOut: Float = 0, heard = 0
        for i in 0..<frames {
            let a = abs(inL.data[i * inL.stride])
            if a > 0 { heard += 1 }
            peakIn = max(peakIn, a)
            peakOut = max(peakOut, abs(outL.data[i * outL.stride]))
        }
        if heard > 0, shared.pointee.firstHeard == 0 { shared.pointee.firstHeard = mach_absolute_time() }
        shared.pointee.calls += 1
        shared.pointee.frames += Int64(frames)
        shared.pointee.heardFrames += Int64(heard)
        shared.pointee.peakIn = max(shared.pointee.peakIn, peakIn)
        shared.pointee.peakOut = max(shared.pointee.peakOut, peakOut)
    }
}
