import Foundation

// Only fixed local strings can enter the UI or pasteboard. Never render raw event
// messages, execution errors, run IDs, log content, browser addresses or SSIDs.
struct CheckEvent: Decodable {
    let version: Int
    let run_id: String
    let code: String
    let elapsed: Double
    let exit_code: Int?
    let result: String?
    let page: String?
    let access: String?
    var method: String? = nil
    var probes: Int? = nil
}

struct Step {
    let title: String
    let detail: String
    let warning: Bool

    init(_ title: String, _ detail: String, warning: Bool = false) {
        self.title = title
        self.detail = detail
        self.warning = warning
    }

    static let idle = Step("检查 Wi-Fi 认证", "连接酒店、机场或咖啡店的 Wi-Fi 后开始检查。找到入口时会打开一个认证窗口。")
    static let stopped = Step("已停止检查", "本次检查已结束。需要时可以重新开始。")
    static let stopping = Step("正在停止检查", "正在结束本次临时会话，请稍候。")
    static let interrupted = Step("检查意外结束", "未收到完整检查结果。请确认安装包完整，然后重试。", warning: true)
    static let unavailable = Step("检查工具无法启动", "请确认已安装完整的 Wi-Fi Fix 应用，然后重试。", warning: true)
    static let changed = Step("已切换网络", "已停止使用原网络的认证入口。请连接目标 Wi-Fi 后重新检查。", warning: true)
    static let failed = Step("认证页加载失败", "请核对网址和证书，不要忽略安全警告。", warning: true)
    static let closed = Step("认证窗口已关闭", "尚未确认联网。需要认证时请重新检查。", warning: true)
    static let missing = Step("未找到认证入口", "请保持 Wi-Fi 连接，稍后重试。也可以向前台确认该网络的登录方式。", warning: true)
    static let verified = Step("Wi-Fi 已联网", "HTTP 和 HTTPS 联网检查均通过，可以继续上网了。")
    static let already = Step("当前 Wi-Fi 已联网", "已通过联网检查，无需打开认证页。")
    static let transport = Step("无法建立 Wi-Fi 专用通道", "请确认 Wi-Fi 已获取地址和网关，必要时重新安装完整应用。", warning: true)
    static let busy = Step("已有检查正在运行", "请等待另一个 Wi-Fi Fix 会话结束后再试。", warning: true)
    static let noBrowser = Step("没有可用的认证窗口", "请确认已安装完整应用，然后重新检查。", warning: true)
    static let openFailed = Step("无法打开认证窗口", "请确认隔离浏览器可以正常启动，然后重新检查。", warning: true)
    static let unconfirmed = Step("尚未确认联网", "请确认已完成认证，并检查当前 Wi-Fi 连接。", warning: true)
    static let error = Step("无法完成检查", "请确认已开启 Wi-Fi 并连接目标网络，然后重试。", warning: true)

    static func stage(_ code: String, diagnosis: Bool) -> Step? {
        switch code {
        case "checking": return Step("正在检查 Wi-Fi", "正在确认当前连接和网络环境。")
        case "waiting-dhcp": return Step("正在等待网络地址", "等待 Wi-Fi 分配地址和网关。")
        case "probing": return Step("正在查找认证入口", "已取得网络地址。正在通过 Wi-Fi 直连探测。")
        case "retrying": return Step("正在再次查找入口", "第一轮尚未确认入口，正在重试。")
        case "diagnosing": return Step("正在深入诊断", "正在检查网络响应和可能的认证问题。")
        case "portal-found": return Step("找到认证入口", diagnosis ? "正在完成诊断，不会打开网页。" : "正在准备打开认证窗口。")
        case "window-started": return Step("正在加载认证页", "已启动独立窗口，等待主页面响应。")
        case "page-loaded": return Step("请在浏览器中完成认证", "主页面已加载。将自动检查联网状态，最多等待 180 秒。")
        case "assistant-launched": return Step("请查看系统认证助手", "已启动系统认证助手，尚未确认页面加载。")
        case "page-unconfirmed": return Step("尚未确认页面加载", "若认证窗口可用，请在窗口中完成认证。正在检查是否联网。")
        case "page-failed": return Step("认证页加载失败", "仍在检查是否联网。请核对网址和证书，不要忽略安全警告。", warning: true)
        case "window-closed": return .closed
        case "portal-open-failed": return .openFailed
        case "no-browser": return .noBrowser
        case "no-portal": return .missing
        case "transport-unavailable": return .transport
        case "network-changed": return .changed
        case "already-open": return .already
        case "access-verified": return .verified
        case "access-unconfirmed": return .unconfirmed
        case "diagnosis-completed": return Step("诊断完成", "本次仅诊断，未打开认证窗口。")
        case "busy": return .busy
        case "error": return .error
        case "interrupted": return .stopped
        default: return nil
        }
    }
}

func stamp(_ seconds: Int) -> String {
    String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

struct ProgressState {
    var diagnosis = false
    var running = false
    var stopping = false
    var seconds = 0
    var step = Step.idle
    var history: [String] = []
    private var reason: Step?
    private var runID: String?
    private var finish: CheckEvent?

    var mode: String { diagnosis ? "仅诊断" : "认证检查" }

    // A run identifier can select only its own local .log file. Never fall
    // back to latest.log, which may belong to an unrelated or earlier run.
    var logURL: URL? {
        guard let id = runID, (1...96).contains(id.utf8.count),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/wifi-fix/runs")
            .appendingPathComponent(id + ".log")
    }

    var summary: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "WiFiFixVersion") as? String ?? ""
        var lines = ["Wi-Fi Fix \(version) · \(mode)", "未修改网络设置"]
        if let n = finish?.probes, (0...999).contains(n) { lines.append("探测 \(n) 次") }
        if let method = finish?.method,
           ["javascript", "javascript-concat", "http-refresh", "meta-refresh", "wisp-nexturl",
            "http-301", "http-302", "http-303", "http-307", "http-308"].contains(method) {
            lines.append("入口方式 " + method)
        }
        return (lines + history + [step.detail]).joined(separator: "\n")
    }

    mutating func record(_ next: Step) {
        if history.isEmpty || next.title != step.title {
            history.append("\(stamp(seconds))    \(next.title)")
        }
        step = next
    }

    mutating func advance(_ code: String) {
        guard let next = Step.stage(code, diagnosis: diagnosis) else { return }
        if next.warning, code != "access-unconfirmed" { reason = next }
        record(next)
    }

    mutating func receive(_ event: CheckEvent) {
        guard !stopping, finish == nil, event.version == 1, !event.run_id.isEmpty,
              runID == nil || event.run_id == runID, (0...86400).contains(event.elapsed) else { return }
        runID = event.run_id
        seconds = max(seconds, Int(event.elapsed))
        if event.code == "finished" {
            finish = event
        } else {
            advance(event.code)
        }
    }

    mutating func complete(status: Int32) {
        running = false
        record(conclusion(status: status))
    }

    private func conclusion(status: Int32) -> Step {
        if stopping { return .stopped }
        guard let event = finish, event.exit_code == Int(status) else { return reason ?? .interrupted }
        switch event.result {
        case "busy": return .busy
        case "network-changed": return .changed
        case "transport-unavailable": return .transport
        case "interrupted": return .stopped
        case "error": return reason ?? .error
        default: break
        }
        if event.access == "network-changed" { return .changed }
        if status == 0 {
            if event.result == "internet-already-open" { return .already }
            if event.access == "verified" { return .verified }
            if diagnosis {
                switch event.result {
                case "portal-found": return Step("诊断发现认证入口", "未打开网页。选择“开始检查”即可查找并打开认证页。")
                case "portal-not-found": return .missing
                default: return .unconfirmed
                }
            }
        }
        if event.access == "closed" || event.page == "closed" { return .closed }
        if event.access == "timeout" {
            return Step("等待认证超时", event.page == "failed" ? "认证页加载失败，未能确认联网。请核对网址和证书后重试。" : "未能确认联网。临时会话已结束，可以重新查找入口。", warning: true)
        }
        if let reason { return reason }
        if event.page == "failed" { return .failed }
        if event.result == "portal-not-found" { return .missing }
        return .unconfirmed
    }
}
