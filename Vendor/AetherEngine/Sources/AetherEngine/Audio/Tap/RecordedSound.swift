import AVFAudio
import AetherLibavcodec
import AetherLibavformat
import AetherLibavutil
import Foundation

/// The sound of a Matroska stream another player is still writing, in the audio tap's format.
public enum RecordedSound {
    /// Blocks until the stream ends or `onSound` returns false. The times are the stream's own.
    public static func read(_ reader: IOReader, onSound: (AudioTapBuffer) -> Bool) throws {
        let demuxer = Demuxer()
        defer { demuxer.close() }
        try demuxer.open(reader: reader, formatHint: "matroska", profile: .stillExtraction, isLive: true)
        let index = demuxer.audioStreamIndex
        guard let stream = demuxer.stream(at: index) else { return }
        let decoder = AudioTapDecoder()
        try decoder.open(stream: stream)
        defer { decoder.close() }
        var isFirst = true
        while let packet = try demuxer.readPacket() {
            var held: UnsafeMutablePointer<AVPacket>? = packet
            defer { trackedPacketFree(&held) }
            guard packet.pointee.stream_index == index else { continue }
            for chunk in decoder.decode(packet: packet) {
                let sound = AudioTapBuffer(
                    buffer: chunk.buffer, sourceTime: chunk.ptsSeconds, discontinuity: isFirst, channels: chunk.channels)
                guard onSound(sound) else { return }
                isFirst = false
            }
        }
    }
}
