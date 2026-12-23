import Foundation

/// The Mac side of the streaming trackpad: one JavaScript process that reads
/// timestamped pointer samples from stdin and replays them on a 120 Hz clock
/// of its own, through a small jitter buffer. Wi-Fi delivers samples unevenly
/// (bunched, with occasional stalls); posting each one on arrival moves the
/// pointer unevenly with them. Here they play at the spacing they were made
/// at, a few milliseconds later.
///
/// Nothing is installed: the program travels inside the exec command each
/// time (base64, decoded in memory into `osascript -e`), and exits when the
/// channel closes. It posts through `PointerScript`'s `TP` functions.
///
/// Measured against simulated jitter on macOS 26, a steady swipe's speed
/// varied 5–8× less than with samples applied as they arrive.
///
/// The phone sends one line per event, its time first, in milliseconds on
/// the phone's own clock:
///
///     m <t> <dx> <dy>       move        s <t> <dx> <dy> <p>   scroll
///     c <t> <b> <n>         click       d <t> / u <t>         button down / up
///     z <t> <amount> <p>    pinch       o <t> <degrees> <p>   rotate
///     k <t>                 keep-alive  e <id>                echo request
///
/// `<p>` is where a gesture is in its life: 1 began, 2 changed, 4 ended, and
/// for a scroll that's coasting 5, 6, 7. It hears back `r` once ready,
/// `e <id> <buffer ms> <late count>` for each echo, and `! <message>` for
/// errors.
enum PointerStreamScript {
    /// Constraints, each measured:
    ///  * `ObjC.registerSubclass` hangs whenever the class has a method, so
    ///    there's no timer target or notification observer. The loop instead
    ///    sleeps in `poll(2)` on stdin until input arrives or the next frame is
    ///    due, then `read(2)`s; `pollfd` is built from base64 bytes, since the
    ///    bridge can't make a struct.
    ///  * The activity assertion (user-initiated, latency-critical) keeps
    ///    timer coalescing from stretching the frames. It's the variant that
    ///    allows idle sleep: plain user-initiated holds a
    ///    PreventUserIdleSystemSleep assertion for the process's whole life.
    ///    The posted events count as user activity anyway, so the Mac stays
    ///    awake while the trackpad is in use, and only then.
    ///  * Playout time is the sample's time plus the lowest transit seen in
    ///    the last 3 s (which absorbs the clock offset) plus a buffer that
    ///    follows the 90th-percentile jitter, 8–60 ms: up fast, down slowly.
    ///  * Each move is spread over the gap since the previous one, so 60 Hz
    ///    samples still move the pointer every frame. Late ones chain behind
    ///    whatever is playing, at 1.5× speed, instead of jumping. Past
    ///    `RP.maxBehind` of that (a Wi-Fi stall) they do jump, or the pointer
    ///    would trail the finger for seconds.
    ///  * Clicks and button changes wait for the movement before them, and
    ///    movement after them waits for them. A click's two halves are
    ///    separate entries, `TP.gap` apart, so the loop sleeps for one only
    ///    when catching up.
    ///  * A held button is let go after 1.5 s without input, and when stdin
    ///    ends, so a lost phone can't leave the Mac mid-drag. A scroll, pinch
    ///    or rotation still open then is ended the same way.
    ///  * A scroll's beginning and ending are entries in the queue, so they
    ///    keep their place among the movement; the beginning is posted with
    ///    the first whole pixel after it. A step that arrives with nothing
    ///    open begins one, so a lost beginning costs nothing.
    static let replayProgram = #"""
    var RP = {queue: [], segments: [], held: false, lastInput: 0, transits: [], delay: 30,
              moveEnd: -1e9, scrollEnd: -1e9, moveP: -1e9, scrollP: -1e9, sx: 0, sy: 0, clicking: null,
              sm: 0, sb: false, gk: 0, qt: -1e9,
              maxBehind: 250,
              buffer: '', late: 0, out: $.NSFileHandle.fileHandleWithStandardOutput}
    RP.now = function () { return $.NSProcessInfo.processInfo.systemUptime * 1000 }
    RP.say = function (s) { RP.out.writeData($(s + '\n').dataUsingEncoding($.NSUTF8StringEncoding)) }
    RP.playout = function (t) {
        var a = RP.now(), w = RP.transits
        w.push([a, a - t])
        while (w.length > 1 && w[0][0] < a - 3000) w.shift()
        var lo = Infinity
        for (var i = 0; i < w.length; i++) if (w[i][1] < lo) lo = w[i][1]
        var spread = w.map(function (x) { return x[1] - lo }).sort(function (x, y) { return x - y })
        var target = Math.min(Math.max(spread[Math.floor((spread.length - 1) * 0.9)] + 4, 8), 60)
        RP.delay += (target - RP.delay) * (target > RP.delay ? 0.3 : 0.02)
        return t + lo + RP.delay
    }
    RP.segment = function (kind, p, dx, dy, coast) {
        var n = RP.now(), m = kind == 'm', end = m ? RP.moveEnd : RP.scrollEnd
        var gap = p - (m ? RP.moveP : RP.scrollP), s
        if (gap > 0 && gap < 50) { s = Math.max(n, end) } else { gap = 8; s = Math.max(n, p - 8, end) }
        var e = Math.max(p, s + gap / 1.5)
        if (p <= n) RP.late++
        RP.segments.push({k: kind, s: s, e: e, dx: dx, dy: dy, f: 0, c: coast ? 2 : 1})
        if (m) { RP.moveEnd = e; RP.moveP = p } else { RP.scrollEnd = e; RP.scrollP = p }
    }
    RP.advance = function (n) {
        var mx = 0, my = 0, qx = 0, qy = 0, qc = 0
        RP.segments = RP.segments.filter(function (g) {
            var f = g.e <= g.s ? 1 : Math.min(Math.max((n - g.s) / (g.e - g.s), 0), 1), d = f - g.f
            if (d > 0) {
                if (g.k == 'm') { mx += g.dx * d; my += g.dy * d } else { qx += g.dx * d; qy += g.dy * d; qc = g.c }
                g.f = f
            }
            return f < 1
        })
        if (mx || my) TP.m(mx, my, RP.held ? 1 : 0)
        if (qx || qy) {
            RP.sx += qx; RP.sy += qy
            var ix = Math.trunc(RP.sx), iy = Math.trunc(RP.sy)
            RP.sx -= ix; RP.sy -= iy
            if (ix || iy) {
                if (RP.sm != qc) { RP.endScroll(); RP.sm = qc; RP.sb = true }
                var step = RP.sb ? 1 : 2
                RP.sb = false
                if (qc == 2) TP.s(ix, iy, 0, step); else TP.s(ix, iy, step, 0)
            }
        }
    }
    // sm: 0 no scroll open, 1 fingers scrolling, 2 coasting. sb: its
    // beginning hasn't been posted yet.
    RP.endScroll = function () {
        if (RP.sm == 2) TP.s(0, 0, 0, 3); else if (RP.sm && !RP.sb) TP.s(0, 0, 4, 0)
        RP.sm = 0; RP.sb = false; RP.sx = 0; RP.sy = 0
    }
    // gk: the pinch (8) or rotation (5) that's open, or 0.
    RP.gesture = function (k, v, p) {
        if (p == 4) { if (RP.gk == k) { TP.g(k, 0, 4); RP.gk = 0 } return }
        if (RP.gk != k) { if (RP.gk) TP.g(RP.gk, 0, 4); TP.g(k, 0, 1); RP.gk = k }
        if (v) TP.g(k, v, 2)
    }
    RP.act = function (v) {
        if (v.k == 'c') { RP.clicking = v; TP.k(v.b, v.n, 1) }
        else if (v.k == 'C') { RP.clicking = null; TP.k(v.b, v.n, 0) }
        else if (v.k == 'd') { RP.held = true; TP.b(1) }
        else if (v.k == 'u') { RP.held = false; TP.b(0) }
        else if (v.k == 'S') { RP.endScroll(); RP.sm = v.n; RP.sb = true }
        else if (v.k == 'E') { if (v.n == 2 && !RP.sm) TP.s(0, 0, 0, 3); else if (RP.sm == v.n) RP.endScroll() }
        else if (v.k == 'z') RP.gesture(8, v.v, v.n)
        else if (v.k == 'o') RP.gesture(5, v.v, v.n)
    }
    RP.letGo = function () {
        if (RP.held) TP.b(0)
        if (RP.clicking) TP.k(RP.clicking.b, RP.clicking.n, 0)
        // After the fingers' scroll, a coast's end too: scroll views would
        // otherwise glide on from it by themselves.
        var fingers = RP.sm == 1
        RP.endScroll()
        if (fingers) TP.s(0, 0, 0, 3)
        if (RP.gk) { TP.g(RP.gk, 0, 4); RP.gk = 0 }
        RP.held = false; RP.clicking = null
    }
    RP.open = function () { return RP.held || RP.sm || RP.gk }
    RP.catchUp = function (n) {
        while (RP.queue.length) {
            var v = RP.queue.shift()
            RP.advance(v.at)
            if (v.k == 'C') $.NSThread.sleepForTimeInterval(TP.gap / 1000)
            RP.act(v)
        }
        RP.advance(Infinity)
        RP.moveEnd = RP.scrollEnd = RP.qt = n
    }
    RP.tick = function () {
        var n = RP.now()
        if (Math.max(RP.moveEnd, RP.scrollEnd, RP.qt) - n > RP.maxBehind) RP.catchUp(n)
        while (RP.queue.length && RP.queue[0].at <= n) { var v = RP.queue.shift(); RP.advance(v.at); RP.act(v) }
        RP.advance(n)
        if (RP.open() && !RP.segments.length && n - RP.lastInput > 1500) RP.letGo()
    }
    RP.line = function (l) {
        var f = l.split(' '), k = f[0]
        RP.lastInput = RP.now()
        if (k == 'e') { RP.say('e ' + f[1] + ' ' + Math.round(RP.delay) + ' ' + RP.late); return }
        if (k == 'k') return
        var p = RP.playout(parseFloat(f[1]))
        if (k == 'm') { RP.segment(k, p, parseFloat(f[2]), parseFloat(f[3])); return }
        // Not in the past, or a late click's halves would both be due at once.
        // Nor before anything already queued: the queue is taken in order.
        var q = Math.max(p, RP.lastInput, RP.moveEnd, RP.scrollEnd, RP.qt)
        RP.qt = q
        if (k == 's') {
            var ph = parseInt(f[4] || '2'), coast = ph > 4, dx = parseFloat(f[2]), dy = parseFloat(f[3])
            if (ph == 4 || ph == 7) { RP.queue.push({k: 'E', at: q, n: coast ? 2 : 1}); RP.scrollEnd = q; return }
            if (ph == 1 || ph == 5) { RP.queue.push({k: 'S', at: q, n: coast ? 2 : 1}); RP.scrollEnd = q }
            RP.segment(k, p, dx, dy, coast)
            return
        }
        if (k == 'z' || k == 'o') { RP.queue.push({k: k, at: q, v: parseFloat(f[2]), n: parseInt(f[3] || '2')}); return }
        var b = parseInt(f[2] || '0'), c = parseInt(f[3] || '1')
        RP.queue.push({k: k, at: q, b: b, n: c})
        if (k == 'c') { q += TP.gap; RP.qt = q; RP.queue.push({k: 'C', at: q, b: b, n: c}) }
        RP.moveEnd = RP.scrollEnd = q
    }
    RP.data = function (d) {
        RP.buffer += $.NSString.alloc.initWithDataEncoding(d, $.NSUTF8StringEncoding).js
        var lines = RP.buffer.split('\n')
        RP.buffer = lines.pop()
        lines.forEach(function (l) { if (l.length) RP.line(l) })
    }
    RP.start = function () {
        ObjC.bindFunction('poll', ['int', ['void *', 'unsigned int', 'int']])
        ObjC.bindFunction('read', ['long', ['int', 'void *', 'unsigned long']])
        RP.activity = $.NSProcessInfo.processInfo.beginActivityWithOptionsReason(0xFF00EFFFFF, 'Trackpad')
        // struct pollfd { fd 0, events POLLIN, revents 0 }
        var fds = $.NSMutableData.dataWithData($.NSData.alloc.initWithBase64EncodedStringOptions('AAAAAAEAAAA=', 0))
        var buf = $.NSMutableData.dataWithLength(65536), frame = 1000 / 120, next = RP.now()
        RP.say('r')
        while (true) {
            var n = RP.now(), busy = RP.segments.length || RP.queue.length
            var wait = busy ? Math.max(0, Math.floor(next - n)) : RP.open() ? 250 : 1000
            if ($.poll(fds.mutableBytes, 1, wait) > 0) {
                var k = $.read(0, buf.mutableBytes, 65536)
                if (k <= 0) { RP.letGo(); return }
                try { RP.data(buf.subdataWithRange($.NSMakeRange(0, k))) } catch (e) { RP.say('! ' + e) }
                if (!busy) next = RP.now()
            }
            n = RP.now()
            if (n >= next || !busy) {
                try { RP.tick() } catch (e) { RP.say('! ' + e) }
                next += frame
                if (next < n) next = n + frame
            }
        }
    }
    """#

    /// `TP` and the replay loop, then the loop itself.
    static let program = (PointerScript.setupStatements + [replayProgram, "RP.start()"]).joined(separator: "\n")

    /// For an exec request, which sshd runs through the login shell: re-exec'd
    /// under bash as the interactive channels are (an exotic login shell
    /// mis-parses the rest), with the program as base64 so no quoting can
    /// break it, decoded in memory.
    ///
    /// Built once: Compatibility asks for it with every touch, to be told
    /// there's no stream.
    static let launchCommand: String = {
        let encoded = Data(program.utf8).base64EncodedString()
        let inner = "exec /usr/bin/osascript -l JavaScript -e \"$(echo \(encoded) | /usr/bin/base64 -D)\""
        return "exec /bin/bash -c '\(inner)'"
    }()

    // MARK: - Phone to Mac

    static func line(for op: PointerOp, at time: CFTimeInterval) -> String {
        let t = milliseconds(time)
        switch op {
        case .move(let dx, let dy): return "m \(t) \(number(dx)) \(number(dy))\n"
        case .scroll(let dx, let dy, let phase): return "s \(t) \(number(dx)) \(number(dy)) \(code(phase))\n"
        case .magnify(let amount, let phase): return "z \(t) \(PointerScript.fine(amount)) \(code(phase))\n"
        case .rotate(let degrees, let phase): return "o \(t) \(PointerScript.fine(degrees)) \(code(phase))\n"
        case .click(let button, let count): return "c \(t) \(button == .right ? 1 : 0) \(max(1, count))\n"
        case .press: return "d \(t)\n"
        case .release: return "u \(t)\n"
        }
    }

    private static func code(_ phase: GesturePhase) -> Int {
        switch phase {
        case .began: return 1
        case .changed: return 2
        case .ended: return 4
        }
    }

    private static func code(_ phase: ScrollPhase) -> Int {
        switch phase {
        case .began: return 1
        case .changed: return 2
        case .ended: return 4
        case .coastBegan: return 5
        case .coasting: return 6
        case .coastEnded: return 7
        }
    }

    static func keepAlive(at time: CFTimeInterval) -> String { "k \(milliseconds(time))\n" }

    static func echo(_ id: Int) -> String { "e \(id)\n" }

    private static func milliseconds(_ time: CFTimeInterval) -> String {
        String(format: "%.1f", time * 1000)
    }

    /// Always a period, whatever the phone's locale.
    private static func number(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
