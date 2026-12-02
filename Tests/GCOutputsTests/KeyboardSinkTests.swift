import Foundation
import GCAdapterCore
import GCOutputs
import Synchronization
import Testing

/// Records key events instead of posting them.
final class FakePoster: KeyEventPoster {
  struct Event: Hashable, CustomStringConvertible {
    var key: KeyCode
    var down: Bool
    var description: String { "\(down ? "↓" : "↑")\(key)" }
  }

  private let storage = Mutex<[Event]>([])
  func post(_ key: KeyCode, down: Bool) {
    storage.withLock { $0.append(Event(key: key, down: down)) }
  }
  var events: [Event] { storage.withLock { $0 } }
  func clear() { storage.withLock { $0 = [] } }
}

func down(_ key: KeyCode) -> FakePoster.Event { .init(key: key, down: true) }
func up(_ key: KeyCode) -> FakePoster.Event { .init(key: key, down: false) }

@Suite struct KeyboardSinkTests {
  let poster = FakePoster()

  @Test func pressAndReleasePostDownThenUp() async {
    let sink = KeyboardSink(mappings: [1: .default], poster: poster)
    await sink.portConnected(1, .wired)
    await sink.update(1, state(buttons: .a))
    await sink.update(1, state(buttons: .a))
    await sink.update(1, state())
    #expect(poster.events == [down(Key.x), up(Key.x)])
  }

  @Test func releasesComeBeforePressesInKeyOrder() async {
    let sink = KeyboardSink(mappings: [1: .default], poster: poster)
    await sink.update(1, state(buttons: [.a, .b]))
    await sink.update(1, state(buttons: [.x, .y]))
    // Z=6 and X=7 go up (sorted), then S=1 and C=8 go down (sorted).
    #expect(
      poster.events == [down(Key.z), down(Key.x), up(Key.z), up(Key.x), down(Key.s), down(Key.c)])
  }

  @Test func disconnectReleasesEveryHeldKey() async {
    let sink = KeyboardSink(mappings: [1: .default], poster: poster)
    await sink.update(1, state(buttons: [.start, .z], stick: SIMD2(1, 0)))
    poster.clear()
    await sink.portDisconnected(1)
    #expect(Set(poster.events) == Set([up(Key.returnKey), up(Key.d), up(Key.rightArrow)]))
    #expect(await sink.heldKeys.isEmpty)
    // Nothing left to release afterwards.
    poster.clear()
    await sink.portDisconnected(1)
    #expect(poster.events.isEmpty)
  }

  @Test func connectStartsFromAClearState() async {
    let sink = KeyboardSink(mappings: [1: .default], poster: poster)
    await sink.update(1, state(stick: SIMD2(0.6, 0)))
    await sink.portConnected(1, .wired)
    #expect(poster.events == [down(Key.rightArrow), up(Key.rightArrow)])
    poster.clear()
    // Hysteresis memory was reset too: 0.4 alone does not press.
    await sink.update(1, state(stick: SIMD2(0.4, 0)))
    #expect(poster.events.isEmpty)
  }

  @Test func sharedKeysAcrossPortsAreReferenceCounted() async {
    let sink = KeyboardSink(mappings: [1: .default, 2: .default], poster: poster)
    await sink.update(1, state(buttons: .a))
    await sink.update(2, state(buttons: .a))
    await sink.update(1, state())
    #expect(poster.events == [down(Key.x)])
    await sink.update(2, state())
    #expect(poster.events == [down(Key.x), up(Key.x)])
  }

  @Test func portsWithoutAMappingAreIgnored() async {
    let sink = KeyboardSink(mappings: [1: .default], poster: poster)
    await sink.portConnected(3, .wired)
    await sink.update(3, state(buttons: .a))
    await sink.portDisconnected(3)
    #expect(poster.events.isEmpty)
  }

  @Test func releaseAllLetsGoOfEverything() async {
    let sink = KeyboardSink(mappings: [1: .default, 2: .default], poster: poster)
    await sink.update(1, state(buttons: .a))
    await sink.update(2, state(buttons: [.a, .b]))
    await sink.releaseAll()
    #expect(poster.events.filter { !$0.down }.count == 2)
    #expect(await sink.heldKeys.isEmpty)
  }

  @Test func stickAndTriggerKeysFollowHysteresis() async {
    let sink = KeyboardSink(mappings: [1: .default], poster: poster)
    for x: Float in [0.3, 0.5, 0.4, 0.36, 0.34, 0.45] {
      await sink.update(1, state(stick: SIMD2(x, 0), l: x))
    }
    #expect(
      poster.events == [down(Key.q), down(Key.rightArrow), up(Key.q), up(Key.rightArrow)])
  }

  /// No key is left held at the end of any fixture once its ports disconnect, and the key
  /// stream is balanced (every down has a matching up).
  @Test(arguments: allFixtureNames)
  func fixtureReplayLeavesNoStuckKeys(name: String) async throws {
    let poster = FakePoster()
    let sink = KeyboardSink(
      mappings: [1: .default, 2: .default, 3: .default, 4: .default], poster: poster)
    try await replay(loadFixture(name), into: sink)
    for port in 1...4 { await sink.portDisconnected(port) }
    var held = Set<KeyCode>()
    for event in poster.events {
      if event.down {
        #expect(held.insert(event.key).inserted, "double down \(event.key)")
      } else {
        #expect(held.remove(event.key) != nil, "up without down \(event.key)")
      }
    }
    #expect(held.isEmpty)
  }
}

func replay(_ records: [FixtureRecord], into sink: some OutputSink) async throws {
  var tracker = PortTracker()
  for record in records {
    for event in tracker.process(try ReportParser.parse(record.bytes)) {
      switch event {
      case .connected(let port, let type): await sink.portConnected(port, type)
      case .disconnected(let port): await sink.portDisconnected(port)
      case .changed(let port, let state): await sink.update(port, state)
      }
    }
  }
}
