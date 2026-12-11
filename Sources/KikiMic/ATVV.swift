import CoreBluetooth
import Foundation
import os

/// 诊断日志：log show --predicate 'subsystem == "com.lkyxuan.kiki.mic"' --info
let kmLog = Logger(subsystem: "com.lkyxuan.kiki.mic", category: "main")

/// Android TV Voice over BLE（ATVV）协议常量。
/// 协议本身是谷歌公开的遥控器语音规范，小米蓝牙遥控器 2 / 2 Pro 和 Chromecast 遥控器都用它。
enum ATVV {
    static let service = CBUUID(string: "AB5E0001-5A21-4F05-BC7D-AF01F617B664")
    /// 主机 → 遥控器（写）
    static let transmit = CBUUID(string: "AB5E0002-5A21-4F05-BC7D-AF01F617B664")
    /// 遥控器 → 主机：音频帧（通知）
    static let audio = CBUUID(string: "AB5E0003-5A21-4F05-BC7D-AF01F617B664")
    /// 遥控器 → 主机：控制消息（通知）
    static let control = CBUUID(string: "AB5E0004-5A21-4F05-BC7D-AF01F617B664")

    static let batteryService = CBUUID(string: "180F")
    static let batteryLevel = CBUUID(string: "2A19")

    /// GET_CAPS：声明主机支持 v1.0、8k/16k ADPCM、按住和点按两种交互。
    static let getCaps = Data([0x0A, 0x01, 0x00, 0x00, 0x03, 0x03])

    static func micOpen(version: UInt16, captureMode: Bool = false) -> Data {
        version >= 0x0100 ? Data([0x0C, captureMode ? 0x01 : 0x00]) : Data([0x0C, 0x00, 0x02])
    }

    static func micClose(version: UInt16, streamID: UInt8) -> Data {
        version >= 0x0100 ? Data([0x0D, streamID]) : Data([0x0D])
    }

    // 遥控器发来的控制消息
    static let opAudioStop: UInt8 = 0x00
    static let opAudioStart: UInt8 = 0x04
    static let opStartSearch: UInt8 = 0x08 // 按下语音键，请求主机开麦
    static let opAudioSync: UInt8 = 0x0A
    static let opCapsResponse: UInt8 = 0x0B

    /// 帧长为 134 字节时，每帧自带 6 字节头（序号、预测值、步长索引）。
    static let inBandFrameSize = 134
    static let inBandHeaderSize = 6
}

struct ATVVCaps: Equatable {
    var version: UInt16
    var codecs: UInt8
    var frameSize: Int
    var sampleRate: Double

    var inBandHeader: Bool { frameSize == ATVV.inBandFrameSize }

    static let fallback = ATVVCaps(version: 0x0004, codecs: 0x02, frameSize: ATVV.inBandFrameSize, sampleRate: 16_000)

    static func parse(_ data: Data) -> ATVVCaps? {
        let b = [UInt8](data)
        guard b.count >= 7, b[0] == ATVV.opCapsResponse else { return nil }
        let version = UInt16(b[1]) << 8 | UInt16(b[2])
        var codecs: UInt8
        if version >= 0x0100 {
            codecs = b[3]
            // 部分固件把 codecs 放在第 4 字节
            if codecs == 0, b.count >= 9, b[4] & 0x03 != 0 { codecs = b[4] }
        } else {
            codecs = b[4]
        }
        var frameSize = Int(b[5]) << 8 | Int(b[6])
        if frameSize == 0 { frameSize = 120 }
        let rate: Double = codecs & 0x02 != 0 ? 16_000 : 8_000
        return ATVVCaps(version: version, codecs: codecs, frameSize: frameSize, sampleRate: rate)
    }
}

/// IMA-ADPCM 解码，遥控器发的是高半字节在前。
struct IMAADPCMDecoder {
    private static let steps: [Int32] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130,
        143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449,
        494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411,
        1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026,
        4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442,
        11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623,
        27086, 29794, 32767,
    ]
    private static let indexDelta: [Int] = [-1, -1, -1, -1, 2, 4, 6, 8]

    var predictor: Int32 = 0
    var index: Int = 0

    mutating func reset(predictor: Int32 = 0, index: Int = 0) {
        self.predictor = max(-32768, min(32767, predictor))
        self.index = max(0, min(88, index))
    }

    mutating func decode<S: Sequence>(_ bytes: S, into out: inout [Float]) where S.Element == UInt8 {
        for byte in bytes {
            out.append(nibble(Int(byte >> 4)))
            out.append(nibble(Int(byte & 0x0F)))
        }
    }

    private mutating func nibble(_ n: Int) -> Float {
        let step = Self.steps[index]
        var diff = step >> 3
        if n & 4 != 0 { diff += step }
        if n & 2 != 0 { diff += step >> 1 }
        if n & 1 != 0 { diff += step >> 2 }
        predictor += (n & 8 != 0) ? -diff : diff
        predictor = max(-32768, min(32767, predictor))
        index = max(0, min(88, index + Self.indexDelta[n & 7]))
        return Float(predictor) / 32768
    }
}

/// 把蓝牙通知拼成完整音频帧再解码。
struct ATVVFrameAssembler {
    var caps: ATVVCaps = .fallback
    private var pending: [UInt8] = []
    private var decoder = IMAADPCMDecoder()
    private var pendingSync: (Int32, Int)?
    private var lastSeq: Int?
    /// 按帧序号算出的丢帧数（只有带帧头的格式能算）
    private(set) var lostFrames = 0

    mutating func reset() {
        pending.removeAll(keepingCapacity: true)
        decoder.reset()
        pendingSync = nil
        lastSeq = nil
        lostFrames = 0
    }

    mutating func sync(predictor: Int32, index: Int) {
        pending.removeAll(keepingCapacity: true)
        pendingSync = (predictor, index)
    }

    /// 返回解码出的 PCM（-1...1）。
    mutating func push(_ data: Data) -> [Float] {
        pending.append(contentsOf: data)
        var out: [Float] = []
        let size = caps.frameSize
        guard size > 0 else { return out }
        while pending.count >= size {
            let frame = pending[0..<size]
            if caps.inBandHeader {
                let base = frame.startIndex
                let seq = Int(frame[base]) << 8 | Int(frame[base + 1])
                if let last = lastSeq {
                    let gap = (seq - last - 1 + 65536) % 65536
                    if gap > 0, gap < 1000 { lostFrames += gap }
                }
                lastSeq = seq
                let pred = Int32(Int16(bitPattern: UInt16(frame[base + 3]) << 8 | UInt16(frame[base + 4])))
                decoder.reset(predictor: pred, index: Int(frame[base + 5]))
                decoder.decode(frame.dropFirst(ATVV.inBandHeaderSize), into: &out)
            } else {
                if let (p, i) = pendingSync {
                    decoder.reset(predictor: p, index: i)
                    pendingSync = nil
                }
                decoder.decode(frame, into: &out)
            }
            pending.removeFirst(size)
        }
        return out
    }
}
