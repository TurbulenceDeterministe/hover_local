import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// Self-tests for the Holo path (no network, no input events). Run: scripts/test.sh

ToolSandbox.serveIfAsked()

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: String, file: String = #file, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("✗ \(what)  (\((file as NSString).lastPathComponent):\(line))") }
}

/// Commands and events are dropped, even without a stand-in of the test's own.
@MainActor func noInputChecks() async {
    var dropped: [String] = []
    InputDriver.reached = { dropped.append($0) }
    defer { InputDriver.reached = onlyHere }
    let frame = Frame(jpeg: Data(), pixelSize: .zero, bounds: .zero, displayID: 0)
    let batch = await Agent().executor.run(["move 1,1"], on: frame, step: 0)
    check(batch.failed && dropped == ["move 1,1"], "a command is dropped: \(dropped)")
    try? await InputDriver().click()
    check(dropped.count == 3, "so are the press and the release of a click sent without the executor: \(dropped)")
    dropped = []
    let input = InputDriver()
    try? await input.click(holding: ["shift"])
    let mouse = ["event \(CGEventType.leftMouseDown.rawValue)", "event \(CGEventType.leftMouseUp.rawValue)"]
    check(
        dropped.count == 4 && Array(dropped.dropFirst().prefix(2)) == mouse && !input.holdsAnything,
        "a held key goes down before the click and up after it: \(dropped)")
}

// The tests run on somebody's Mac: a command or an event that would reach it is dropped, and fails.
let onlyHere: (String) -> Void = { check(false, "a self-test reached the Mac: \($0)") }
InputDriver.reached = onlyHere
await noInputChecks()

// One function per area, in this order: each file holds an area's checks.
await modelPoolChecks()
await endpointProfileChecks()
await madeToolChecks()
await vaultStorageChecks()
await serverChecks()
await signInChecks()
await voiceConnectionChecks()
await voiceDownloadChecks()
await speechLinkChecks()
termsChecks()
await recordingChecks()
await requestEvidenceChecks()
await targetEvidenceChecks()
await lineBreakChecks()
smallNumberChecks()
dateFieldChecks()
pageTypingChecks()
await backgroundRequestChecks()
backgroundTurnChecks()
await languagePolicyChecks()
languageChecks()
await spokenAnswerChecks()
await reasoningChecks()
await contentSafetyChecks()
await retryChecks()
await streamParserChecks()
await toolTranslationChecks()
await volumeChecks()
await localIntentsChecks()
await instantCommandsChecks()
await keyboardLayoutChecks()
captionChecks()
answerMarkdownChecks()
await browserChecks()
tabChecks()
await displaysChecks()
await settlingChecks()
await imageBudgetChecks()
await historyRecordChecks()
await gateChecks()
humanCheckWords()
humanCheckPages()
await humanCheckTasks()
await interjectionChecks()
touchChecks()
orbPlaceChecks()
await touchPauseChecks()
await riskJudgeChecks()
await guardrailChecks()
await voiceGateChecks()
await clickGuardChecks()
await orderChecks()
await sendRuleChecks()
await consentChecks()
await lookOnlyChecks()
await copyPasteChecks()
pageTableChecks()
await spreadsheetChecks()
finderChecks()
await diagramsChecks()
pixelArtChecks()
await requestRoutingChecks()
await readingChecks()
await domainLabelsChecks()
await holdLimitChecks()
await checkerEvidenceChecks()
await reportChecks()
await finalActionChecks()
await caretOrDigitChecks()
await playButtonChecks()
await domainIndependentChecks()

print(failures == 0 ? "✓ \(checks) checks passed" : "✗ \(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
