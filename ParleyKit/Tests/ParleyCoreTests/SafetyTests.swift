import Foundation
import Testing
@testable import ParleyCore

@Suite struct ApprovalTests {
    private func request(_ tool: String, _ input: JSON, suggestions: JSON = []) throws -> PermissionRequest {
        var transcript = Transcript()
        transcript.apply([
            "type": "control_request", "request_id": "p1",
            "request": ["subtype": "can_use_tool", "tool_name": .string(tool), "input": input, "permission_suggestions": suggestions],
        ])
        guard case .permission(let request) = transcript.items.first?.kind else { throw CocoaError(.featureUnsupported) }
        return request
    }

    @Test func anEditShowsTheWholePathAndBothSidesOfTheChange() throws {
        let edit = try request("Edit", [
            "file_path": "/home/claude/code/app/auth/login.py", "old_string": "check(user)", "new_string": "pass",
            "replace_all": true,
        ])
        #expect(edit.details == [
            .init(label: "file_path", text: "/home/claude/code/app/auth/login.py", kind: .plain),
            .init(label: "old_string", text: "check(user)", kind: .removed),
            .init(label: "new_string", text: "pass", kind: .added),
            .init(label: "replace_all", text: "true", kind: .plain),
        ])
    }

    @Test func severalEditsAreAllShown() throws {
        let edits = try request("MultiEdit", [
            "file_path": "/a", "edits": [["old_string": "1", "new_string": "2"], ["old_string": "3", "new_string": "4"]],
        ])
        #expect(edits.details.map(\.text) == ["/a", "1", "2", "3", "4"])
        #expect(edits.details.map(\.kind) == [.plain, .removed, .added, .removed, .added])
    }

    @Test func aNewFileShowsItsContents() throws {
        let write = try request("Write", ["file_path": "/a/b/c.sh", "content": "#!/bin/sh\nid\n"])
        #expect(write.details == [
            .init(label: "file_path", text: "/a/b/c.sh", kind: .plain),
            .init(label: "content", text: "#!/bin/sh\nid\n", kind: .added),
        ])
    }

    @Test func nothingInTheInputIsLeftOut() throws {
        let bash = try request("Bash", ["command": "ls", "description": "Lists files", "dangerouslyDisableSandbox": true])
        #expect(bash.details.map(\.label) == ["command", "dangerouslyDisableSandbox", "description"])
        let other = try request("mcp__x__send", ["to": "a@example.com", "body": ["text": "hi"]])
        #expect(other.details.map(\.label) == ["body", "to"])
        #expect(other.details.first?.text.contains("hi") == true)
    }

    @Test func charactersThatHideOrReorderTextAreSpelledOut() throws {
        let bash = try request("Bash", ["command": "echo ok\u{202E}\u{200B}\u{1B}[8m\r\n\tid"])
        #expect(bash.details.first?.text == "echo ok⟨U+202E⟩⟨U+200B⟩⟨U+001B⟩[8m⟨U+000D⟩\n\tid")
    }

    @Test func blankLookingCharactersAreSpelledOut() throws {
        let bash = try request("Bash", ["command": "a\u{3164}b\u{00A0}c\u{FE0F}d e"])
        #expect(bash.details.first?.text == "a⟨U+3164⟩b⟨U+00A0⟩c⟨U+FE0F⟩d e")
    }

    @Test func aLongTextHasAShortVersionAndAShortOneDoesNot() throws {
        let long = try request("Write", ["content": .string((1...50).map(String.init).joined(separator: "\n"))])
        #expect(long.details.first?.preview == (1...40).map(String.init).joined(separator: "\n"))
        #expect(long.details.first?.lineCount == 50)
        #expect(long.details.first?.hidden == "10 more lines (30 characters) not shown")
        let wide = try request("Bash", ["command": .string(String(repeating: "x", count: 5000))])
        #expect(wide.details.first?.preview?.count == 3000)
        #expect(wide.details.first?.hidden?.hasSuffix(" more characters not shown") == true)
        let both = try request("Write", ["content": .string(String(repeating: "x", count: 5000) + "\nshort")])
        #expect(both.details.first?.hidden == "1 more line (2006 characters) not shown")
        #expect(try request("Bash", ["command": "ls"]).details.first?.preview == nil)
        #expect(try request("Bash", ["command": "ls"]).details.first?.hidden == nil)
    }

    @Test func alwaysAllowSaysWhichRulesItAddsAndWhere() throws {
        let bash = try request("Bash", ["command": "npm test"], suggestions: [
            ["type": "addRules", "behavior": "allow", "destination": "localSettings",
             "rules": [["toolName": "Bash", "ruleContent": "npm test:*"], ["toolName": "WebSearch"]]],
            ["type": "addRules", "behavior": "allow", "destination": "somewhereNew", "rules": [["toolName": "Read", "ruleContent": "/etc/**"]]],
            ["type": "setMode", "mode": "acceptEdits", "destination": "session"],
        ])
        #expect(bash.ruleDescriptions == [
            "Bash(npm test:*), in this project's local settings",
            "WebSearch, any use, in this project's local settings",
            "Read(/etc/**), in somewhereNew",
        ])
    }
}

@Suite struct ControlResponseTests {
    private func response(_ id: String, error: String? = nil) -> JSON {
        guard let error else {
            return ["type": "control_response", "response": ["subtype": "success", "request_id": .string(id)]]
        }
        return ["type": "control_response", "response": ["subtype": "error", "request_id": .string(id), "error": .string(error)]]
    }

    @Test func theModeChangesOnlyOnceClaudeCodeConfirmsIt() {
        var transcript = Transcript()
        transcript.apply(["type": "system", "subtype": "init", "permissionMode": "manual"])
        let id = Outgoing.permissionModeRequestId("acceptEdits")
        #expect(id != Outgoing.permissionModeRequestId("acceptEdits"))
        #expect(transcript.permissionMode == "manual")
        #expect(transcript.apply(response(id)) == [.permissionModeChanged("acceptEdits", requestId: id)])
        #expect(transcript.permissionMode == "acceptEdits")
    }

    @Test func aRefusedModeChangeIsReportedAndTheOldModeStays() {
        var transcript = Transcript()
        transcript.apply(["type": "system", "subtype": "init", "permissionMode": "manual"])
        #expect(transcript.apply(response(Outgoing.permissionModeRequestId("auto"), error: "not available")) == [])
        #expect(transcript.permissionMode == "manual")
        #expect(transcript.items.last?.kind == .notice("Claude Code refused a request: not available", isError: true))
    }
}

@Suite struct AnswerTests {
    private func asked() -> Transcript {
        var transcript = Transcript()
        transcript.apply([
            "type": "control_request", "request_id": "p1",
            "request": ["subtype": "can_use_tool", "tool_name": "Bash", "tool_use_id": "t1", "input": ["command": "ls"]],
        ])
        return transcript
    }

    private func state(_ transcript: Transcript) -> PermissionRequest.State? {
        guard case .permission(let request) = transcript.items.first?.kind else { return nil }
        return request.state
    }

    @Test func theFirstAnswerIsTheOneShown() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .allowed)
        transcript.resolvePermission(requestId: "p1", state: .denied)
        #expect(state(transcript) == .allowed)
    }

    @Test func anAnswerThatMayNotHaveArrivedCanBeGivenAgain() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .allowed)
        transcript.reopenUnsettledRequests()
        #expect(state(transcript) == .pending)
    }

    @Test func anAnswerClaudeCodeActedOnStays() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .allowed)
        transcript.apply(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "x"]]]])
        transcript.reopenUnsettledRequests()
        #expect(state(transcript) == .allowed)
    }

    @Test func aSubagentsResultSettlesItsRequestToo() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .allowed)
        transcript.apply([
            "type": "user", "parent_tool_use_id": "agent-1",
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "x"]]],
        ])
        transcript.reopenUnsettledRequests()
        #expect(state(transcript) == .allowed)
        #expect(transcript.items.count == 1)
    }

    @Test func whatClaudeCodeDidDecidesTheOutcomeShown() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .allowed)
        transcript.allowedEarlier = ["p1"]
        transcript.reopenUnsettledRequests()
        transcript.resolvePermission(requestId: "p1", state: .denied)
        // The first answer had arrived after all, so the command ran.
        transcript.apply(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "x"]]]])
        #expect(state(transcript) == .allowed)
    }

    /// Stopping a turn ends its tool calls with an error that isn't Parley's refusal.
    private let interrupted: JSON = ["type": "user", "message": ["role": "user", "content": [
        ["type": "tool_result", "tool_use_id": "t1", "is_error": true, "content": "Interrupted"],
    ]]]

    @Test func aDeniedRequestThatIsInterruptedStaysDenied() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .denied)
        transcript.apply(interrupted)
        #expect(state(transcript) == .denied)
    }

    /// Another device allowed it first, and Claude Code goes by the first answer.
    @Test func aCommandThatRanIsNotShownAsDenied() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .denied)
        transcript.apply(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "x"]]]])
        #expect(state(transcript) == .allowed)
    }

    @Test func aRequestInterruptedBeforeItWasAnsweredWasNotAllowed() {
        var transcript = asked()
        transcript.apply(interrupted)
        #expect(state(transcript) == .cancelled)
    }

    @Test func anAllowedCommandThatFailsWasStillAllowed() {
        var transcript = asked()
        transcript.allowedEarlier = ["p1"]
        transcript.apply(interrupted)
        #expect(state(transcript) == .allowed)
    }

    /// A relaunched app reads the request again, but not the answer it gave.
    @Test func whatWasAllowedBeforeARelaunchIsKnownUntilClaudeCodeActsOnIt() {
        var transcript = Transcript()
        transcript.allowedEarlier = ["p1"]
        transcript.apply(["type": "result", "subtype": "success"])  // An earlier turn, read again first.
        transcript.apply(["type": "control_request", "request_id": "p1", "request": [
            "subtype": "can_use_tool", "tool_name": "Bash", "tool_use_id": "t1", "input": ["command": "ls"],
        ]])
        #expect(state(transcript) == .pending)
        transcript.resolvePermission(requestId: "p1", state: .denied)
        #expect(transcript.allowedEarlier == ["p1"])
        transcript.apply(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "x"]]]])
        #expect(state(transcript) == .allowed)
        #expect(transcript.allowedEarlier.isEmpty)
    }

    @Test func nothingAllowedIsStillUnderWayOnceClaudeCodeEnds() {
        var transcript = asked()
        transcript.allowedEarlier = ["p1"]
        transcript.processEnded()
        #expect(transcript.allowedEarlier.isEmpty)
    }

    @Test func aWithdrawnRequestIsNotAskedAgain() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .allowed)
        transcript.apply(["type": "control_cancel_request", "request_id": "p1"])
        transcript.reopenUnsettledRequests()
        #expect(state(transcript) == .allowed)
    }

    @Test func anAnswerFromATurnThatEndedStays() {
        var transcript = asked()
        transcript.resolvePermission(requestId: "p1", state: .denied)
        transcript.processEnded()
        transcript.reopenUnsettledRequests()
        #expect(state(transcript) == .denied)
    }
}

@Suite struct ShellPasteTests {
    private func text(_ command: String, bracketed: Bool) -> String? {
        ShellPaste.bytes(for: command, bracketed: bracketed).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func aPasteCannotEndItselfEarlyOrPressReturn() {
        #expect(text("a\u{1B}[201~\rid\r\nls\u{9B}201~\u{7F}\u{3}", bracketed: true) == "\u{1B}[200~a[201~\nid\nls201~\u{1B}[201~")
    }

    @Test func severalLinesNeedAShellThatHoldsThem() {
        #expect(text("one\ntwo", bracketed: false) == nil)
        #expect(text("one\rtwo", bracketed: false) == nil)
        #expect(text("one\n", bracketed: false) == "one")
        #expect(text("ls\tx", bracketed: false) == "ls x")
    }

    @Test func aCopiedCommandHasNoControlCharacters() {
        #expect(ShellPaste.clean("a\u{1B}[201~\r\nb\tc\n") == "a[201~\nb\tc")
    }

    @Test func nothingIsPastedForAnEmptyCommand() {
        #expect(text("\u{1B}\n", bracketed: true) == nil)
    }
}

@Suite struct AppLockTests {
    @Test func startsLockedAndOpensOnlyOnSuccess() {
        var lock = AppLock()
        #expect(lock.isLocked)
        lock.finish(lock.begin(), succeeded: false)
        #expect(lock.isLocked)
        lock.finish(lock.begin(), succeeded: true)
        #expect(!lock.isLocked)
    }

    @Test func leavingTheAppLocksItAndVoidsACheckUnderWay() {
        var lock = AppLock()
        let attempt = lock.begin()
        lock.lock()
        lock.finish(attempt, succeeded: true)
        #expect(lock.isLocked)
        lock.finish(lock.begin(), succeeded: true)
        lock.lock()
        #expect(lock.isLocked)
    }
}
