import Accelerate
import CoreAudio
import Synchronization

/// Taps the system's audio output and reduces it to one level (0...1) per waveform bar.
/// Nothing is stored; macOS asks for the "System Audio Recording" permission on first use.
nonisolated final class AudioAnalyzer: @unchecked Sendable {
    static let bandCount = 5

    private static let fftSize = 1024
    /// Band limits in Hz, one more than there are bands.
    private static let bandEdges: [Float] = [40, 150, 400, 1_000, 3_000, 10_000]

    private let published = Mutex([Float](repeating: 0, count: bandCount))

    // Everything below is only touched on `queue`.
    private let queue = DispatchQueue(label: "SimpleNotch.AudioAnalyzer", qos: .userInitiated)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var isRunning = false
    private var sampleRate: Float = 48_000
    private var samples: [Float] = []
    private var levels = [Float](repeating: 0, count: bandCount)
    private var peaks = [Float](repeating: 0, count: bandCount)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false)
    private let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)!

    var currentLevels: [Float] {
        published.withLock { $0 }
    }

    func start() {
        queue.async { [self] in
            guard !isRunning else { return }
            isRunning = true
            if !startTap() { stopTap() }
        }
    }

    func stop() {
        queue.async { [self] in
            guard isRunning else { return }
            isRunning = false
            stopTap()
        }
    }

    // MARK: - Tap

    private func startTap() -> Bool {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "SimpleNotch"
        description.isPrivate = true
        guard check(AudioHardwareCreateProcessTap(description, &tapID), "create tap") else { return false }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format), "read tap format") else { return false }
        if format.mSampleRate > 0 { sampleRate = Float(format.mSampleRate) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SimpleNotch",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        guard check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID), "create device") else { return false }

        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { @Sendable [weak self] _, input, _, _, _ in
            self?.process(input)
        }
        guard check(status, "create IO proc") else { return false }
        return check(AudioDeviceStart(deviceID, procID), "start device")
    }

    private func stopTap() {
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        samples.removeAll()
        levels = [Float](repeating: 0, count: Self.bandCount)
        published.withLock { $0 = levels }
    }

    private func check(_ status: OSStatus, _ step: String) -> Bool {
        if status != noErr { NSLog("Audio analysis failed (\(step)): \(status)") }
        return status == noErr
    }

    // MARK: - Analysis

    private func process(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard isRunning, let buffer = buffers.first, let data = buffer.mData, buffer.mNumberChannels > 0 else { return }
        let channels = Int(buffer.mNumberChannels)
        let values = data.assumingMemoryBound(to: Float.self)
        let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels { sum += values[frame * channels + channel] }
            samples.append(sum / Float(channels))
        }
        while samples.count >= Self.fftSize {
            analyze(Array(samples.prefix(Self.fftSize)))
            samples.removeFirst(Self.fftSize)
        }
    }

    func analyze(_ block: [Float]) {
        let half = Self.fftSize / 2
        let windowed = vDSP.multiply(block, window)
        var real = [Float](repeating: 0, count: half)
        var imaginary = [Float](repeating: 0, count: half)
        var power = [Float](repeating: 0, count: half)

        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }

        let hertzPerBin = sampleRate / Float(Self.fftSize)
        for band in 0..<Self.bandCount {
            let lower = max(1, Int(Self.bandEdges[band] / hertzPerBin))
            let upper = min(half, max(lower + 1, Int(Self.bandEdges[band + 1] / hertzPerBin)))
            let amplitude = sqrt(vDSP.mean(power[lower..<upper])) / Float(Self.fftSize)

            // Relative to the band's recent peak, so quiet music and treble move as well.
            peaks[band] = max(amplitude, peaks[band] * 0.997, 0.0002)
            levels[band] = max(amplitude / peaks[band], levels[band] * 0.8)
        }
        published.withLock { $0 = levels }
    }
}
