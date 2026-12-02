/// Minimal HID report descriptor parser (short items only) for validating our descriptors.
struct ParsedDescriptor {
  struct Field {
    var usagePage: UInt32
    var usages: [UInt32]
    var bitSize: Int
    var count: Int
    var flags: UInt32
    var logicalMin: Int
    var logicalMax: Int
  }

  var topUsagePage: UInt32?
  var topUsage: UInt32?
  var collections: [UInt32] = []
  var reportIDs: [UInt32] = []
  var inputs: [Field] = []
  var unbalancedCollections = 0

  var inputBits: Int { inputs.reduce(0) { $0 + $1.bitSize * $1.count } }

  func usages(onPage page: UInt32) -> [UInt32] {
    inputs.filter { $0.usagePage == page }.flatMap(\.usages)
  }

  func count(onPage page: UInt32) -> Int {
    inputs.filter { $0.usagePage == page && $0.flags & 1 == 0 }.reduce(0) { $0 + $1.count }
  }

  enum ParseError: Error {
    case truncated(Int)
    case longItem(Int)
  }

  init(_ bytes: [UInt8]) throws {
    var usagePage: UInt32 = 0
    var reportSize = 0
    var reportCount = 0
    var logicalMin = 0
    var logicalMax = 0
    var usages: [UInt32] = []
    var usageMin: UInt32?
    var depth = 0
    var i = 0
    while i < bytes.count {
      let prefix = bytes[i]
      if prefix == 0xFE { throw ParseError.longItem(i) }
      let size = [0, 1, 2, 4][Int(prefix & 0x03)]
      guard i + size < bytes.count || (i + size == bytes.count - 1 + 1 && size == 0) else {
        throw ParseError.truncated(i)
      }
      guard i + 1 + size <= bytes.count else { throw ParseError.truncated(i) }
      let data = bytes[(i + 1)..<(i + 1 + size)]
      var unsigned: UInt32 = 0
      for (shift, byte) in data.enumerated() { unsigned |= UInt32(byte) << (8 * shift) }
      let signed: Int =
        switch size {
        case 1: Int(Int8(bitPattern: UInt8(unsigned)))
        case 2: Int(Int16(bitPattern: UInt16(unsigned)))
        case 4: Int(Int32(bitPattern: unsigned))
        default: 0
        }
      let type = (prefix >> 2) & 0x03
      let tag = prefix >> 4
      switch (type, tag) {
      case (0, 0x8):  // Input
        if let min = usageMin, usages.count == 1 {
          usages = Array(min...usages[0])
        }
        inputs.append(
          Field(
            usagePage: usagePage, usages: usages, bitSize: reportSize, count: reportCount,
            flags: unsigned, logicalMin: logicalMin, logicalMax: logicalMax))
        usages = []
        usageMin = nil
      case (0, 0xA):  // Collection
        if depth == 0, topUsage == nil {
          topUsagePage = usagePage
          topUsage = usages.first
        }
        collections.append(unsigned)
        depth += 1
        usages = []
      case (0, 0xC):  // End Collection
        depth -= 1
      case (0, _):  // Output / Feature
        usages = []
        usageMin = nil
      case (1, 0x0): usagePage = unsigned
      case (1, 0x1): logicalMin = signed
      case (1, 0x2): logicalMax = size == 1 && logicalMin >= 0 ? Int(unsigned) : signed
      case (1, 0x7): reportSize = Int(unsigned)
      case (1, 0x8): reportIDs.append(unsigned)
      case (1, 0x9): reportCount = Int(unsigned)
      case (2, 0x0): usages.append(unsigned)
      case (2, 0x1): usageMin = unsigned
      case (2, 0x2): usages = [unsigned]  // Usage Maximum, expanded at Input
      default: break
      }
      i += 1 + size
    }
    unbalancedCollections = depth
  }
}
