import CDesktopActions
import DesktopActions
import Foundation

private struct AcceptanceFailure: Error {
  let message: String
}

private func require(_ condition: Bool, _ message: String) throws {
  guard condition else { throw AcceptanceFailure(message: message) }
}

@main
struct DesktopActionsConsumer {
  static func main() async throws {
    let action = ActionRequest.openURL("https://example.com")
    let encoded = try ActionCodec.encode(action)
    let decoded = try ActionCodec.decode(encoded)
    try require(decoded == action, "The action codec did not preserve the request")
    let example = ActionKind.openURL.inputDescriptor.exampleInput
    let catalogAction = example.flatMap { ActionKind.openURL.makeAction(input: $0) }
    try require(
      catalogAction?.input == action.input, "Typed catalog input did not create the request")
    let tagged = try JSONEncoder().encode(ActionInput.string(" \thttps://example.com \n"))
    let restoredInput = try ActionCodec.decodeInput(tagged)
    try require(restoredInput == action.input, "Standalone typed input was not normalized")
    let bare = try ActionCodec.decodeRequest(JSONEncoder().encode(action))
    let padded = try ActionCodec.decodeRequest(
      Data(#"{"kind":"action.workspace.open-url","input":" https://example.com "}"#.utf8))
    try require(
      Set([action, decoded, bare, padded]).count == 1,
      "Independently decoded canonical requests did not compare by value")

    struct WindowMove: Decodable {
      let direction: String
      let preservesRelativePosition: Bool
    }

    let windowMove = try ActionCodec.decodeRequest(
      Data(#"{"kind":"action.window.move","input":{"direction":"previous"}}"#.utf8))
    guard case .window(let windowInput)? = windowMove.rawInput else {
      throw AcceptanceFailure(message: "The action codec did not decode the window input")
    }
    try require(windowInput.shape == .windowMove, "The window input lost its shape")
    let move = try windowInput.decode(WindowMove.self)
    try require(
      move.direction == "previous" && move.preservesRelativePosition,
      "The window input did not preserve the direction and default position policy")
    let restoredWindowMove = try ActionCodec.decode(ActionCodec.encode(windowMove))
    try require(
      restoredWindowMove == windowMove, "The action codec did not preserve the window move")

    let validationBatch = [action, .openURL(" ")].map(\.validationInput)
    let validationJSON = try JSONEncoder().encode(validationBatch)
    let validationRequests =
      try JSONSerialization.jsonObject(
        with: validationJSON) as? [[String: String]]
    try require(
      validationRequests?.map { $0["input"] } == ["https://example.com", " "],
      "Batch validation input did not preserve raw string values")
    try require(
      action.kind.supportedPlatforms.contains(.macOS), "The URL action is unavailable on macOS")
    let composedPath = ActionRequest.openFolder("/tmp/caf\u{E9}")
    let decomposedPath = ActionRequest.openFolder("/tmp/cafe\u{301}")
    try require(
      Set([composedPath, decomposedPath]).count == 2,
      "Value equality merged different UTF-8 folder paths")
    let invalidShortcut = ActionTextInputKind(kind: .keyboardShortcut)?.evaluate("cmd+unknown-key")
    try require(
      invalidShortcut?.issue == .invalidKeyboardShortcut && invalidShortcut?.canConfirm == false,
      "Draft evaluation accepted an invalid physical shortcut")

    do {
      _ = try ActionCodec.decode(Data(#"{"version":999}"#.utf8))
      throw AcceptanceFailure(message: "The action codec accepted an unsupported version")
    } catch let error as ActionCodecError {
      try require(error == .unsupportedVersion(999), "The codec lost its public version error")
    }

    do {
      _ = try ActionRunner(maximumConcurrentExecutions: 0, timeout: .seconds(5))
      throw AcceptanceFailure(message: "The runner accepted an invalid capacity")
    } catch let error as ActionRunner.ConfigurationError {
      try require(error == .invalidCapacity, "The runner lost its public configuration error")
    }

    let runner = try ActionRunner(maximumConcurrentExecutions: 1, timeout: .seconds(5))
    let outcome = await runner.run(action) { request in
      ActionExecutionReport(
        result: request == action ? .success : .failure(.permissionDenied(.accessibility)))
    }
    try require(
      outcome == .completed(ActionExecutionReport(result: .success)),
      "The runner did not deliver the injected operation result")
    let sequence = await runner.runSequence([action], failureBehavior: .continue) { _ in
      ActionExecutionReport(result: .success)
    }
    try require(
      sequence.status == .completed && sequence.results == [outcome]
        && sequence.allActionsSucceeded,
      "The sequence did not preserve the injected result")

    let failure = ActionExecutionReport(result: .failure(.invalidInput("caf\u{E9}")))
    let decodedFailure = try ActionResultCodec.decodeExecutionReport(
      ActionResultCodec.encode(failure))
    let differentSpelling = ActionExecutionReport(result: .failure(.invalidInput("cafe\u{301}")))
    try require(
      Set([failure, decodedFailure, differentSpelling]).count == 2,
      "Execution report equality did not preserve the Rust diagnostic spelling")

    try require(
      desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION,
      "The direct C product does not match the generated header")
    print("Standalone DesktopActions and CDesktopActions acceptance passed.")
  }
}
