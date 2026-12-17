import AppKit
import ApplicationServices
import SwiftUI

// 宿主侧 Theme 最小替身（与 Phone/UI/Theme.swift 同色；仅用于让实际 SettingsBrandCard 编译渲染，
// 不参与产品构建；无障碍语义不依赖配色）。
enum Theme {
    static let accent = Color(red: 0.13, green: 0.42, blue: 0.94)
    static let ink = Color(red: 0.10, green: 0.17, blue: 0.33)
    static let card = Color(red: 1.0, green: 1.0, blue: 1.0)
}

enum RecordingPhase: Equatable {
    case idle
    case starting
    case listening
    case recording
    case interrupted
    var isActive: Bool { self == .listening || self == .recording || self == .interrupted }
    var title: String {
        switch self {
        case .listening: return WatchCopy.listening
        case .recording: return WatchCopy.recording
        case .interrupted: return WatchCopy.interrupted
        case .idle, .starting: return ""
        }
    }
}

func axAttr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
    return value
}

func dumpAX(_ el: AXUIElement, depth: Int) {
    let pad = String(repeating: "  ", count: depth)
    let role = axAttr(el, kAXRoleAttribute) as? String ?? "?"
    var line = "\(pad)- role=\(role)"
    if let title = axAttr(el, kAXTitleAttribute) as? String, !title.isEmpty { line += " title=\"\(title)\"" }
    if let desc = axAttr(el, kAXDescriptionAttribute) as? String, !desc.isEmpty { line += " label=\"\(desc)\"" }
    if let value = axAttr(el, kAXValueAttribute) as? String, !value.isEmpty { line += " value=\"\(value)\"" }
    if let enabled = axAttr(el, kAXEnabledAttribute) as? Bool { line += " enabled=\(enabled)" }
    print(line)
    guard depth < 8, let children = axAttr(el, kAXChildrenAttribute) as? [AXUIElement] else { return }
    for child in children { dumpAX(child, depth: depth + 1) }
}

@MainActor
final class ProbeDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var steps: [(String, AnyView)] = []
    private var index = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let size = CGSize(width: 460, height: 280)
        steps = [
            ("AOD 非活跃：DimmedRecordingContent(phase: .idle, seconds: 0)", AnyView(DimmedRecordingContent(phase: .idle, seconds: 0).frame(width: size.width, height: size.height))),
            ("AOD 活跃：DimmedRecordingContent(phase: .recording, seconds: 328)", AnyView(DimmedRecordingContent(phase: .recording, seconds: 328).frame(width: size.width, height: size.height))),
            ("装饰图形单独渲染：AthosMarkView(width: 40, color: .white, lineWidth: 2.2)", AnyView(AthosMarkView(width: 40, color: .white, lineWidth: 2.2).frame(width: size.width, height: size.height))),
            ("手机设置页品牌卡：实际组件 SettingsBrandCard()（含 Athos 文字、版本徽标、说明、本机处理与装饰 Logo）", AnyView(
                VStack {
                    SettingsBrandCard()
                        .frame(width: 360)
                }
                .frame(width: size.width, height: size.height)
                .background(Color(white: 0.95))
                .environment(\.colorScheme, .light)
            ))
        ]
        let host = NSHostingView(rootView: steps[0].1)
        host.frame = CGRect(origin: .zero, size: size)
        window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "AX Probe"
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        runStep()
    }

    private func runStep() {
        let name = steps[index].0
        let size = CGSize(width: 460, height: 280)
        let host = NSHostingView(rootView: steps[index].1)
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [self] in
            print("=== \(name) ===")
            print("AXIsProcessTrusted: \(AXIsProcessTrusted())")
            let appEl = AXUIElementCreateApplication(getpid())
            if let windows = axAttr(appEl, kAXWindowsAttribute) as? [AXUIElement] {
                for w in windows { dumpAX(w, depth: 0) }
            }
            index += 1
            if index < steps.count {
                runStep()
            } else {
                exit(0)
            }
        }
    }
}

@main
struct AXProbe {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = ProbeDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
