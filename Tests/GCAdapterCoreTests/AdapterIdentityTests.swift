import GCAdapterCore
import Testing

@Suite struct AdapterIdentityTests {
  @Test func matchesNintendoAdapter() {
    #expect(AdapterIdentity.matches(vendorID: 0x057E, productID: 0x0337))
  }

  @Test(arguments: [(0x057E, 0x0306), (0x045E, 0x0337), (0, 0)])
  func rejectsOtherDevices(vendorID: Int, productID: Int) {
    #expect(!AdapterIdentity.matches(vendorID: vendorID, productID: productID))
  }

  @Test func hasFourPorts() {
    #expect(AdapterIdentity.portCount == 4)
  }
}
