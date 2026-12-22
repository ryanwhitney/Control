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
    let defaultEnabled = false
    let controlStyle: ControlStyle = .trackpad

    var supportedActions: [ActionConfig] { [] }
    var menuActions: [ActionConfig] { [] }
    var fetchStateIsSelfGuarding: Bool { true }
    var targetsFrontmostApp: Bool { true }

    var assistiveAccessNeed: AssistiveAccessNeed { .allApps(device: "trackpad", sends: "pointer movement") }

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

/// One thing the pointer does on the Mac. Moves and scrolls are in phone
/// points, already scaled; the Mac takes them as its own points and pixels.
enum PointerOp: Equatable {
    case move(dx: Double, dy: Double)
    /// Content follows the finger: positive `dy` moves it down.
    case scroll(dx: Double, dy: Double)
    case click(PointerButton, count: Int)
    /// The left button, held for a drag.
    case press
    case release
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
        "TP.s=function(dx,dy){var e=$.CGEventCreateScrollWheelEvent2(null,0,2,dy,dx,0);$.CGEventSetIntegerValueField(e,88,1);TP.post(e);return 1}",
    ]

    /// What every successful command returns.
    static let successOutput = "1"

    /// One line of `TP` calls for `ops`, in order. `held` carries the button
    /// state between commands so moves mid-drag post as drags; `scrollRemainder`
    /// carries the fraction a scroll couldn't send, since wheel deltas are
    /// whole pixels. Nil when there's nothing to send.
    static func line(
        for ops: [PointerOp],
        held: inout Bool,
        scrollRemainder: inout (dx: Double, dy: Double)
    ) -> String? {
        var calls: [String] = []
        for op in ops {
            switch op {
            case .move(let dx, let dy):
                guard dx != 0 || dy != 0 else { continue }
                calls.append("TP.m(\(number(dx)),\(number(dy)),\(held ? 1 : 0))")
            case .scroll(let dx, let dy):
                let totalX = dx + scrollRemainder.dx
                let totalY = dy + scrollRemainder.dy
                let sentX = totalX.rounded(.towardZero)
                let sentY = totalY.rounded(.towardZero)
                scrollRemainder = (totalX - sentX, totalY - sentY)
                guard sentX != 0 || sentY != 0 else { continue }
                calls.append("TP.s(\(Int(sentX)),\(Int(sentY)))")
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

    /// Two decimals, always with a period: `String(format:)` ignores the
    /// phone's locale, and a comma would split the argument.
    private static func number(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
