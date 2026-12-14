import ApplicationServices
import DesktopActions
import DesktopActionsMacOS
import XCTest

@MainActor
final class ActionExecutorEditingKeyboardTests: XCTestCase {
  func testDedicatedEditingUsesLogicalLettersWhileShortcutsAndPlanStepsStayPhysical() async throws {
    let cases:
      [(request: ActionRequest, letter: UInt16, key: UInt16, shift: Bool, shortcut: String)] =
        [
          (.selectAll, 0x61, 0, false, "cmd+a"),
          (.copy, 0x63, 8, false, "cmd+c"),
          (.findInApp, 0x66, 3, false, "cmd+f"),
          (.paste, 0x76, 9, false, "cmd+v"),
          (.cut, 0x78, 7, false, "cmd+x"),
          (.undo, 0x7A, 6, false, "cmd+z"),
          (.redo, 0x7A, 6, true, "cmd+shift+z"),
        ]

    for (request, letter, key, shift, shortcut) in cases {
      let poster = TestKeyEventPoster()
      let executor = makeExecutor(poster: poster)
      let guardCalls = InvocationRecorder()
      let modifiers: ActionModifiers = shift ? [.command, .shift] : [.command]
      let flags: CGEventFlags = shift ? [.maskCommand, .maskShift] : .maskCommand
      let physicalMethod = ActionMethod.keyEvent(.init(virtualKeyCode: key, modifiers: modifiers))

      XCTAssertEqual(
        ActionPreflight.plan(for: request).steps.map(\.method),
        [.macosEditingKey(letter: UInt8(letter), shift: shift)])
      let editing = try await executor.execute(
        request,
        beforeStep: {
          guardCalls.record()
          return true
        })
      XCTAssertEqual(editing.finalResult, .success, shortcut)
      XCTAssertEqual(editing.attempts.map(\.requiredPermissions), [[.accessibility]])
      XCTAssertFalse(editing.didAttemptFallback)
      XCTAssertEqual(guardCalls.invocationCount, 2)
      XCTAssertTrue(poster.postedEvents.isEmpty)

      let explicit = try await executor.execute(.keyboardShortcut(shortcut))
      let raw = try await executor.execute(plan: .init(steps: [.init(method: physicalMethod)]))
      XCTAssertEqual(explicit.finalResult, .success, shortcut)
      XCTAssertEqual(raw.finalResult, .success, shortcut)
      XCTAssertEqual(poster.editingRequests.map(\.letter), [letter], shortcut)
      XCTAssertEqual(poster.editingRequests.map(\.shift), [shift], shortcut)
      XCTAssertEqual(poster.postedEvents.map(\.virtualKey), [key, key], shortcut)
      XCTAssertEqual(poster.postedEvents.map(\.flags), [flags, flags], shortcut)
      XCTAssertTrue(poster.postedSystemKeys.isEmpty)
    }
  }

  func testEditingFailureNeverFallsBackToAPhysicalShortcut() async throws {
    let failures: [(MacOSKeyEvents.EditingOutcome, ActionErrorCode)] = [
      (.unavailableLayout, .unsupportedAction),
      (.postingFailed, .internalError),
    ]
    for (outcome, code) in failures {
      let poster = TestKeyEventPoster(editingOutcome: outcome)
      let report = try await makeExecutor(poster: poster).execute(.redo)

      guard case .failure(let error) = report.finalResult else {
        XCTFail("Expected an editing failure")
        continue
      }
      XCTAssertEqual(error.code, code)
      XCTAssertEqual(report.attempts.count, 1)
      XCTAssertFalse(report.didAttemptFallback)
      XCTAssertEqual(poster.editingRequests.map(\.letter), [0x7A])
      XCTAssertEqual(poster.editingRequests.map(\.shift), [true])
      XCTAssertTrue(poster.postedEvents.isEmpty)
      XCTAssertTrue(poster.postedSystemKeys.isEmpty)
    }
  }

  func testDeniedEditingPermissionDoesNotCallThePoster() async throws {
    let poster = TestKeyEventPoster()
    let executor = makeExecutor(poster: poster, accessibility: false)
    let guardCalls = InvocationRecorder()
    let report = try await executor.execute(
      .redo,
      beforeStep: {
        guardCalls.record()
        return true
      })

    XCTAssertEqual(report.finalResult, .failure(.permissionDenied(.accessibility)))
    XCTAssertEqual(guardCalls.invocationCount, 2)
    XCTAssertTrue(poster.editingRequests.isEmpty)
    XCTAssertTrue(poster.postedEvents.isEmpty)
    XCTAssertTrue(poster.postedSystemKeys.isEmpty)
  }

  func testRejectionOrCancellationAtEitherGuardDoesNotCallThePoster() async {
    for checkToReject in [1, 2] {
      for cancelWhileChecking in [false, true] {
        let poster = TestKeyEventPoster()
        let permissionCalls = InvocationRecorder()
        let executor = ActionExecutor(
          configuration: .init(
            permissions: .init(ensureControl: { _ in
              permissionCalls.record()
              return true
            })),
          dependencies: makeActionExecutorDependencies(keyEventPoster: poster))
        let guardCalls = InvocationRecorder()
        let task = Task {
          try await executor.execute(
            .undo,
            beforeStep: {
              guardCalls.record()
              guard guardCalls.invocationCount == checkToReject else { return true }
              if cancelWhileChecking { withUnsafeCurrentTask { $0?.cancel() } }
              return cancelWhileChecking
            })
        }

        do {
          _ = try await task.value
          XCTFail("A rejected or cancelled editing step must throw")
        } catch {
          XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(guardCalls.invocationCount, checkToReject)
        XCTAssertEqual(permissionCalls.invocationCount, checkToReject - 1)
        XCTAssertTrue(poster.editingRequests.isEmpty)
        XCTAssertTrue(poster.postedEvents.isEmpty)
        XCTAssertTrue(poster.postedSystemKeys.isEmpty)
      }
    }
  }

  private func makeExecutor(
    poster: TestKeyEventPoster, accessibility: Bool = true
  ) -> ActionExecutor {
    ActionExecutor(
      configuration: .init(permissions: .init(ensureControl: { _ in accessibility })),
      dependencies: makeActionExecutorDependencies(keyEventPoster: poster))
  }
}
