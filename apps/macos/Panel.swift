import AppKit
import SwiftUI

private let sea = Color(red: 0.00, green: 0.42, blue: 0.38)

private struct ActionStyle: ButtonStyle {
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 15).frame(height: 32)
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background(primary ? sea : Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private struct ProgressPanel: View {
    @ObservedObject var app: AppDelegate
    @State private var copied = false
    private var run: ProgressState { app.progress }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                if run.running && !run.step.warning {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(run.step.warning ? Color.orange : sea).frame(width: 10, height: 10)
                }
                Text(app.demo ? "Wi-Fi Fix · 演示" : "Wi-Fi Fix").font(.headline)
                Text(stamp(run.seconds)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("显示独立菜单栏图标", action: app.restoreIcon).disabled(!app.hosted)
                    Button("跟随 MacSleep 隐藏图标", action: app.followHost).disabled(!app.pinned)
                    Divider()
                    Button("退出 Wi-Fi Fix", action: app.quit)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("更多选项")
                Button(action: app.hide) {
                    Image(systemName: "minus").font(.system(size: 15, weight: .medium))
                        .frame(width: 28, height: 24).background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain).accessibilityLabel("收起浮窗").help("收起浮窗，检查会继续运行")
            }
            Text(run.step.title).font(.system(size: 21, weight: .semibold)).padding(.top, 17)
            Text(run.step.detail)
                .font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 47, alignment: .topLeading)
                .padding(.top, 6)
            Divider().padding(.vertical, 10)
            HStack {
                Button(action: app.toggleDetails) {
                    HStack(spacing: 6) {
                        Image(systemName: app.expanded ? "chevron.down" : "chevron.right").frame(width: 12)
                        Text("本次运行详情")
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Spacer()
                if run.logURL != nil {
                    Button(app.logUnavailable ? "日志不可用" : "本次日志", action: app.openLog)
                        .buttonStyle(.link).help("在本机打开本次运行日志")
                }
                if !run.history.isEmpty {
                    Button(copied ? "已复制" : "复制摘要") {
                        app.copySummary()
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                    }.buttonStyle(.link).help("仅复制步骤、用时和结果")
                }
            }.frame(height: 22)
            if app.expanded {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            if run.history.isEmpty { Text("开始后将在这里显示检查步骤。") }
                            ForEach(run.history.indices, id: \.self) { index in
                                Text(run.history[index]).monospacedDigit().id(index)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: run.history.count) { _, n in if n > 0 { reader.scrollTo(n - 1) } }
                    .onAppear { if let last = run.history.indices.last { reader.scrollTo(last) } }
                }.padding(.vertical, 10).frame(height: 175)
            }
            Spacer(minLength: 8)
            HStack(spacing: 9) {
                Text(app.demo ? "模拟流程 · 不联网" : run.diagnosis ? "仅诊断 · 不打开网页" : "不修改网络设置")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if run.running {
                    Button(run.stopping ? "停止中" : "停止", action: app.stop)
                        .buttonStyle(ActionStyle()).disabled(run.stopping)
                    Button("收起", action: app.hide).buttonStyle(ActionStyle(primary: true))
                } else {
                    Button("仅诊断", action: app.diagnose).buttonStyle(ActionStyle())
                    Button(run.history.isEmpty || run.diagnosis ? "开始检查" : "重新检查", action: app.start)
                        .buttonStyle(ActionStyle(primary: true))
                }
            }
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.12)))
    }
}

@MainActor
final class FloatingPanel: NSPanel {
    init(app: AppDelegate) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Wi-Fi Fix"
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSHostingView(rootView: ProgressPanel(app: app))
        view.sizingOptions = []
        contentView = view
    }

    func position(expanded: Bool, anchor: NSWindow?) {
        let size = NSSize(width: 382, height: expanded ? 440 : 265)
        let screen = anchor?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let bounds = screen?.visibleFrame else { return }
        let right = isVisible ? frame.maxX : (anchor?.frame.maxX ?? bounds.maxX - 16)
        let top = isVisible ? frame.maxY : bounds.maxY - 12
        let x = max(bounds.minX, min(bounds.maxX - size.width - 10, right - size.width))
        let y = max(bounds.minY, min(bounds.maxY, top) - size.height)
        setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }
}
