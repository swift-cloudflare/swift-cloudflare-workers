import JavaScriptKit

#if hasFeature(Embedded)
extension Task where Success == Never, Failure == Never {
  /// Waits for `duration`. If the task is cancelled before or meanwhile, it throws `CancellationError` at once.
  ///
  /// Embedded Swift has no `Task.sleep`. This is the one with only `for:`, so the same code works with and without Embedded Swift.
  /// Those with `nanoseconds:`, `until:`, `tolerance:` or `clock:` are still missing.
  ///
  /// It throws `WorkersError` if the runtime refuses the timer, for example because there are too many.
  public static func sleep(for duration: Duration) async throws {
    try await pause(for: duration)
  }
}
#endif

/// What `Task.sleep(for:)` does in Embedded Swift. It is here without it too, so that the unit tests can run it.
func pause(for duration: Duration) async throws {
  var rest = duration.milliseconds
  repeat {
    // `setTimeout` of Node.js, which a Worker can have too, does not wait at all for more than 32 bits.
    let part = min(rest, 2_147_483_647)
    try await Timeout().wait(milliseconds: part)
    rest -= part
  } while rest > 0
}

/// One call of `setTimeout`. Wasm has one thread, so nothing here runs at the same time.
private final class Timeout: @unchecked Sendable {
  private var continuation: CheckedContinuation<(any Error)?, Never>?
  private var identifier = JSValue.undefined
  private var isCancelled = false

  func wait(milliseconds: Double) async throws {
    let error: (any Error)? = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        // A task that is cancelled already gets here after `cancel`.
        guard !isCancelled else { return continuation.resume(returning: CancellationError()) }
        self.continuation = continuation
        let wake = JSOneshotClosure { _ in
          self.finish(nil)
          return .undefined
        }
        do throws(WorkersError) {
          identifier = try JSObject.global.call("setTimeout", [wake, milliseconds])
        } catch {
          finish(error)
        }
      }
    } onCancel: {
      cancel()
    }
    if let error { throw error }
  }

  private func cancel() {
    isCancelled = true
    guard continuation != nil else { return }
    _ = try? JSObject.global.call("clearTimeout", [identifier])
    finish(CancellationError())
  }

  private func finish(_ error: (any Error)?) {
    continuation?.resume(returning: error)
    continuation = nil
    // With the timers of Node.js, a Worker gets an object that keeps `wake`, and `wake` keeps this.
    identifier = .undefined
  }
}
