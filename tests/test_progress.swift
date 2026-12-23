import Foundation
import Darwin

@main
struct ProgressTests {
    private static var assertions = 0

    static func main() {
        replayNetworkChange()
        replayLoadedThenVerified()
        replayLongProbeThenVerified()
        timeoutIsDistinct()
        diagnosisIsDistinctFromAuthentication()
        unknownInputAndRunIsolation()
        missingTerminalIsInterrupted()
        stopWinsOverLateEvents()
        summaryDoesNotExposeRawFields()
        print("Progress tests: \(assertions) assertions")
    }

    private static func event(
        _ code: String,
        run: String = "fixture-run",
        at elapsed: Double = 0,
        exit: Int? = nil,
        result: String? = nil,
        page: String? = nil,
        access: String? = nil,
        version: Int = 1
    ) -> CheckEvent {
        CheckEvent(version: version, run_id: run, code: code, elapsed: elapsed,
                   exit_code: exit, result: result, page: page, access: access)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        guard condition() else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func replayNetworkChange() {
        var state = ProgressState()
        state.running = true
        state.receive(event("checking", at: 0))
        state.receive(event("portal-found", at: 25))
        state.receive(event("page-failed", at: 29))
        state.receive(event("finished", at: 92, exit: 2,
                            result: "network-changed", page: "failed", access: "network-changed"))
        state.complete(status: 2)

        expect(state.step.title == Step.changed.title, "replay 1 reports a network change")
        expect(state.seconds == 92, "replay 1 keeps the final elapsed time")
        expect(state.history.contains(where: { $0.contains("认证页加载失败") }),
               "replay 1 records the page failure before the network change")
        expect(!state.running, "replay 1 completes the run")
    }

    private static func replayLoadedThenVerified() {
        var state = ProgressState()
        state.running = true
        state.receive(event("checking", at: 0))
        state.receive(event("portal-found", at: 3))
        state.receive(event("page-loaded", at: 4))
        state.receive(event("access-verified", at: 32))
        state.receive(event("finished", at: 32, exit: 0,
                            result: "internet-verified", page: "loaded", access: "verified"))
        state.complete(status: 0)

        expect(state.step.title == Step.verified.title, "replay 2 reports verified access")
        expect(state.seconds == 32, "replay 2 records verification at 32 seconds")
        expect(state.history.contains(where: { $0.contains("请在浏览器中完成认证") }),
               "replay 2 records the loaded page stage")
    }

    private static func replayLongProbeThenVerified() {
        var state = ProgressState()
        state.running = true
        state.receive(event("checking", at: 0))
        state.receive(event("portal-found", at: 14))
        state.receive(event("window-started", at: 17))
        state.receive(event("page-loaded", at: 21))
        for failure in 1...19 {
            state.receive(event("noncritical-connection-error-\(failure)", at: Double(21 + failure)))
        }
        expect(state.step.title == Step.stage("page-loaded", diagnosis: false)?.title,
               "19 unknown connection events leave the loaded page stage intact")
        state.receive(event("access-verified", at: 83))
        state.receive(event("finished", at: 83, exit: 0,
                            result: "internet-verified", page: "loaded", access: "verified"))
        state.complete(status: 0)

        expect(state.step.title == Step.verified.title, "replay 3 succeeds despite non-critical connection errors")
        expect(state.seconds == 83, "replay 3 records 83 seconds")
        expect(state.history.contains(where: { $0.hasPrefix("00:14") && $0.contains("找到认证入口") }),
               "replay 3 records portal discovery at 14 seconds")
        expect(state.history.contains(where: { $0.hasPrefix("00:17") && $0.contains("正在加载认证页") })
                   && state.history.contains(where: { $0.hasPrefix("00:21") && $0.contains("请在浏览器中完成认证") }),
               "replay 3 records window startup at 17 seconds and page load at 21 seconds")
        expect(!state.summary.contains("noncritical-connection-error"),
               "summary omits unknown non-critical event codes")
    }

    private static func timeoutIsDistinct() {
        var state = ProgressState()
        state.running = true
        state.receive(event("page-loaded", at: 20))
        state.receive(event("finished", at: 180, exit: 0,
                            result: "internet-unconfirmed", page: "loaded", access: "timeout"))
        state.complete(status: 0)

        expect(state.step.title == "等待认证超时", "timeout has its own conclusion")
        expect(state.step.title != Step.verified.title, "timeout is not reported as success")
    }

    private static func diagnosisIsDistinctFromAuthentication() {
        var diagnosis = ProgressState()
        diagnosis.diagnosis = true
        diagnosis.running = true
        diagnosis.receive(event("checking", at: 0))
        diagnosis.receive(event("diagnosing", at: 12))
        diagnosis.receive(event("portal-found", at: 24))
        diagnosis.receive(event("finished", at: 24, exit: 0,
                                result: "portal-found", page: "not-opened", access: "unconfirmed"))
        diagnosis.complete(status: 0)

        expect(diagnosis.step.title == "诊断发现认证入口", "diagnosis reports discovery without authentication")
        expect(diagnosis.step.title != Step.verified.title, "diagnostic discovery is not verified access")
        expect(diagnosis.summary.contains("仅诊断"), "diagnosis summary labels its mode")
    }

    private static func unknownInputAndRunIsolation() {
        var unknown = ProgressState()
        unknown.receive(event("unrecognized-stage", at: 7))
        expect(unknown.step.title == Step.idle.title, "unknown stage does not replace the current step")
        expect(unknown.seconds == 7, "valid event timing is retained for an unknown stage")
        unknown.receive(event("checking", run: "other-run", at: 40, version: 2))
        expect(unknown.seconds == 7, "unsupported event versions are ignored")

        var isolated = ProgressState()
        isolated.running = true
        isolated.receive(event("checking", run: "first-run", at: 1))
        isolated.receive(event("access-verified", run: "second-run", at: 90))
        isolated.receive(event("finished", run: "second-run", at: 90, exit: 0,
                               result: "internet-verified", page: "loaded", access: "verified"))
        isolated.complete(status: 0)
        expect(isolated.seconds == 1, "events from another run do not change progress")
        expect(isolated.step.title == Step.interrupted.title, "another run cannot finish this run")
    }

    private static func missingTerminalIsInterrupted() {
        var state = ProgressState()
        state.running = true
        state.receive(event("checking", at: 1))
        state.receive(event("page-loaded", at: 18))
        state.complete(status: 0)
        expect(state.step.title == Step.interrupted.title, "missing finished event is an incomplete run")
    }

    private static func stopWinsOverLateEvents() {
        var state = ProgressState()
        state.running = true
        state.receive(event("checking", at: 1))
        state.stopping = true
        state.record(.stopping)
        state.receive(event("finished", at: 10, exit: 0,
                            result: "internet-verified", page: "loaded", access: "verified"))
        state.complete(status: 0)
        expect(state.step.title == Step.stopped.title, "stop wins over late successful events")
    }

    private static func summaryDoesNotExposeRawFields() {
        let runSecret = "run-secret-7f2a"
        let codeSecret = "private-code-q9"
        let querySecret = "ticket-private-abc123"
        let rawSecret = "wifi-name-private"
        var state = ProgressState()
        state.running = true
        state.receive(event("checking", run: runSecret, at: 1))
        state.receive(event(codeSecret, run: runSecret, at: 4))
        state.receive(event("page-loaded", run: runSecret, at: 8))
        state.receive(event("finished", run: runSecret, at: 12, exit: 1,
                            result: querySecret, page: rawSecret, access: "access-\(querySecret)"))
        state.complete(status: 1)

        expect(!state.summary.contains(runSecret), "summary omits the run ID")
        expect(!state.summary.contains(codeSecret), "summary omits unknown event codes")
        expect(!state.summary.contains(querySecret), "summary omits raw result and query values")
        expect(!state.summary.contains(rawSecret), "summary omits raw page and Wi-Fi values")
    }
}
