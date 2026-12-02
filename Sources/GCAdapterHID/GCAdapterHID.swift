import Foundation
import GCAdapterCore

/// IOKit transport for the adapter. Implemented in Phase 2 (spike) and Phase 4.
public enum GCAdapterHID {
  /// Human-readable description of the device this transport matches.
  public static var matchDescription: String {
    String(
      format: "%04x:%04x", AdapterIdentity.vendorID, AdapterIdentity.productID)
  }
}
