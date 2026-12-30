import XCTest
@testable import InkfallCore

final class LongAudioTests: XCTestCase {

    /// 一直在响的录音，只在 `quiet`（秒）那几段安静。
    private func recording(seconds: Double, rate: Int = 1000, channels: Int = 1,
                           quiet: [Range<Double>] = []) -> RecordedAudio {
        var pcm = Data()
        for frame in 0..<Int(seconds * Double(rate)) {
            let time = Double(frame) / Double(rate)
            let loud = !quiet.contains { $0.contains(time) }
            // 带上序号，接回去时才看得出有没有丢、有没有重。
            let value = loud ? Int16(8000 + frame % 1000) * (frame % 2 == 0 ? 1 : -1) : 0
            for _ in 0..<channels {
                withUnsafeBytes(of: value.littleEndian) { pcm.append(contentsOf: $0) }
            }
        }
        return RecordedAudio(filename: "take.wav",
                             data: WAV.encode(pcm: pcm, sampleRate: UInt32(rate), channels: UInt16(channels)),
                             durationMs: UInt64(seconds * 1000))
    }

    private func pcm(_ audio: RecordedAudio) throws -> Data {
        audio.data.subdata(in: try XCTUnwrap(WAV.parse(audio.data)).dataRange)
    }

    func testARecordingWithinTheLimitIsUntouched() {
        let audio = recording(seconds: 10)
        XCTAssertEqual(LongAudio.pieces(audio, limit: audio.data.count), [audio])
    }

    func testPiecesFitTheLimitAndLoseNothing() throws {
        for channels in [1, 2] {
            let audio = recording(seconds: 1000, channels: channels)
            let limit = 400_000
            let pieces = LongAudio.pieces(audio, limit: limit)
            XCTAssertGreaterThan(pieces.count, 1)
            for piece in pieces {
                XCTAssertLessThanOrEqual(piece.data.count, limit)
                XCTAssertGreaterThan(piece.durationMs, 30_000)
                XCTAssertEqual(WAV.parse(piece.data)?.channels, UInt16(channels))
            }
            XCTAssertEqual(try pieces.map(pcm).reduce(Data(), +), try pcm(audio))
        }
    }

    func testCutsFallInAPause() throws {
        // 600 s 分三段，理想切点 200 s、400 s；停顿在旁边几秒。
        let audio = recording(seconds: 600, quiet: [207..<208, 391..<392])
        let pieces = LongAudio.pieces(audio, limit: 600_000)
        XCTAssertEqual(pieces.count, 3)
        let first = Double(pieces[0].durationMs) / 1000
        let second = first + Double(pieces[1].durationMs) / 1000
        XCTAssertTrue((207..<208).contains(first), "\(first)")
        XCTAssertTrue((391..<392).contains(second), "\(second)")
    }

    /// 2026-12-29 丢掉的那一段：5 分 16 秒，48 kHz 单声道。
    func testTheTakeThatWasLostNowFits() {
        let audio = RecordedAudio(data: WAV.encode(pcm: Data(count: 30_295_808), sampleRate: 48_000, channels: 1),
                                  durationMs: 315_581)
        XCTAssertTrue(LongAudio.needsSplitting(audio))
        let route = TranscriptionAPI.Route(provider: .cohere, model: "cohere-transcribe-2.0", key: "k")
        let pieces = LongAudio.pieces(audio)
        XCTAssertEqual(pieces.count, 2)
        for piece in pieces {
            XCTAssertNoThrow(try TranscriptionAPI.prepare(route: route, audio: piece, language: nil))
        }
    }

    func testAnUnknownFormatIsLeftWhole() {
        let audio = RecordedAudio(data: Data(count: 2000), durationMs: 0)
        XCTAssertEqual(LongAudio.pieces(audio, limit: 1000), [audio])
    }

    func testJoiningTexts() {
        XCTAssertEqual(LongAudio.join(["今天先说这个。", " 然后是下一件 ", "", "事"]), "今天先说这个。然后是下一件事")
        XCTAssertEqual(LongAudio.join(["First part.", "Second part."]), "First part. Second part.")
        XCTAssertEqual(LongAudio.join(["打开 Inkfall", "然后说话"]), "打开 Inkfall然后说话")
        XCTAssertEqual(LongAudio.join([]), "")
    }
}
