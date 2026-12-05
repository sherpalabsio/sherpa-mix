import AVFoundation
import MediaToolbox

/// Makes quiet files louder than the phone's own maximum.
/// Loud peaks are rounded off instead of crackling.
final class Booster {
    static let levels: [Float] = [1, 2, 4, 8]

    /// Read by the sound thread while playing, so a change is heard at once.
    var gain: Float = 1

    /// Hooks the booster into a file's sound.
    func mix(for asset: AVAsset) async -> AVAudioMix? {
        guard let audio = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: nil, prepare: nil, unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr
                else { return }
                let gain = Unmanaged<Booster>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().gain
                guard gain > 1 else { return }
                for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    for i in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size {
                        data[i] = tanhf(data[i] * gain)
                    }
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                         kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr
        else { return nil }
        let params = AVMutableAudioMixInputParameters(track: audio)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}
