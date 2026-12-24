import Foundation

/// What a stream of terminal bytes says, one act at a time.
protocol TerminalSink: AnyObject {
    func print(_ u: Unicode.Scalar)
    func control(_ c: UInt8)
    func escape(_ intermediate: UInt8, _ final: UInt8)
    func csi(_ c: TerminalCSI)
    func osc(_ text: String)
    func dcs(_ text: String)
}

/// One control sequence: `ESC [ <prefix> <params> <intermediate> <final>`.
struct TerminalCSI {
    var prefix: UInt8 = 0
    /// -1 where nothing was written.
    var params: [Int] = []
    /// Whether the parameter follows a colon: a detail of the one before it.
    var sub: [Bool] = []
    var intermediate: UInt8 = 0
    var final: UInt8 = 0

    /// Parameter `i` as a count or a place: missing and 0 both mean `d`.
    func at(_ i: Int, _ d: Int = 1) -> Int { i < params.count && params[i] > 0 ? params[i] : d }
    /// Parameter `i` as a mode: missing means 0.
    func mode(_ i: Int) -> Int { i < params.count ? max(0, params[i]) : 0 }
}

/// Bytes to acts, after the state machine every terminal shares (vt100.net's). It keeps
/// its place between feeds, so a sequence or a character split over two reads is one.
struct TerminalParser {
    private enum State { case ground, escape, escapeIntermediate, csi, csiIgnore, osc, dcs, ignored }
    private var state = State.ground
    private var seq = TerminalCSI()
    private var intermediate: UInt8 = 0
    private var string: [UInt8] = []
    /// ESC inside a string: the next byte says whether it ended.
    private var stringEscape = false
    private var need = 0
    private var code: UInt32 = 0
    private var least: UInt32 = 0

    static let maxParams = 32, maxString = 8_192

    mutating func feed<S: TerminalSink>(_ bytes: UnsafeBufferPointer<UInt8>, _ sink: S) {
        for b in bytes { byte(b, sink) }
    }

    private mutating func byte<S: TerminalSink>(_ b: UInt8, _ sink: S) {
        switch state {
        case .osc, .dcs, .ignored: inString(b, sink); return
        default: break
        }
        if state == .ground {
            if b >= 0x20, b < 0x7F, need == 0 { sink.print(Unicode.Scalar(b)); return }
            if b >= 0x80 { utf8(b, sink); return }
            if need > 0 { need = 0; sink.print("\u{FFFD}") }
        }
        // The controls work in the middle of a sequence too.
        switch b {
        case 0x1B: state = .escape; intermediate = 0; return
        case 0x18, 0x1A: state = .ground; return
        case 0..<0x20: sink.control(b); return
        case 0x7F: return
        default: break
        }
        switch state {
        case .escape:
            switch b {
            case 0x5B: state = .csi; seq = TerminalCSI()
            case 0x5D: start(.osc)
            case 0x50: start(.dcs)
            case 0x58, 0x5E, 0x5F: start(.ignored)
            case 0x20...0x2F: intermediate = b; state = .escapeIntermediate
            default: state = .ground; if b < 0x7F { sink.escape(0, b) }
            }
        case .escapeIntermediate:
            if (0x20...0x2F).contains(b) { return }
            state = .ground
            if b < 0x7F { sink.escape(intermediate, b) }
        case .csi: inCSI(b, sink)
        case .csiIgnore: if (0x40...0x7E).contains(b) { state = .ground }
        default: break
        }
    }

    private mutating func inCSI<S: TerminalSink>(_ b: UInt8, _ sink: S) {
        switch b {
        case 0x30...0x39:
            guard seq.intermediate == 0 else { state = .csiIgnore; return }
            if seq.params.isEmpty { seq.params = [-1]; seq.sub = [false] }
            let i = seq.params.count - 1
            seq.params[i] = min(65_535, max(0, seq.params[i]) * 10 + Int(b - 0x30))
        case 0x3A, 0x3B:
            guard seq.params.count < Self.maxParams else { state = .csiIgnore; return }
            if seq.params.isEmpty { seq.params = [-1]; seq.sub = [false] }
            seq.params.append(-1)
            seq.sub.append(b == 0x3A)
        case 0x3C...0x3F:
            guard seq.params.isEmpty, seq.prefix == 0 else { state = .csiIgnore; return }
            seq.prefix = b
        case 0x20...0x2F: seq.intermediate = b
        case 0x40...0x7E:
            state = .ground
            seq.final = b
            sink.csi(seq)
        default: state = .csiIgnore
        }
    }

    private mutating func start(_ s: State) { state = s; string.removeAll(keepingCapacity: true); stringEscape = false }

    private mutating func inString<S: TerminalSink>(_ b: UInt8, _ sink: S) {
        if stringEscape {
            stringEscape = false
            finish(sink)
            // Anything but the backslash that closes it is a new sequence.
            if b != 0x5C { state = .escape; intermediate = 0; byte(b, sink) }
            return
        }
        switch b {
        case 0x1B: stringEscape = true
        case 0x07 where state == .osc: finish(sink)
        case 0x18, 0x1A: state = .ground
        default: if string.count < Self.maxString { string.append(b) }
        }
    }

    private mutating func finish<S: TerminalSink>(_ sink: S) {
        let was = state
        state = .ground
        guard was != .ignored else { return }
        let text = String(decoding: string, as: UTF8.self)
        if was == .osc { sink.osc(text) } else { sink.dcs(text) }
    }

    private mutating func utf8<S: TerminalSink>(_ b: UInt8, _ sink: S) {
        if need > 0 {
            if b & 0xC0 == 0x80 {
                code = code << 6 | UInt32(b & 0x3F)
                need -= 1
                guard need == 0 else { return }
                // An overlong spelling, or half a surrogate, is not that character.
                sink.print(code >= least ? Unicode.Scalar(code) ?? "\u{FFFD}" : "\u{FFFD}")
                return
            }
            need = 0
            sink.print("\u{FFFD}")
        }
        switch b {
        case 0xC2...0xDF: need = 1; code = UInt32(b & 0x1F); least = 0x80
        case 0xE0...0xEF: need = 2; code = UInt32(b & 0x0F); least = 0x800
        case 0xF0...0xF4: need = 3; code = UInt32(b & 0x07); least = 0x1_0000
        default: sink.print("\u{FFFD}")
        }
    }
}
