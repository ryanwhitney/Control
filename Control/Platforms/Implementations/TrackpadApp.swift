import Foundation

/// Moves the Mac's pointer, clicks and scrolls, from a touch surface on the
/// phone. Events are posted from JavaScript on the pointer channel (see
/// `PointerScript`), never through this platform's AppleScript actions.
///
/// It has no app of its own, so its readout is blank. The status check is
/// still Keyboard's, for its assistive-access guard: posting events needs the
/// same Accessibility grant, and a refused `CGEventPost` fails silently, so
/// that guard is the only place a missing grant can surface.
struct TrackpadApp: AppPlatform {
    let id = "trackpad"
    let name = "Trackpad"
    let listDescription: String? = "Moves the pointer on your Mac."
    let defaultEnabled = true
    let controlStyle: ControlStyle = .trackpad

    var supportedActions: [ActionConfig] { [] }
    var menuActions: [ActionConfig] { [] }
    var fetchStateIsSelfGuarding: Bool { true }
    var targetsFrontmostApp: Bool { true }

    var assistiveAccessNeed: AssistiveAccessNeed { .allApps(device: "trackpad", sends: "trackpad gestures") }

    private let readout = KeyboardApp()

    func fetchState() -> String { readout.fetchState() }

    /// Guarded every time, whatever has passed before. Keyboard can drop the
    /// guard because a refused key press puts it back; nothing reports a
    /// refused pointer event, so a grant removed or narrowed later would
    /// never show here.
    func combinedStatusScript(assumingAssistiveAccess: Bool) -> String {
        readout.combinedStatusScript(assumingAssistiveAccess: false)
    }

    func executeAction(_ action: AppAction) -> String { "" }

    func actionWithStatus(_ action: AppAction) -> String { fetchState() }

    /// Blank: the frontmost app's name, which the check also returns, isn't
    /// the trackpad's to show.
    func parseState(_ output: String) -> AppState { AppState(title: "", subtitle: "") }
}

enum PointerButton: Equatable {
    case left
    case right
}

/// Where a gesture that lasts is in its life. Apps act on the first and last
/// as much as on what comes between: a zoom settles and a page springs back
/// only when told the fingers have gone.
enum GesturePhase: Equatable {
    case began
    case changed
    case ended
}

/// A scroll's life has two parts, as a Mac trackpad's does: fingers moving
/// the content, then the content coasting on after a flick.
enum ScrollPhase: Equatable {
    case began
    case changed
    case ended
    case coastBegan
    case coasting
    case coastEnded

    var opens: Bool { self == .began || self == .coastBegan }
    var closes: Bool { self == .ended || self == .coastEnded }
    var isCoast: Bool { self == .coastBegan || self == .coasting || self == .coastEnded }
}

/// One thing the pointer does on the Mac. Moves and scrolls are in phone
/// points, already scaled; the Mac takes them as its own points and pixels.
enum PointerOp: Equatable {
    case move(dx: Double, dy: Double)
    /// Content follows the finger: positive `dy` moves it down.
    case scroll(dx: Double, dy: Double, phase: ScrollPhase)
    /// A pinch, as the fraction added to the size since the last one.
    case magnify(Double, phase: GesturePhase)
    /// A twist, in degrees counter-clockwise since the last one.
    case rotate(Double, phase: GesturePhase)
    case click(PointerButton, count: Int)
    /// The left button, held for a drag.
    case press
    case release
    case missionControl
}

extension PointerOp {
    /// The two as one, where the Mac would end up in the same place: steps
    /// of one movement, or a gesture's start and its next step.
    func merged(with next: PointerOp) -> PointerOp? {
        switch (self, next) {
        case let (.move(ax, ay), .move(bx, by)):
            return .move(dx: ax + bx, dy: ay + by)
        case let (.scroll(ax, ay, first), .scroll(bx, by, second)):
            switch (first, second) {
            case (.changed, .changed), (.began, .changed), (.coasting, .coasting), (.coastBegan, .coasting):
                return .scroll(dx: ax + bx, dy: ay + by, phase: first)
            default:
                return nil
            }
        case let (.magnify(a, first), .magnify(b, .changed)) where first != .ended:
            return .magnify((1 + a) * (1 + b) - 1, phase: first)
        case let (.rotate(a, first), .rotate(b, .changed)) where first != .ended:
            return .rotate(a + b, phase: first)
        default:
            return nil
        }
    }
}

/// The gestures the Mac has been told are under way. A began that was lost
/// leaves an app deaf to the steps after it, and a lost ending leaves it
/// mid-zoom or mid-bounce, so both senders keep this to put either right.
struct OpenGestures: Equatable {
    enum Kind: CaseIterable {
        case scroll
        case coast
        case magnify
        case rotate
    }

    private(set) var kinds: Set<Kind> = []

    var isEmpty: Bool { kinds.isEmpty }

    func contains(_ kind: Kind) -> Bool { kinds.contains(kind) }

    mutating func open(_ kind: Kind) { kinds.insert(kind) }
    mutating func close(_ kind: Kind) { kinds.remove(kind) }
    mutating func closeAll() { kinds.removeAll() }

    /// Follows an op as the gestures made it.
    mutating func note(_ op: PointerOp) {
        switch op {
        case .scroll(_, _, let phase):
            let kind: Kind = phase.isCoast ? .coast : .scroll
            phase.closes ? close(kind) : open(kind)
        case .magnify(_, let phase):
            phase == .ended ? close(.magnify) : open(.magnify)
        case .rotate(_, let phase):
            phase == .ended ? close(.rotate) : open(.rotate)
        case .move, .click, .press, .release, .missionControl:
            break
        }
    }
}

extension PointerOp {
    /// The gesture this is a step of, if it's one that lasts.
    var gestureKind: OpenGestures.Kind? {
        switch self {
        case .scroll(_, _, let phase): return phase.isCoast ? .coast : .scroll
        case .magnify: return .magnify
        case .rotate: return .rotate
        case .move, .click, .press, .release, .missionControl: return nil
        }
    }

    /// What tells the Mac a gesture of this kind is over.
    static func ending(_ kind: OpenGestures.Kind) -> PointerOp {
        switch kind {
        case .scroll: return .scroll(dx: 0, dy: 0, phase: .ended)
        case .coast: return .scroll(dx: 0, dy: 0, phase: .coastEnded)
        case .magnify: return .magnify(0, phase: .ended)
        case .rotate: return .rotate(0, phase: .ended)
        }
    }
}

/// The JavaScript behind the trackpad. `setupStatements` define `TP` in the
/// interpreter; each command after that is a line of short `TP` calls.
///
/// Constraints, each measured on macOS 26:
///
///  * Functions taking an event are rebound with `void *` parameters. The
///    bridge's own bindings reject a pointer from `CGEventCreateScrollWheelEvent2`
///    (which it can't bind otherwise — the usual variant is variadic) with "Ref
///    has incompatible type"; `void *` accepts that and bridged events alike.
///  * Every event is released by hand. The bridge never frees a created
///    CGEvent, ~0.3 KB each, so an hour of pointing would leak tens of MB in a
///    long-lived interpreter.
///  * The pointer is read with `NSEvent.mouseLocation`: `bindFunction` can't
///    return a struct, and the bridged `CGEventGetLocation` leaks its event.
///  * A move can arrive before the window server has applied the previous one,
///    and starting from the stale position would drop that move. So `TP.cur`
///    starts from where we last put the pointer while the reported position is
///    still the one we saw then; any other reading means the Mac's own mouse
///    moved it, and that wins.
///  * One statement per line, each well under the PTY's ~1024-byte canonical
///    line limit, and no `"` or `\`, so the same source also fits the
///    protocol's fallback, which carries it inside an AppleScript literal.
///
/// And on macOS 27.3:
///
///  * A scroll says where it is in its life in field 99 (1 began, 2 changed,
///    4 ended) while fingers move it, and in field 123 (1, 2, 3) while it
///    coasts. With those a scroll view springs back from its edge and a
///    browser can turn a sideways scroll into going back; without them
///    neither happens.
///  * Pinch and rotate have no public event. A blank event given type 29,
///    its kind in field 110 (8 pinch, 5 rotate), its step in double field
///    113 and its phase in field 132 (1, 2, 4) arrives as the real thing,
///    in the frontmost app only: one sent toward a window behind is dropped.
enum PointerScript {
    static let setupStatements: [String] = [
        "ObjC.import('Cocoa')",
        "ObjC.bindFunction('CGEventCreateScrollWheelEvent2',['void *',['void *','unsigned int','unsigned int','int','int','int']])",
        "ObjC.bindFunction('CGEventSetIntegerValueField',['void',['void *','unsigned int','long long']])",
        "ObjC.bindFunction('CGEventPost',['void',['unsigned int','void *']])",
        "ObjC.bindFunction('CFRelease',['void',['void *']])",
        "var TP={last:null,seen:null,h:null}",
        "TP.here=function(){var p=$.NSEvent.mouseLocation;return {x:p.x,y:$.NSScreen.screens.objectAtIndex(0).frame.size.height-p.y}}",
        "TP.cur=function(){var h=TP.here();TP.h=h;return TP.last&&TP.seen&&h.x==TP.seen.x&&h.y==TP.seen.y?TP.last:h}",
        // Inside a display it stays; off every display it's pinned to the edge
        // of the one the pointer is on, so it can't drift past a screen edge.
        "TP.clamp=function(x,y,c){var s=$.NSScreen.screens,H=s.objectAtIndex(0).frame.size.height,b=null;for(var i=0;i<s.count;i++){var f=s.objectAtIndex(i).frame,l=f.origin.x,t=H-f.origin.y-f.size.height,w=f.size.width,h=f.size.height;if(x>=l&&x<l+w&&y>=t&&y<t+h)return {x:x,y:y};if(c.x>=l&&c.x<=l+w&&c.y>=t&&c.y<=t+h)b=[l,t,w,h]}if(!b)return c;return {x:Math.min(Math.max(x,b[0]),b[0]+b[2]-1),y:Math.min(Math.max(y,b[1]),b[1]+b[3]-1)}}",
        "TP.post=function(e){$.CGEventPost(0,e);$.CFRelease(e)}",
        // Fields 1, 4 and 5: click state, then the deltas that games and
        // pointer-lock apps read instead of the position, in whole points.
        "TP.mouse=function(t,p,b,n,dx,dy){var e=$.CGEventCreateMouseEvent(null,t,$.CGPointMake(p.x,p.y),b);if(n)$.CGEventSetIntegerValueField(e,1,n);if(dx||dy){$.CGEventSetIntegerValueField(e,4,dx);$.CGEventSetIntegerValueField(e,5,dy)}TP.post(e)}",
        // 5 is a plain move, 6 a move with the left button down. The deltas
        // are between rounded positions, so slow movement still adds up;
        // rounding each fraction of a point would lose it.
        "TP.m=function(dx,dy,held){var c=TP.cur(),p=TP.clamp(c.x+dx,c.y+dy,c);TP.seen=TP.h;TP.last=p;TP.mouse(held?6:5,p,0,0,Math.round(c.x+dx)-Math.round(c.x),Math.round(c.y+dy)-Math.round(c.y));return 1}",
        // Half a click. The halves are kept apart, as a real button's are:
        // what checks the button between events would miss an instant one.
        "TP.k=function(b,n,down){TP.mouse((b?3:1)+(down?0:1),TP.cur(),b,n)}",
        "TP.gap=20",
        "TP.c=function(b,n){TP.k(b,n,1);$.NSThread.sleepForTimeInterval(TP.gap/1000);TP.k(b,n,0);return 1}",
        "TP.b=function(down){TP.mouse(down?1:2,TP.cur(),0,1);return 1}",
        // Pixel units (0), two axes; field 88 marks it continuous, as a
        // trackpad's is, so apps scroll smoothly rather than by lines.
        // Scroll events posted with no time between them reach apps merged
        // and out of order, the last of them not at all. Measured on macOS
        // 27.3: 1 ms apart is enough, and this is a few times that.
        "TP.sg=4",
        "TP.now=function(){return Date.now()}",
        // Fields 99 and 123 are where in its life the scroll is, under the
        // fingers and coasting after them.
        "TP.s=function(dx,dy,p,m){var w=TP.sl+TP.sg-TP.now();if(w>0)$.NSThread.sleepForTimeInterval(w/1000);var e=$.CGEventCreateScrollWheelEvent2(null,0,2,dy,dx,0);$.CGEventSetIntegerValueField(e,88,1);if(p)$.CGEventSetIntegerValueField(e,99,p);if(m)$.CGEventSetIntegerValueField(e,123,m);TP.post(e);TP.sl=TP.now();return 1}",
        "TP.g=function(k,v,p){var e=$.CGEventCreate(null);$.CGEventSetType(e,29);$.CGEventSetIntegerValueField(e,110,k);$.CGEventSetDoubleValueField(e,113,v);$.CGEventSetIntegerValueField(e,132,p);TP.post(e);return 1}",
        "TP.mc=function(){$.NSWorkspace.sharedWorkspace.openURL($.NSURL.fileURLWithPath('/System/Applications/Mission Control.app'));return 1}",
    ]

    /// Asks whether the Mac's own trackpad drags with three fingers, so the
    /// phone's can match. Answers `threeFingerDragOutput` if so. Complete in
    /// itself: it runs before anything has defined `TP`.
    static let settingsCommand = "(function(){ObjC.import('Foundation');var on=function(d){return $.NSUserDefaults.alloc.initWithSuiteName(d).boolForKey('TrackpadThreeFingerDrag')};return on('com.apple.AppleMultitouchTrackpad')||on('com.apple.driver.AppleBluetoothMultitouch.trackpad')?'drag3':'drag0'})()"
    static let threeFingerDragOutput = "drag3"

    /// What every successful command returns.
    static let successOutput = "1"

    /// One line of `TP` calls for `ops`, in order. `held` carries the button
    /// state between commands so moves mid-drag post as drags; `scrollRemainder`
    /// carries the fraction a scroll couldn't send, since wheel deltas are
    /// whole pixels; `open` carries which gestures the Mac knows are under
    /// way, so a step whose beginning was lost begins one instead. Nil when
    /// there's nothing to send.
    static func line(
        for ops: [PointerOp],
        held: inout Bool,
        scrollRemainder: inout (dx: Double, dy: Double),
        open: inout OpenGestures
    ) -> String? {
        var calls: [String] = []
        for op in ops {
            switch op {
            case .move(let dx, let dy):
                guard dx != 0 || dy != 0 else { continue }
                calls.append("TP.m(\(number(dx)),\(number(dy)),\(held ? 1 : 0))")
            case .scroll(let dx, let dy, let phase):
                let kind: OpenGestures.Kind = phase.isCoast ? .coast : .scroll
                if phase.closes {
                    scrollRemainder = (0, 0)
                    // A coast's end goes whether or not one was begun: it
                    // also stops the glide a scroll view starts on its own.
                    guard open.contains(kind) || phase.isCoast else { continue }
                    open.close(kind)
                    calls.append(phase.isCoast ? "TP.s(0,0,0,3)" : "TP.s(0,0,4,0)")
                    continue
                }
                let totalX = dx + scrollRemainder.dx
                let totalY = dy + scrollRemainder.dy
                let sentX = totalX.rounded(.towardZero)
                let sentY = totalY.rounded(.towardZero)
                scrollRemainder = (totalX - sentX, totalY - sentY)
                // The first to carry a whole pixel begins it: a beginning
                // with no distance gives an app nothing to tell a swipe by.
                guard sentX != 0 || sentY != 0 else { continue }
                let step = open.contains(kind) ? 2 : 1
                open.open(kind)
                calls.append("TP.s(\(Int(sentX)),\(Int(sentY)),\(phase.isCoast ? "0,\(step)" : "\(step),0"))")
            case .magnify(let amount, let phase):
                appendGesture(8, fine(amount), phase, .magnify, to: &calls, open: &open)
            case .rotate(let degrees, let phase):
                appendGesture(5, fine(degrees), phase, .rotate, to: &calls, open: &open)
            case .missionControl:
                calls.append("TP.mc()")
            case .click(let button, let count):
                calls.append("TP.c(\(button == .right ? 1 : 0),\(max(1, count)))")
            case .press:
                held = true
                calls.append("TP.b(1)")
            case .release:
                held = false
                calls.append("TP.b(0)")
            }
        }
        return calls.isEmpty ? nil : calls.joined(separator: ";")
    }

    /// The setup ahead of `line`: as lines of their own where the interpreter
    /// lives on (streaming), joined into one where each call is fresh (legacy).
    static func command(_ line: String, includingSetup: Bool, keepsState: Bool) -> String {
        guard includingSetup else { return line }
        if keepsState {
            return (setupStatements + [line]).joined(separator: "\n")
        }
        return (setupStatements + [line]).joined(separator: ";")
    }

    private static func appendGesture(
        _ code: Int,
        _ amount: String,
        _ phase: GesturePhase,
        _ kind: OpenGestures.Kind,
        to calls: inout [String],
        open: inout OpenGestures
    ) {
        if phase == .ended {
            guard open.contains(kind) else { return }
            open.close(kind)
            calls.append("TP.g(\(code),0,4)")
            return
        }
        if !open.contains(kind) {
            open.open(kind)
            calls.append("TP.g(\(code),0,1)")
        }
        if Double(amount) != 0 { calls.append("TP.g(\(code),\(amount),2)") }
    }

    /// Two decimals, always with a period: `String(format:)` ignores the
    /// phone's locale, and a comma would split the argument.
    private static func number(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    /// A pinch's steps are thousandths; two decimals would round them away.
    static func fine(_ value: Double) -> String {
        String(format: "%.5f", value)
    }
}
