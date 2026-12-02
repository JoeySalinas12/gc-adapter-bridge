import AppCore
import GCOutputs
import Testing

@Suite struct KeyBindingTests {
  @Test func everySlotReadsTheDefaultProfile() {
    let mapping = KeyboardMapping.default
    for slot in KeyBindingSlot.all {
      #expect(slot.key(in: mapping) != nil, "\(slot.label)")
    }
    #expect(KeyBindingSlot.button(.a).key(in: mapping) == Key.x)
    #expect(KeyBindingSlot.stick(main: true, .up).key(in: mapping) == Key.upArrow)
    #expect(KeyBindingSlot.stick(main: false, .left).key(in: mapping) == Key.j)
    #expect(KeyBindingSlot.trigger(left: true).key(in: mapping) == Key.q)
  }

  @Test func settingAndClearingEachSlot() {
    for slot in KeyBindingSlot.all {
      var mapping = KeyboardMapping.default
      slot.set(Key.space, in: &mapping)
      #expect(slot.key(in: mapping) == Key.space, "\(slot.label)")
      slot.set(nil, in: &mapping)
      #expect(slot.key(in: mapping) == nil || slot.isStick, "\(slot.label)")
    }
  }

  @Test func triggerSlotSetsTheAnalogPressAndTheDigitalClick() {
    var mapping = KeyboardMapping.default
    KeyBindingSlot.trigger(left: false).set(Key.space, in: &mapping)
    #expect(mapping.rTrigger?.key == Key.space)
    #expect(mapping.buttons[.r] == Key.space)
    KeyBindingSlot.trigger(left: false).set(nil, in: &mapping)
    #expect(mapping.rTrigger == nil)
    #expect(mapping.buttons[.r] == nil)
  }

  @Test func settingAStickOnAProfileWithoutOneCreatesIt() {
    var mapping = KeyboardMapping.default
    mapping.cStick = nil
    KeyBindingSlot.stick(main: false, .up).set(Key.t, in: &mapping)
    #expect(mapping.cStick?.up == Key.t)
    #expect(mapping.cStick?.mode == .fourWay)
  }

  @Test func labelsAreUniqueAndKeyNamesAreReadable() {
    let labels = KeyBindingSlot.all.map(\.label)
    #expect(Set(labels).count == labels.count)
    #expect(KeyNames.name(for: Key.x) == "X")
    #expect(KeyNames.name(for: Key.returnKey) == "Return")
    #expect(KeyNames.name(for: Key.upArrow) == "↑")
    #expect(KeyNames.name(for: 999) == "Key 999")
  }
}
