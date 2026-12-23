import AppKit
import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import Foundation
import IOKit
import os

// MARK: - Lightweight File Logger

final class AppLogger {
    static let shared = AppLogger()

    let logURL: URL
    private let queue = DispatchQueue(label: "com.dustlee.BleepMic.logger", qos: .utility)
    private let formatter: ISO8601DateFormatter
    private let maxBytes: UInt64 = 2 * 1024 * 1024

    private init() {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/BleepMic", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        self.logURL = logsDir.appendingPathComponent("bleepmic.log")
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        fmt.timeZone = .current
        self.formatter = fmt
    }

    func log(_ message: String) {
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] \(message)\n"
        queue.async { [logURL, maxBytes] in
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: logURL.path),
               let size = attrs[.size] as? UInt64,
               size > maxBytes {
                let backupURL = logURL.deletingLastPathComponent().appendingPathComponent("bleepmic.prev.log")
                try? fm.removeItem(at: backupURL)
                try? fm.moveItem(at: logURL, to: backupURL)
            }
            guard let data = line.data(using: .utf8) else { return }
            if fm.fileExists(atPath: logURL.path) {
                if let handle = try? FileHandle(forWritingTo: logURL) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                    try? handle.close()
                }
            } else {
                try? data.write(to: logURL, options: .atomic)
            }
        }
    }
}

// MARK: - Power / Clamshell Helper

func isClamshellClosed() -> Bool {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard service != 0 else { return false }
    defer { IOObjectRelease(service) }
    guard let prop = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
        return false
    }
    return (prop as? Bool) ?? false
}

// MARK: - CoreAudio Device Helpers

struct AudioDeviceInfo: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let hasInput: Bool
    let hasOutput: Bool
    let transportType: UInt32

    var transportCode: String {
        let v = transportType
        let bytes: [UInt8] = [
            UInt8((v >> 24) & 0xff),
            UInt8((v >> 16) & 0xff),
            UInt8((v >> 8) & 0xff),
            UInt8(v & 0xff)
        ]
        if bytes.allSatisfy({ $0 >= 32 && $0 <= 126 }),
           let s = String(bytes: bytes, encoding: .ascii) {
            return s.trimmingCharacters(in: .whitespaces)
        }
        return String(format: "0x%08x", v)
    }
}

func isDeviceAlive(id: AudioDeviceID) -> Bool {
    guard id != 0 else { return false }
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsAlive,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var alive: UInt32 = 0
    var dataSize = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &alive)
    return status == noErr && alive != 0
}

func getDeviceTransportType(id: AudioDeviceID) -> UInt32 {
    guard id != 0 else { return 0 }
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyTransportType,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var transport: UInt32 = 0
    var dataSize = UInt32(MemoryLayout<UInt32>.size)
    AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &transport)
    return transport
}

func getAllAudioDevices() -> [AudioDeviceInfo] {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var dataSize: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr else {
        return []
    }
    let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
    var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
        return []
    }

    return deviceIDs.compactMap { id in
        guard isDeviceAlive(id: id),
              let name = getDeviceStringProperty(id: id, selector: kAudioObjectPropertyName),
              let uid = getDeviceStringProperty(id: id, selector: kAudioDevicePropertyDeviceUID) else {
            return nil
        }
        let inputChannels = getChannelCount(id: id, scope: kAudioObjectPropertyScopeInput)
        let outputChannels = getChannelCount(id: id, scope: kAudioObjectPropertyScopeOutput)
        let transport = getDeviceTransportType(id: id)
        return AudioDeviceInfo(
            id: id,
            uid: uid,
            name: name,
            hasInput: inputChannels > 0,
            hasOutput: outputChannels > 0,
            transportType: transport
        )
    }
}

func getDeviceStringProperty(id: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var cfString: Unmanaged<CFString>?
    var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &cfString)
    guard status == noErr, let cf = cfString else { return nil }
    return cf.takeRetainedValue() as String
}

func getChannelCount(id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreamConfiguration,
        mScope: scope,
        mElement: kAudioObjectPropertyElementMain
    )
    var dataSize: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &dataSize) == noErr, dataSize > 0 else {
        return 0
    }
    let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { rawPtr.deallocate() }
    let bufferListPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, bufferListPtr) == noErr else {
        return 0
    }
    let buffers = UnsafeMutableAudioBufferListPointer(bufferListPtr)
    return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
}

func getDefaultDevice(selector: AudioObjectPropertySelector) -> AudioDeviceID {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var deviceID = AudioDeviceID(0)
    var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceID)
    return deviceID
}

func getDeviceNominalSampleRate(id: AudioDeviceID) -> Double {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var rate: Double = 48000.0
    var dataSize = UInt32(MemoryLayout<Double>.size)
    if AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &rate) == noErr, rate > 0 {
        return rate
    }
    return 48000.0
}

func describeOtherAudioProcesses(usingDevice deviceID: AudioDeviceID) -> [String] {
    guard deviceID != 0 else { return [] }
    var matches: [String] = []
    if #available(macOS 14.2, *) {
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var procIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &dataSize, &procIDs) == noErr else {
            return []
        }

        let myPID = getpid()
        for procID in procIDs {
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(procID, &pidAddr, 0, nil, &pidSize, &pid) == noErr,
                  pid != myPID else {
                continue
            }

            var devAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var devSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(procID, &devAddr, 0, nil, &devSize) == noErr,
                  devSize > 0 else {
                continue
            }
            let devCount = Int(devSize) / MemoryLayout<AudioObjectID>.size
            var devIDs = [AudioObjectID](repeating: 0, count: devCount)
            guard AudioObjectGetPropertyData(procID, &devAddr, 0, nil, &devSize, &devIDs) == noErr,
                  devIDs.contains(deviceID) else {
                continue
            }

            var runningIn: UInt32 = 0
            var runningInAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var rSize = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(procID, &runningInAddr, 0, nil, &rSize, &runningIn)

            var runningOut: UInt32 = 0
            var runningOutAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            rSize = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(procID, &runningOutAddr, 0, nil, &rSize, &runningOut)

            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid:\(pid)"
            matches.append("\(name)(pid=\(pid),in=\(runningIn),out=\(runningOut),devs=\(devIDs))")
        }
    }
    return matches
}

// MARK: - Thread-Safe Audio Ring Buffer (Mono Float32)

final class MonoRingBuffer {
    private struct State {
        var buffer: [Float]
        let capacity: Int
        var readIndex: Int = 0
        var writeIndex: Int = 0
        var available: Int = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    init(capacity: Int = 48000) {
        self.state = OSAllocatedUnfairLock(initialState: State(
            buffer: [Float](repeating: 0, count: capacity),
            capacity: capacity
        ))
    }

    func write(_ samples: UnsafePointer<Float>, count: Int) {
        state.withLock { s in
            for i in 0..<count {
                s.buffer[s.writeIndex] = samples[i]
                s.writeIndex += 1
                if s.writeIndex == s.capacity { s.writeIndex = 0 }
                if s.available < s.capacity {
                    s.available += 1
                } else {
                    s.readIndex += 1
                    if s.readIndex == s.capacity { s.readIndex = 0 }
                }
            }
        }
    }

    func read(into dest: UnsafeMutablePointer<Float>, count: Int) {
        state.withLock { s in
            let toRead = min(count, s.available)
            for i in 0..<toRead {
                dest[i] = s.buffer[s.readIndex]
                s.readIndex += 1
                if s.readIndex == s.capacity { s.readIndex = 0 }
            }
            s.available -= toRead
            if toRead < count {
                for i in toRead..<count {
                    dest[i] = 0
                }
            }
        }
    }

    func clear() {
        state.withLock { s in
            s.readIndex = 0
            s.writeIndex = 0
            s.available = 0
        }
    }
}

// MARK: - Bleep Oscillator (Soft-Clipped Sine w/ Slight Square Character)

struct BleepGenerator {
    var phase: Double = 0.0
    var sampleRate: Double = 48000.0
    var frequency: Double = 1000.0
    var envelope: Float = 0.0

    mutating func nextSample(active: Bool, volume: Float) -> Float {
        let rampStep = Float(1.0 / max(1.0, sampleRate * 0.005))
        let target: Float = active ? 1.0 : 0.0
        if envelope < target {
            envelope = min(target, envelope + rampStep)
        } else if envelope > target {
            envelope = max(target, envelope - rampStep)
        }
        guard envelope > 0.0001 else { return 0.0 }

        phase += (2.0 * Double.pi * frequency) / sampleRate
        if phase >= 2.0 * Double.pi { phase -= 2.0 * Double.pi }

        let s = sin(phase)
        let clipped = tanh(3.2 * s) / tanh(3.2)
        let wave = Float(0.55 * s + 0.45 * clipped)
        return wave * envelope * volume
    }
}

// MARK: - Shared Audio State

final class SharedAudioState {
    static let maxBleepVolume: Float = 0.50
    static let defaultBleepVolume: Float = 0.20

    private struct Params {
        var isBleeping: Bool = false
        var virtualBleepVolume: Float = SharedAudioState.defaultBleepVolume
        var monitorBleepVolume: Float = SharedAudioState.defaultBleepVolume
    }

    let ringBuffer = MonoRingBuffer(capacity: 48000)
    private let params = OSAllocatedUnfairLock(initialState: Params())

    var virtualBleep = BleepGenerator()
    var monitorBleep = BleepGenerator()

    var isBleeping: Bool {
        get { params.withLock { $0.isBleeping } }
        set { params.withLock { $0.isBleeping = newValue } }
    }

    var virtualBleepVolume: Float {
        get { params.withLock { $0.virtualBleepVolume } }
        set {
            let clamped = min(max(newValue, 0.0), Self.maxBleepVolume)
            params.withLock { $0.virtualBleepVolume = clamped }
        }
    }

    var monitorBleepVolume: Float {
        get { params.withLock { $0.monitorBleepVolume } }
        set {
            let clamped = min(max(newValue, 0.0), Self.maxBleepVolume)
            params.withLock { $0.monitorBleepVolume = clamped }
        }
    }
}

// MARK: - CoreAudio HAL Input Unit (Physical Mic -> Ring Buffer)

final class MicInputUnit {
    private var audioUnit: AudioUnit?
    fileprivate let sharedState: SharedAudioState
    fileprivate var scratchBuffer = [Float](repeating: 0, count: 4096)

    init(sharedState: SharedAudioState) {
        self.sharedState = sharedState
    }

    deinit { stop() }

    func start(deviceID: AudioDeviceID, sampleRate: Double) -> OSStatus {
        stop()

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else { return -1 }
        var unit: AudioUnit?
        var status = AudioComponentInstanceNew(component, &unit)
        guard status == noErr, let au = unit else { return status }

        var enableIO: UInt32 = 1
        status = AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enableIO, UInt32(MemoryLayout<UInt32>.size))
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        var disableIO: UInt32 = 0
        status = AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &disableIO, UInt32(MemoryLayout<UInt32>.size))
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        var dev = deviceID
        status = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        status = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &asbd, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        var callbackStruct = AURenderCallbackStruct(
            inputProc: micInputCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        status = AudioUnitSetProperty(au, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &callbackStruct, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        status = AudioUnitInitialize(au)
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        status = AudioOutputUnitStart(au)
        guard status == noErr else {
            AudioUnitUninitialize(au)
            AudioComponentInstanceDispose(au)
            return status
        }

        audioUnit = au
        return noErr
    }

    func stop() {
        if let au = audioUnit {
            AudioOutputUnitStop(au)
            AudioUnitUninitialize(au)
            AudioComponentInstanceDispose(au)
            audioUnit = nil
        }
    }

    fileprivate func handleInput(ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                                 timeStamp: UnsafePointer<AudioTimeStamp>,
                                 inBusNumber: UInt32,
                                 inNumberFrames: UInt32) -> OSStatus {
        guard let au = audioUnit else { return noErr }
        let frames = Int(inNumberFrames)
        if scratchBuffer.count < frames {
            scratchBuffer = [Float](repeating: 0, count: frames)
        }
        var status: OSStatus = noErr
        scratchBuffer.withUnsafeMutableBufferPointer { bufPtr in
            guard let base = bufPtr.baseAddress else { return }
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                    mData: base
                )
            )
            status = AudioUnitRender(au, ioActionFlags, timeStamp, inBusNumber, inNumberFrames, &abl)
            if status == noErr {
                sharedState.ringBuffer.write(base, count: frames)
            }
        }
        return status
    }
}

private let micInputCallback: AURenderCallback = { inRefCon, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, _ in
    let input = Unmanaged<MicInputUnit>.fromOpaque(inRefCon).takeUnretainedValue()
    return input.handleInput(
        ioActionFlags: ioActionFlags,
        timeStamp: inTimeStamp,
        inBusNumber: inBusNumber,
        inNumberFrames: inNumberFrames
    )
}

// MARK: - CoreAudio HAL Output Unit (Virtual Mic or Monitor Headphones)

final class AudioOutputUnit {
    enum Mode {
        case virtualMic
        case monitor
    }

    private var audioUnit: AudioUnit?
    fileprivate let sharedState: SharedAudioState
    fileprivate let mode: Mode
    fileprivate var scratchBuffer = [Float](repeating: 0, count: 4096)

    init(sharedState: SharedAudioState, mode: Mode) {
        self.sharedState = sharedState
        self.mode = mode
    }

    deinit { stop() }

    func start(deviceID: AudioDeviceID, sampleRate: Double) -> OSStatus {
        stop()

        if mode == .virtualMic {
            sharedState.virtualBleep.sampleRate = sampleRate
            sharedState.virtualBleep.phase = 0
            sharedState.virtualBleep.envelope = 0
        } else {
            sharedState.monitorBleep.sampleRate = sampleRate
            sharedState.monitorBleep.phase = 0
            sharedState.monitorBleep.envelope = 0
        }

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else { return -1 }
        var unit: AudioUnit?
        var status = AudioComponentInstanceNew(component, &unit)
        guard status == noErr, let au = unit else { return status }

        var dev = deviceID
        status = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        status = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &asbd, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        var callbackStruct = AURenderCallbackStruct(
            inputProc: audioOutputCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        status = AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callbackStruct, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        status = AudioUnitInitialize(au)
        guard status == noErr else { AudioComponentInstanceDispose(au); return status }

        status = AudioOutputUnitStart(au)
        guard status == noErr else {
            AudioUnitUninitialize(au)
            AudioComponentInstanceDispose(au)
            return status
        }

        audioUnit = au
        return noErr
    }

    func stop() {
        if let au = audioUnit {
            AudioOutputUnitStop(au)
            AudioUnitUninitialize(au)
            AudioComponentInstanceDispose(au)
            audioUnit = nil
        }
    }

    fileprivate func render(inNumberFrames: UInt32, ioData: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
        guard let ioData = ioData else { return noErr }
        let frames = Int(inNumberFrames)
        let buffers = UnsafeMutableAudioBufferListPointer(ioData)
        guard buffers.count >= 2,
              let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
              let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
            return noErr
        }

        let active = sharedState.isBleeping

        if mode == .virtualMic {
            let vol = sharedState.virtualBleepVolume
            if scratchBuffer.count < frames {
                scratchBuffer = [Float](repeating: 0, count: frames)
            }
            scratchBuffer.withUnsafeMutableBufferPointer { bufPtr in
                guard let micPtr = bufPtr.baseAddress else { return }
                sharedState.ringBuffer.read(into: micPtr, count: frames)

                for i in 0..<frames {
                    let bleepSample = sharedState.virtualBleep.nextSample(active: active, volume: vol)
                    let micWeight = 1.0 - sharedState.virtualBleep.envelope
                    let out = (micPtr[i] * micWeight) + bleepSample
                    left[i] = out
                    right[i] = out
                }
            }
        } else {
            let vol = sharedState.monitorBleepVolume
            for i in 0..<frames {
                let bleepSample = sharedState.monitorBleep.nextSample(active: active, volume: vol)
                left[i] = bleepSample
                right[i] = bleepSample
            }
        }
        return noErr
    }
}

private let audioOutputCallback: AURenderCallback = { inRefCon, _, _, _, inNumberFrames, ioData in
    let output = Unmanaged<AudioOutputUnit>.fromOpaque(inRefCon).takeUnretainedValue()
    return output.render(inNumberFrames: inNumberFrames, ioData: ioData)
}

// MARK: - App Delegate (Menu Bar + Hotkey)

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private let sharedState = SharedAudioState()
    private lazy var micUnit = MicInputUnit(sharedState: sharedState)
    private lazy var virtualOutputUnit = AudioOutputUnit(sharedState: sharedState, mode: .virtualMic)
    private lazy var monitorOutputUnit = AudioOutputUnit(sharedState: sharedState, mode: .monitor)

    private var isRouting = false
    private var devices: [AudioDeviceInfo] = []
    private var selectedInputID: AudioDeviceID = 0
    private var selectedVirtualID: AudioDeviceID = 0
    private var selectedMonitorID: AudioDeviceID = 0
    private var selectedInputUID: String?
    private var selectedVirtualUID: String?
    private var selectedMonitorUID: String?
    private var statusMessage: String = "待機中"
    private var autoStopEnabled: Bool = true
    private var clamshellTimer: Timer?
    private var lastProcSnapshot: String = ""
    private var diagTickCounter: Int = 0
    private var sleepObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var deviceListListenerBlock: AudioObjectPropertyListenerBlock?
    private var pendingDeviceRefreshWorkItem: DispatchWorkItem?

    private var virtualVolumeLabel: NSTextField?
    private var monitorVolumeLabel: NSTextField?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "autoStopEnabled") != nil {
            autoStopEnabled = defaults.bool(forKey: "autoStopEnabled")
        }
        if defaults.object(forKey: "virtualBleepVolume") != nil {
            sharedState.virtualBleepVolume = defaults.float(forKey: "virtualBleepVolume")
        }
        if defaults.object(forKey: "monitorBleepVolume") != nil {
            sharedState.monitorBleepVolume = defaults.float(forKey: "monitorBleepVolume")
        }
        selectedInputUID = defaults.string(forKey: "selectedInputUID")
        selectedVirtualUID = defaults.string(forKey: "selectedVirtualUID")
        selectedMonitorUID = defaults.string(forKey: "selectedMonitorUID")
        AppLogger.shared.log("app_launch autoStop=\(autoStopEnabled) virtVol=\(Int((sharedState.virtualBleepVolume * 100).rounded()))% monVol=\(Int((sharedState.monitorBleepVolume * 100).rounded()))% clamshellClosed=\(isClamshellClosed())")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        refreshDevices(logIfChanged: true)
        installGlobalHotkey()
        installSleepObserver()
        installDeviceListListener()
        updateStatusItem()
        rebuildMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppLogger.shared.log("app_terminate")
        stopRouting(reason: "程式結束")
        pendingDeviceRefreshWorkItem?.cancel()
        pendingDeviceRefreshWorkItem = nil
        uninstallDeviceListListener()
        let nc = NSWorkspace.shared.notificationCenter
        if let obs = sleepObserver {
            nc.removeObserver(obs)
            sleepObserver = nil
        }
        if let obs = screenSleepObserver {
            nc.removeObserver(obs)
            screenSleepObserver = nil
        }
        if let obs = wakeObserver {
            nc.removeObserver(obs)
            wakeObserver = nil
        }
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    private func installSleepObserver() {
        let nc = NSWorkspace.shared.notificationCenter
        sleepObserver = nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            AppLogger.shared.log("event willSleepNotification isRouting=\(self?.isRouting ?? false) autoStop=\(self?.autoStopEnabled ?? false)")
            guard let self = self, self.isRouting, self.autoStopEnabled else { return }
            self.stopRouting(reason: "系統休眠，已自動停止")
        }

        screenSleepObserver = nc.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let closed = isClamshellClosed()
            AppLogger.shared.log("event screensDidSleepNotification clamshellClosed=\(closed) isRouting=\(self?.isRouting ?? false) autoStop=\(self?.autoStopEnabled ?? false)")
            guard let self = self, self.isRouting, self.autoStopEnabled, closed else { return }
            self.stopRouting(reason: "偵測到筆電闔蓋，已自動停止")
        }

        wakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            AppLogger.shared.log("event didWakeNotification")
            self?.scheduleDeviceRefresh(source: "didWake")
        }
    }

    private func installDeviceListListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleDeviceRefresh(source: "coreaudio_devices_changed")
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        if status == noErr {
            deviceListListenerBlock = block
        } else {
            AppLogger.shared.log("device_listener_install_failed err=\(status)")
        }
    }

    private func uninstallDeviceListListener() {
        guard let block = deviceListListenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        deviceListListenerBlock = nil
    }

    private func scheduleDeviceRefresh(source: String) {
        pendingDeviceRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.handleDeviceListChanged(source: source)
        }
        pendingDeviceRefreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func handleDeviceListChanged(source: String) {
        let prevDevices = devices
        let prevInputID = selectedInputID
        let prevVirtualID = selectedVirtualID
        let prevMonitorID = selectedMonitorID
        let prevInputUID = prevDevices.first(where: { $0.id == prevInputID })?.uid
        let prevVirtualUID = prevDevices.first(where: { $0.id == prevVirtualID })?.uid
        let prevMonitorUID = prevDevices.first(where: { $0.id == prevMonitorID })?.uid

        refreshDevices(logIfChanged: true, source: source)

        if isRouting {
            let inputStillSameID = devices.contains(where: { $0.id == prevInputID && $0.hasInput })
            let virtStillSameID = devices.contains(where: { $0.id == prevVirtualID && $0.hasOutput })
            let monStillSameID = prevMonitorID == 0 || devices.contains(where: { $0.id == prevMonitorID && $0.hasOutput })

            if !inputStillSameID || !virtStillSameID {
                let canRebindInput = prevInputUID != nil && devices.contains(where: { $0.uid == prevInputUID && $0.hasInput })
                let canRebindVirt = prevVirtualUID != nil && devices.contains(where: { $0.uid == prevVirtualUID && $0.hasOutput })
                if (inputStillSameID || canRebindInput) && (virtStillSameID || canRebindVirt) {
                    AppLogger.shared.log("routing_rebind source=\(source) in=\(prevInputID)->\(selectedInputID) virt=\(prevVirtualID)->\(selectedVirtualID)")
                    startRouting()
                    return
                } else {
                    stopRouting(reason: "音訊裝置已中斷連線")
                    return
                }
            }

            if !monStillSameID {
                if let uid = prevMonitorUID, let newMon = devices.first(where: { $0.uid == uid && $0.hasOutput }) {
                    selectedMonitorID = newMon.id
                    let rate = getDeviceNominalSampleRate(id: selectedInputID)
                    let monStatus = monitorOutputUnit.start(deviceID: newMon.id, sampleRate: rate)
                    AppLogger.shared.log("monitor_rebind source=\(source) mon=\(prevMonitorID)->\(newMon.id) err=\(monStatus)")
                    statusMessage = (monStatus == noErr) ? "路由運作中" : "監聽啟動失敗 (err \(monStatus))，但虛擬輸出已開啟"
                } else {
                    monitorOutputUnit.stop()
                    AppLogger.shared.log("monitor_disconnected source=\(source) prevMon=\(prevMonitorID)")
                    statusMessage = "路由運作中（監聽裝置已斷線）"
                }
            }
        }

        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshDevices(logIfChanged: true, source: "menuWillOpen")
        populateMenu(menu)
    }

    private func startPowerAndDiagMonitor() {
        stopPowerAndDiagMonitor()
        lastProcSnapshot = ""
        diagTickCounter = 0
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isRouting else { return }
            if self.autoStopEnabled && isClamshellClosed() {
                AppLogger.shared.log("event clamshellClosed_detected_by_timer")
                self.stopRouting(reason: "偵測到筆電闔蓋，已自動停止")
                return
            }
            self.diagTickCounter += 1
            if self.diagTickCounter == 1 || self.diagTickCounter % 5 == 0 {
                let procs = describeOtherAudioProcesses(usingDevice: self.selectedVirtualID)
                let snapshot = procs.isEmpty ? "none" : procs.joined(separator: "; ")
                if snapshot != self.lastProcSnapshot {
                    self.lastProcSnapshot = snapshot
                    AppLogger.shared.log("diag virtualDevice=\(self.selectedVirtualID) procs=[\(snapshot)]")
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        clamshellTimer = timer
    }

    private func stopPowerAndDiagMonitor() {
        clamshellTimer?.invalidate()
        clamshellTimer = nil
        lastProcSnapshot = ""
        diagTickCounter = 0
    }

    private func installGlobalHotkey() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let userData = userData, let event = event else { return noErr }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            let kind = GetEventKind(event)
            if kind == UInt32(kEventHotKeyPressed) {
                DispatchQueue.main.async { delegate.setBleeping(true) }
            } else if kind == UInt32(kEventHotKeyReleased) {
                DispatchQueue.main.async { delegate.setBleeping(false) }
            }
            return noErr
        }, eventTypes.count, &eventTypes, selfPtr, &eventHandlerRef)

        var hotKeyID = EventHotKeyID()
        hotKeyID.signature = 0x424C504D
        hotKeyID.id = 1
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_B),
            UInt32(cmdKey | optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status != noErr {
            statusMessage = "快捷鍵註冊失敗 (err \(status))"
        }
    }

    private func refreshDevices(logIfChanged: Bool = false, source: String = "manual") {
        let prevSignature = devices.map { "\($0.id):\($0.uid):\($0.transportCode):\($0.hasInput ? 1 : 0)\($0.hasOutput ? 1 : 0)" }
        let prevInputUID = devices.first(where: { $0.id == selectedInputID })?.uid ?? selectedInputUID
        let prevVirtualUID = devices.first(where: { $0.id == selectedVirtualID })?.uid ?? selectedVirtualUID
        let prevMonitorUID = devices.first(where: { $0.id == selectedMonitorID })?.uid ?? selectedMonitorUID

        devices = getAllAudioDevices()
        let inputs = devices.filter { $0.hasInput }
        let outputs = devices.filter { $0.hasOutput }
        let defaults = UserDefaults.standard

        if selectedInputID == 0 || !inputs.contains(where: { $0.id == selectedInputID }) {
            let preferredUID = prevInputUID ?? defaults.string(forKey: "selectedInputUID")
            if let uid = preferredUID,
               let match = inputs.first(where: { $0.uid == uid }) {
                selectedInputID = match.id
            } else if let builtIn = inputs.first(where: { $0.transportType == kAudioDeviceTransportTypeBuiltIn }) {
                selectedInputID = builtIn.id
            } else {
                let defID = getDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice)
                let defTransport = getDeviceTransportType(id: defID)
                if defID != 0,
                   inputs.contains(where: { $0.id == defID }),
                   defTransport != kAudioDeviceTransportTypeBluetooth,
                   defTransport != kAudioDeviceTransportTypeBluetoothLE {
                    selectedInputID = defID
                } else {
                    selectedInputID = 0
                }
            }
        }
        if selectedVirtualID == 0 || !outputs.contains(where: { $0.id == selectedVirtualID }) {
            let preferredUID = prevVirtualUID ?? defaults.string(forKey: "selectedVirtualUID")
            if let uid = preferredUID,
               let match = outputs.first(where: { $0.uid == uid }) {
                selectedVirtualID = match.id
            } else if let bh = outputs.first(where: { $0.name.localizedCaseInsensitiveContains("BlackHole") }) {
                selectedVirtualID = bh.id
            } else {
                selectedVirtualID = 0
            }
        }
        if selectedMonitorID == 0 || !outputs.contains(where: { $0.id == selectedMonitorID }) {
            let preferredUID = prevMonitorUID ?? defaults.string(forKey: "selectedMonitorUID")
            if let uid = preferredUID,
               let match = outputs.first(where: { $0.uid == uid }) {
                selectedMonitorID = match.id
            } else {
                let defOut = getDefaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice)
                selectedMonitorID = outputs.contains(where: { $0.id == defOut }) ? defOut : 0
            }
        }

        let newSignature = devices.map { "\($0.id):\($0.uid):\($0.transportCode):\($0.hasInput ? 1 : 0)\($0.hasOutput ? 1 : 0)" }
        if logIfChanged && newSignature != prevSignature {
            let summary = devices.map { "\($0.name)(id=\($0.id),tr=\($0.transportCode),io=\($0.hasInput ? "I" : "")\($0.hasOutput ? "O" : ""))" }.joined(separator: "; ")
            AppLogger.shared.log("devices_updated source=\(source) selIn=\(selectedInputID) selVirt=\(selectedVirtualID) selMon=\(selectedMonitorID) list=[\(summary)]")
        }
    }

    private func startRouting() {
        refreshDevices(logIfChanged: true, source: "startRouting")

        guard selectedInputID != 0 else {
            stopPowerAndDiagMonitor()
            micUnit.stop()
            virtualOutputUnit.stop()
            monitorOutputUnit.stop()
            isRouting = false
            statusMessage = "錯誤：找不到輸入麥克風"
            AppLogger.shared.log("routing_start_failed stage=no_input")
            updateStatusItem()
            rebuildMenu()
            return
        }
        guard selectedVirtualID != 0 else {
            stopPowerAndDiagMonitor()
            micUnit.stop()
            virtualOutputUnit.stop()
            monitorOutputUnit.stop()
            isRouting = false
            statusMessage = "錯誤：請先安裝並選擇 BlackHole 2ch"
            AppLogger.shared.log("routing_start_failed stage=no_virtual")
            updateStatusItem()
            rebuildMenu()
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.startRouting()
                    } else {
                        self?.statusMessage = "錯誤：未授予麥克風權限"
                        self?.rebuildMenu()
                    }
                }
            }
            return
        case .denied, .restricted:
            statusMessage = "錯誤：請到系統設定開啟麥克風權限"
            rebuildMenu()
            return
        case .authorized:
            break
        @unknown default:
            break
        }

        sharedState.ringBuffer.clear()
        var rate = getDeviceNominalSampleRate(id: selectedInputID)

        var inStatus = micUnit.start(deviceID: selectedInputID, sampleRate: rate)
        if inStatus != noErr {
            let prevIn = selectedInputID
            refreshDevices(logIfChanged: true, source: "startRouting_input_retry")
            if selectedInputID != 0 && selectedInputID != prevIn {
                rate = getDeviceNominalSampleRate(id: selectedInputID)
                inStatus = micUnit.start(deviceID: selectedInputID, sampleRate: rate)
            }
        }
        guard inStatus == noErr else {
            stopPowerAndDiagMonitor()
            virtualOutputUnit.stop()
            monitorOutputUnit.stop()
            sharedState.isBleeping = false
            isRouting = false
            let inDev = devices.first(where: { $0.id == selectedInputID })
            statusMessage = "輸入啟動失敗 (err \(inStatus))"
            AppLogger.shared.log("routing_start_failed stage=input in=\(inDev?.name ?? "unknown")(id=\(selectedInputID),tr=\(inDev?.transportCode ?? "?"),alive=\(isDeviceAlive(id: selectedInputID))) rate=\(rate) err=\(inStatus)")
            updateStatusItem()
            rebuildMenu()
            return
        }

        let virtStatus = virtualOutputUnit.start(deviceID: selectedVirtualID, sampleRate: rate)
        guard virtStatus == noErr else {
            stopPowerAndDiagMonitor()
            micUnit.stop()
            monitorOutputUnit.stop()
            sharedState.isBleeping = false
            isRouting = false
            let virtDev = devices.first(where: { $0.id == selectedVirtualID })
            statusMessage = "虛擬輸出啟動失敗 (err \(virtStatus))"
            AppLogger.shared.log("routing_start_failed stage=virtual virt=\(virtDev?.name ?? "unknown")(id=\(selectedVirtualID),alive=\(isDeviceAlive(id: selectedVirtualID))) rate=\(rate) err=\(virtStatus)")
            updateStatusItem()
            rebuildMenu()
            return
        }

        if selectedMonitorID != 0 {
            let monStatus = monitorOutputUnit.start(deviceID: selectedMonitorID, sampleRate: rate)
            if monStatus != noErr {
                statusMessage = "監聽啟動失敗 (err \(monStatus))，但虛擬輸出已開啟"
            } else {
                statusMessage = "路由運作中"
            }
        } else {
            monitorOutputUnit.stop()
            statusMessage = "路由運作中（無監聽）"
        }

        isRouting = true
        let inDev = devices.first(where: { $0.id == selectedInputID })
        let inName = inDev?.name ?? "unknown"
        let inTr = inDev?.transportCode ?? "?"
        let virtName = devices.first(where: { $0.id == selectedVirtualID })?.name ?? "unknown"
        let monName = devices.first(where: { $0.id == selectedMonitorID })?.name ?? "none"
        AppLogger.shared.log("routing_start in=\(inName)(id=\(selectedInputID),tr=\(inTr)) virt=\(virtName)(id=\(selectedVirtualID)) mon=\(monName)(id=\(selectedMonitorID)) rate=\(rate) status=\(statusMessage)")
        startPowerAndDiagMonitor()
        updateStatusItem()
        rebuildMenu()
    }

    private func stopRouting(reason: String = "已停止") {
        stopPowerAndDiagMonitor()
        sharedState.isBleeping = false
        micUnit.stop()
        virtualOutputUnit.stop()
        monitorOutputUnit.stop()
        let wasRouting = isRouting
        isRouting = false
        statusMessage = reason
        if wasRouting {
            AppLogger.shared.log("routing_stop reason=\(reason)")
        }
        updateStatusItem()
        rebuildMenu()
    }

    @objc private func toggleAutoStop() {
        autoStopEnabled.toggle()
        UserDefaults.standard.set(autoStopEnabled, forKey: "autoStopEnabled")
        AppLogger.shared.log("setting autoStop=\(autoStopEnabled)")
        rebuildMenu()
    }

    @objc private func toggleRouting() {
        if isRouting { stopRouting() } else { startRouting() }
    }

    private func setBleeping(_ active: Bool) {
        if active && !isRouting { return }
        guard sharedState.isBleeping != active else { return }
        sharedState.isBleeping = active
        AppLogger.shared.log("bleep active=\(active) virtVol=\(Int((sharedState.virtualBleepVolume * 100).rounded()))% monVol=\(Int((sharedState.monitorBleepVolume * 100).rounded()))%")
        updateStatusItem()
        rebuildMenu()
    }

    @objc private func toggleBleep() {
        setBleeping(!sharedState.isBleeping)
    }

    @objc private func selectInput(_ sender: NSMenuItem) {
        let uid = sender.representedObject as? String
        if let uid = uid {
            selectedInputUID = uid
            UserDefaults.standard.set(uid, forKey: "selectedInputUID")
        }
        selectedInputID = AudioDeviceID(sender.tag)
        if let dev = devices.first(where: { $0.id == selectedInputID && $0.hasInput }) {
            selectedInputUID = dev.uid
            UserDefaults.standard.set(dev.uid, forKey: "selectedInputUID")
            AppLogger.shared.log("select_input \(dev.name)(id=\(dev.id),tr=\(dev.transportCode))")
        } else if let uid = uid {
            refreshDevices(logIfChanged: true, source: "selectInput_resolve")
            if let dev = devices.first(where: { $0.uid == uid && $0.hasInput }) {
                selectedInputID = dev.id
                AppLogger.shared.log("select_input \(dev.name)(id=\(dev.id),tr=\(dev.transportCode))")
            }
        }
        if isRouting { startRouting() } else { rebuildMenu() }
    }

    @objc private func selectVirtual(_ sender: NSMenuItem) {
        let uid = sender.representedObject as? String
        if let uid = uid {
            selectedVirtualUID = uid
            UserDefaults.standard.set(uid, forKey: "selectedVirtualUID")
        }
        selectedVirtualID = AudioDeviceID(sender.tag)
        if let dev = devices.first(where: { $0.id == selectedVirtualID && $0.hasOutput }) {
            selectedVirtualUID = dev.uid
            UserDefaults.standard.set(dev.uid, forKey: "selectedVirtualUID")
            AppLogger.shared.log("select_virtual \(dev.name)(id=\(dev.id))")
        } else if let uid = uid {
            refreshDevices(logIfChanged: true, source: "selectVirtual_resolve")
            if let dev = devices.first(where: { $0.uid == uid && $0.hasOutput }) {
                selectedVirtualID = dev.id
                AppLogger.shared.log("select_virtual \(dev.name)(id=\(dev.id))")
            }
        }
        if isRouting { startRouting() } else { rebuildMenu() }
    }

    @objc private func selectMonitor(_ sender: NSMenuItem) {
        let uid = sender.representedObject as? String
        if let uid = uid {
            selectedMonitorUID = uid
            UserDefaults.standard.set(uid, forKey: "selectedMonitorUID")
        }
        selectedMonitorID = AudioDeviceID(sender.tag)
        if let dev = devices.first(where: { $0.id == selectedMonitorID && $0.hasOutput }) {
            selectedMonitorUID = dev.uid
            UserDefaults.standard.set(dev.uid, forKey: "selectedMonitorUID")
            AppLogger.shared.log("select_monitor \(dev.name)(id=\(dev.id))")
        } else if let uid = uid {
            refreshDevices(logIfChanged: true, source: "selectMonitor_resolve")
            if let dev = devices.first(where: { $0.uid == uid && $0.hasOutput }) {
                selectedMonitorID = dev.id
                AppLogger.shared.log("select_monitor \(dev.name)(id=\(dev.id))")
            }
        }
        if isRouting { startRouting() } else { rebuildMenu() }
    }

    @objc private func virtualVolumeChanged(_ sender: NSSlider) {
        let pct = max(0, min(50, Int(sender.doubleValue.rounded())))
        let vol = Float(pct) / 100.0
        sharedState.virtualBleepVolume = vol
        UserDefaults.standard.set(vol, forKey: "virtualBleepVolume")
        virtualVolumeLabel?.stringValue = "輸出給對方：\(pct)%（上限 50%）"
        if NSApp.currentEvent?.type == .leftMouseUp {
            AppLogger.shared.log("setting virtVol=\(pct)%")
        }
    }

    @objc private func monitorVolumeChanged(_ sender: NSSlider) {
        let pct = max(0, min(50, Int(sender.doubleValue.rounded())))
        let vol = Float(pct) / 100.0
        sharedState.monitorBleepVolume = vol
        UserDefaults.standard.set(vol, forKey: "monitorBleepVolume")
        monitorVolumeLabel?.stringValue = "自己監聽：\(pct)%（上限 50%）"
        if NSApp.currentEvent?.type == .leftMouseUp {
            AppLogger.shared.log("setting monVol=\(pct)%")
        }
    }

    @objc private func openLogFile() {
        let url = AppLogger.shared.logURL
        if !FileManager.default.fileExists(atPath: url.path) {
            AppLogger.shared.log("log_file_created_by_user")
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func refreshAction() {
        refreshDevices(logIfChanged: true, source: "manual_refresh")
        rebuildMenu()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let symbolName: String
        let description: String
        if sharedState.isBleeping {
            symbolName = "microphone.slash.fill"
            description = "BleepMic 消音中"
        } else if isRouting {
            symbolName = "microphone.fill"
            description = "BleepMic 路由中"
        } else {
            symbolName = "microphone.badge.xmark.fill"
            description = "BleepMic 待機中"
        }
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)
        img?.isTemplate = true
        button.image = img
        button.title = ""
        button.toolTip = description
    }

    private func rebuildMenu() {
        populateMenu(statusMenu)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let statusItemMenu = NSMenuItem(title: "狀態：\(statusMessage)", action: nil, keyEquivalent: "")
        statusItemMenu.isEnabled = false
        menu.addItem(statusItemMenu)

        if selectedVirtualID == 0 {
            let warn = NSMenuItem(title: "⚠️ 尚未偵測到 BlackHole 2ch", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }

        menu.addItem(.separator())

        let routingTitle = isRouting ? "停止路由" : "啟動路由"
        let routingItem = NSMenuItem(title: routingTitle, action: #selector(toggleRouting), keyEquivalent: "")
        routingItem.target = self
        menu.addItem(routingItem)

        let bleepTitle = sharedState.isBleeping ? "解除消音 (放開 ⌥⌘B)" : "按住消音 (⌥⌘B)"
        let bleepItem = NSMenuItem(title: bleepTitle, action: #selector(toggleBleep), keyEquivalent: "")
        bleepItem.target = self
        bleepItem.isEnabled = isRouting
        menu.addItem(bleepItem)

        let autoStopItem = NSMenuItem(title: "自動停止路由（休眠／闔蓋）", action: #selector(toggleAutoStop), keyEquivalent: "")
        autoStopItem.target = self
        autoStopItem.state = autoStopEnabled ? .on : .off
        menu.addItem(autoStopItem)

        menu.addItem(.separator())

        let inputMenu = NSMenu()
        for dev in devices.filter({ $0.hasInput }) {
            let item = NSMenuItem(title: dev.name, action: #selector(selectInput(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(dev.id)
            item.representedObject = dev.uid
            item.state = (dev.id == selectedInputID) ? .on : .off
            inputMenu.addItem(item)
        }
        let inputParent = NSMenuItem(title: "實體麥克風", action: nil, keyEquivalent: "")
        inputParent.submenu = inputMenu
        menu.addItem(inputParent)

        let virtMenu = NSMenu()
        for dev in devices.filter({ $0.hasOutput }) {
            let item = NSMenuItem(title: dev.name, action: #selector(selectVirtual(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(dev.id)
            item.representedObject = dev.uid
            item.state = (dev.id == selectedVirtualID) ? .on : .off
            virtMenu.addItem(item)
        }
        let virtParent = NSMenuItem(title: "虛擬輸出（給 Discord）", action: nil, keyEquivalent: "")
        virtParent.submenu = virtMenu
        menu.addItem(virtParent)

        let monMenu = NSMenu()
        for dev in devices.filter({ $0.hasOutput }) {
            let item = NSMenuItem(title: dev.name, action: #selector(selectMonitor(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(dev.id)
            item.representedObject = dev.uid
            item.state = (dev.id == selectedMonitorID) ? .on : .off
            monMenu.addItem(item)
        }
        let monParent = NSMenuItem(title: "自己監聽（耳機/喇叭）", action: nil, keyEquivalent: "")
        monParent.submenu = monMenu
        menu.addItem(monParent)

        let virtPct = Int((sharedState.virtualBleepVolume * 100).rounded())
        let monPct = Int((sharedState.monitorBleepVolume * 100).rounded())
        menu.addItem(makeVolumeSliderItem(
            title: "輸出給對方：\(virtPct)%（上限 50%）",
            value: Double(virtPct),
            action: #selector(virtualVolumeChanged(_:)),
            labelOut: &virtualVolumeLabel
        ))
        menu.addItem(makeVolumeSliderItem(
            title: "自己監聽：\(monPct)%（上限 50%）",
            value: Double(monPct),
            action: #selector(monitorVolumeChanged(_:)),
            labelOut: &monitorVolumeLabel
        ))

        menu.addItem(.separator())

        let openLogItem = NSMenuItem(title: "打開日誌檔…", action: #selector(openLogFile), keyEquivalent: "")
        openLogItem.target = self
        menu.addItem(openLogItem)

        let refreshItem = NSMenuItem(title: "重新偵測音訊裝置", action: #selector(refreshAction), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let quitItem = NSMenuItem(title: "結束 BleepMic", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func makeVolumeSliderItem(title: String, value: Double, action: Selector, labelOut: inout NSTextField?) -> NSMenuItem {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 44))
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.menuFont(ofSize: 12)
        label.textColor = NSColor.labelColor
        label.frame = NSRect(x: 16, y: 22, width: 208, height: 16)
        container.addSubview(label)
        labelOut = label

        let slider = NSSlider(value: value, minValue: 0, maxValue: 50, target: self, action: action)
        slider.frame = NSRect(x: 16, y: 4, width: 208, height: 18)
        slider.isContinuous = true
        container.addSubview(slider)

        let item = NSMenuItem()
        item.view = container
        return item
    }
}

// MARK: - Entry Point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
