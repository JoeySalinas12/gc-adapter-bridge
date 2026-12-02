import Foundation

/// USB identity of the Nintendo GameCube Controller Adapter (WUP-028).
public enum AdapterIdentity {
  /// Nintendo Co., Ltd.
  public static let vendorID: UInt16 = 0x057E
  /// GameCube Controller Adapter.
  public static let productID: UInt16 = 0x0337
  /// Number of controller ports on the adapter.
  public static let portCount = 4

  /// Returns `true` when the given USB IDs belong to the GameCube adapter.
  public static func matches(vendorID: Int, productID: Int) -> Bool {
    vendorID == Int(Self.vendorID) && productID == Int(Self.productID)
  }
}
