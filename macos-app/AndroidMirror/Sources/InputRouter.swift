import Foundation
import AppKit

/// Translates macOS mouse/keyboard events into Android input event JSON packets.
/// The view layer captures events and calls these helpers; they return the JSON dict
/// to hand off to MirrorViewModel.sendInputEvent().
enum InputRouter {

    /// Tap at normalized coordinates (0–1, 0–1 from top-left).
    static func tap(nx: Double, ny: Double) -> [String: Any] {
        ["type": "tap", "x": nx, "y": ny]
    }

    /// Linear swipe between two normalized points.
    static func swipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int = 300) -> [String: Any] {
        ["type": "swipe", "x1": x1, "y1": y1, "x2": x2, "y2": y2, "duration": durationMs]
    }

    /// Named key action (back, home, enter, backspace, dpad_*) for the given macOS keyCode.
    /// Returns nil if the key is not a named control key (i.e. it is a printable character).
    static func keyAction(for macKeyCode: UInt16) -> String? {
        switch macKeyCode {
        case 0x33: return "backspace"   // Delete / Backspace
        case 0x75: return "backspace"   // Forward Delete (same effect)
        case 0x24: return "enter"       // Return
        case 0x4C: return "enter"       // Numpad Enter
        case 0x35: return "back"        // Escape → Android back
        case 0x7B: return "dpad_left"   // Left arrow
        case 0x7C: return "dpad_right"  // Right arrow
        case 0x7D: return "dpad_down"   // Down arrow
        case 0x7E: return "dpad_up"     // Up arrow
        default:   return nil
        }
    }
}
