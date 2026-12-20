import AppKit
import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import Foundation
import os

// MARK: - CoreAudio Device Helpers

struct AudioDeviceInfo: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let hasInput: Bool
    let hasOutput: Bool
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
        guard let name = getDeviceStringProperty(id: id, selector: kAudioObjectPropertyName),
              let uid = getDeviceStringProperty(id: id, selector: kAudioDevicePropertyDeviceUID) else {
            return nil
        }
        let inputChannels = getChannelCount(id: id, scope: kAudioObjectPropertyScopeInput)
        let outputChannels = getChannelCount(id: id, scope: kAudioObjectPropertyScopeOutput)
        return AudioDeviceInfo(
            id: id,
            uid: uid,
            name: name,
            hasInput: inputChannels > 0,
            hasOutput: outputChannels > 0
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

func isOtherProcessUsingDeviceInput(deviceID: AudioDeviceID) -> Bool {
    guard deviceID != 0 else { return false }
    if #available(macOS 14.2, *) {
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return false
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var procIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &dataSize, &procIDs) == noErr else {
            return false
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

            var runningAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isRunning: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(procID, &runningAddr, 0, nil, &runningSize, &isRunning) == noErr,
                  isRunning != 0 else {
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
            guard AudioObjectGetPropertyData(procID, &devAddr, 0, nil, &devSize, &devIDs) == noErr else {
                continue
            }
            if devIDs.contains(deviceID) {
                return true
            }
        }
    }
    return false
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
    private struct Params {
        var isBleeping: Bool = false
        var bleepVolume: Float = 0.35
    }

    let ringBuffer = MonoRingBuffer(capacity: 48000)
    private let params = OSAllocatedUnfairLock(initialState: Params())

    var virtualBleep = BleepGenerator()
    var monitorBleep = BleepGenerator()

    var isBleeping: Bool {
        get { params.withLock { $0.isBleeping } }
        set { params.withLock { $0.isBleeping = newValue } }
    }

    var bleepVolume: Float {
        get { params.withLock { $0.bleepVolume } }
        set { params.withLock { $0.bleepVolume = newValue } }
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
        let vol = sharedState.bleepVolume

        if mode == .virtualMic {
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

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let sharedState = SharedAudioState()
    private lazy var micUnit = MicInputUnit(sharedState: sharedState)
    private lazy var virtualOutputUnit = AudioOutputUnit(sharedState: sharedState, mode: .virtualMic)
    private lazy var monitorOutputUnit = AudioOutputUnit(sharedState: sharedState, mode: .monitor)

    private var isRouting = false
    private var devices: [AudioDeviceInfo] = []
    private var selectedInputID: AudioDeviceID = 0
    private var selectedVirtualID: AudioDeviceID = 0
    private var selectedMonitorID: AudioDeviceID = 0
    private var statusMessage: String = "待機中"
    private var autoStopEnabled: Bool = true
    private var autoStopTimer: Timer?
    private var hasSeenVirtualConsumer: Bool = false
    private var idleTicksSinceConsumerLeft: Int = 0
    private var sleepObserver: NSObjectProtocol?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if UserDefaults.standard.object(forKey: "autoStopEnabled") != nil {
            autoStopEnabled = UserDefaults.standard.bool(forKey: "autoStopEnabled")
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        refreshDevices()
        installGlobalHotkey()
        installSleepObserver()
        updateStatusItem()
        rebuildMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopRouting()
        if let obs = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            sleepObserver = nil
        }
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    private func installSleepObserver() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isRouting, self.autoStopEnabled else { return }
            self.stopRouting(reason: "系統休眠，已自動停止")
        }
    }

    private func startAutoStopMonitor() {
        stopAutoStopMonitor()
        guard autoStopEnabled else { return }
        hasSeenVirtualConsumer = false
        idleTicksSinceConsumerLeft = 0
        autoStopTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isRouting, self.autoStopEnabled else { return }
            if isOtherProcessUsingDeviceInput(deviceID: self.selectedVirtualID) {
                self.hasSeenVirtualConsumer = true
                self.idleTicksSinceConsumerLeft = 0
            } else if self.hasSeenVirtualConsumer {
                self.idleTicksSinceConsumerLeft += 1
                if self.idleTicksSinceConsumerLeft >= 5 {
                    self.stopRouting(reason: "偵測到無通話，已自動停止")
                }
            }
        }
    }

    private func stopAutoStopMonitor() {
        autoStopTimer?.invalidate()
        autoStopTimer = nil
        hasSeenVirtualConsumer = false
        idleTicksSinceConsumerLeft = 0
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

    private func getDeviceTransportType(id: AudioDeviceID) -> UInt32 {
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

    private func refreshDevices() {
        devices = getAllAudioDevices()
        let inputs = devices.filter { $0.hasInput }
        let outputs = devices.filter { $0.hasOutput }
        let defaults = UserDefaults.standard

        if selectedInputID == 0 || !inputs.contains(where: { $0.id == selectedInputID }) {
            if let savedUID = defaults.string(forKey: "selectedInputUID"),
               let match = inputs.first(where: { $0.uid == savedUID }) {
                selectedInputID = match.id
            } else if let builtIn = inputs.first(where: { getDeviceTransportType(id: $0.id) == kAudioDeviceTransportTypeBuiltIn }) {
                selectedInputID = builtIn.id
            } else {
                let defID = getDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice)
                if getDeviceTransportType(id: defID) != kAudioDeviceTransportTypeBluetooth,
                   getDeviceTransportType(id: defID) != kAudioDeviceTransportTypeBluetoothLE {
                    selectedInputID = defID
                } else {
                    selectedInputID = 0
                }
            }
        }
        if selectedVirtualID == 0 || !outputs.contains(where: { $0.id == selectedVirtualID }) {
            if let savedUID = defaults.string(forKey: "selectedVirtualUID"),
               let match = outputs.first(where: { $0.uid == savedUID }) {
                selectedVirtualID = match.id
            } else if let bh = outputs.first(where: { $0.name.localizedCaseInsensitiveContains("BlackHole") }) {
                selectedVirtualID = bh.id
            } else {
                selectedVirtualID = 0
            }
        }
        if selectedMonitorID == 0 || !outputs.contains(where: { $0.id == selectedMonitorID }) {
            if let savedUID = defaults.string(forKey: "selectedMonitorUID"),
               let match = outputs.first(where: { $0.uid == savedUID }) {
                selectedMonitorID = match.id
            } else {
                selectedMonitorID = getDefaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice)
            }
        }
    }

    private func startRouting() {
        guard selectedInputID != 0 else {
            statusMessage = "錯誤：找不到輸入麥克風"
            rebuildMenu()
            return
        }
        guard selectedVirtualID != 0 else {
            statusMessage = "錯誤：請先安裝並選擇 BlackHole 2ch"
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
        let rate = getDeviceNominalSampleRate(id: selectedInputID)

        let inStatus = micUnit.start(deviceID: selectedInputID, sampleRate: rate)
        guard inStatus == noErr else {
            statusMessage = "輸入啟動失敗 (err \(inStatus))"
            rebuildMenu()
            return
        }

        let virtStatus = virtualOutputUnit.start(deviceID: selectedVirtualID, sampleRate: rate)
        guard virtStatus == noErr else {
            micUnit.stop()
            statusMessage = "虛擬輸出啟動失敗 (err \(virtStatus))"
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
            statusMessage = "路由運作中（無監聽）"
        }

        isRouting = true
        startAutoStopMonitor()
        updateStatusItem()
        rebuildMenu()
    }

    private func stopRouting(reason: String = "已停止") {
        stopAutoStopMonitor()
        sharedState.isBleeping = false
        micUnit.stop()
        virtualOutputUnit.stop()
        monitorOutputUnit.stop()
        isRouting = false
        statusMessage = reason
        updateStatusItem()
        rebuildMenu()
    }

    @objc private func toggleAutoStop() {
        autoStopEnabled.toggle()
        UserDefaults.standard.set(autoStopEnabled, forKey: "autoStopEnabled")
        if isRouting {
            if autoStopEnabled {
                startAutoStopMonitor()
            } else {
                stopAutoStopMonitor()
            }
        }
        rebuildMenu()
    }

    @objc private func toggleRouting() {
        if isRouting { stopRouting() } else { startRouting() }
    }

    private func setBleeping(_ active: Bool) {
        if active && !isRouting { return }
        guard sharedState.isBleeping != active else { return }
        sharedState.isBleeping = active
        updateStatusItem()
        rebuildMenu()
    }

    @objc private func toggleBleep() {
        setBleeping(!sharedState.isBleeping)
    }

    @objc private func selectInput(_ sender: NSMenuItem) {
        selectedInputID = AudioDeviceID(sender.tag)
        if let dev = devices.first(where: { $0.id == selectedInputID }) {
            UserDefaults.standard.set(dev.uid, forKey: "selectedInputUID")
        }
        if isRouting { startRouting() } else { rebuildMenu() }
    }

    @objc private func selectVirtual(_ sender: NSMenuItem) {
        selectedVirtualID = AudioDeviceID(sender.tag)
        if let dev = devices.first(where: { $0.id == selectedVirtualID }) {
            UserDefaults.standard.set(dev.uid, forKey: "selectedVirtualUID")
        }
        if isRouting { startRouting() } else { rebuildMenu() }
    }

    @objc private func selectMonitor(_ sender: NSMenuItem) {
        selectedMonitorID = AudioDeviceID(sender.tag)
        if let dev = devices.first(where: { $0.id == selectedMonitorID }) {
            UserDefaults.standard.set(dev.uid, forKey: "selectedMonitorUID")
        }
        if isRouting { startRouting() } else { rebuildMenu() }
    }

    @objc private func setVolume(_ sender: NSMenuItem) {
        sharedState.bleepVolume = Float(sender.tag) / 100.0
        rebuildMenu()
    }

    @objc private func refreshAction() {
        refreshDevices()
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
        let menu = NSMenu()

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

        let autoStopItem = NSMenuItem(title: "自動停止路由（無通話／休眠）", action: #selector(toggleAutoStop), keyEquivalent: "")
        autoStopItem.target = self
        autoStopItem.state = autoStopEnabled ? .on : .off
        menu.addItem(autoStopItem)

        menu.addItem(.separator())

        let inputMenu = NSMenu()
        for dev in devices.filter({ $0.hasInput }) {
            let item = NSMenuItem(title: dev.name, action: #selector(selectInput(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(dev.id)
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
            item.state = (dev.id == selectedMonitorID) ? .on : .off
            monMenu.addItem(item)
        }
        let monParent = NSMenuItem(title: "自己監聽（耳機/喇叭）", action: nil, keyEquivalent: "")
        monParent.submenu = monMenu
        menu.addItem(monParent)

        let volMenu = NSMenu()
        let currentVolPct = Int((sharedState.bleepVolume * 100).rounded())
        for pct in [15, 25, 35, 50, 75, 100] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(setVolume(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            item.state = (pct == currentVolPct) ? .on : .off
            volMenu.addItem(item)
        }
        let volParent = NSMenuItem(title: "逼逼聲音量", action: nil, keyEquivalent: "")
        volParent.submenu = volMenu
        menu.addItem(volParent)

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "重新偵測音訊裝置", action: #selector(refreshAction), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let quitItem = NSMenuItem(title: "結束 BleepMic", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }
}

// MARK: - Entry Point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
