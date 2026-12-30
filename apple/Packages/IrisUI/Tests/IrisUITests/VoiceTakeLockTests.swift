import Testing

@testable import IrisUI

struct VoiceTakeLockTests {
  @Test("a tap before the take reports running locks it once it does")
  func locksWhenRunning() {
    var lock = VoiceTakeLock()
    lock.lockRunning(isRunning: false)
    #expect(!lock.isLocked)
    lock.takeChanged(isRecording: true)
    #expect(lock.isLocked)
    lock.takeChanged(isRecording: false)
    #expect(!lock.isLocked)
  }

  @Test("a tap on a take that already runs locks it at once")
  func locksARunningTake() {
    var lock = VoiceTakeLock()
    lock.beginUnlocked()
    lock.takeChanged(isRecording: true)
    #expect(!lock.isLocked, "a hold alone is no lock")
    lock.lockRunning(isRunning: true)
    #expect(lock.isLocked)
    lock.takeChanged(isRecording: false)
    #expect(!lock.isLocked)
  }

  @Test("a locked take that failed to start does not lock the next take")
  func failedStartIsForgotten() {
    var lock = VoiceTakeLock()
    lock.lockRunning(isRunning: false)  // the take never reports running
    lock.beginUnlocked()  // the next take starts by a touch or the VoiceOver action
    lock.takeChanged(isRecording: true)
    #expect(!lock.isLocked)
  }

  @Test("a hold the screen turned into a lock ignores a late release")
  func detachedHoldIgnoresRelease() {
    var lock = VoiceTakeLock()
    lock.beginUnlocked()
    lock.takeChanged(isRecording: true)
    lock.detachHold(isRunning: true)
    #expect(lock.isLocked)
    let late = lock.release(isTap: false, isRunning: true)
    #expect(!late, "a late release neither sends nor cancels")
    #expect(lock.isLocked)
    lock.takeChanged(isRecording: false)
    lock.beginUnlocked()
    let next = lock.release(isTap: false, isRunning: true)
    #expect(next, "the next hold ends by its release again")
  }

  @Test("a take that ends clears the lock and the request with it")
  func endClears() {
    var lock = VoiceTakeLock()
    lock.lockRunning(isRunning: false)
    lock.takeChanged(isRecording: true)
    lock.takeChanged(isRecording: false)
    lock.takeChanged(isRecording: true)
    #expect(!lock.isLocked)
  }
}
