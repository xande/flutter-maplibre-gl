import Foundation
import MapLibre

/// A reply that breaks rule `rule` of `doc/custom-geometry-reply.md`.
struct MalformedReplyError: Error, CustomStringConvertible {
    let rule: Int
    let message: String

    var description: String { "rule \(rule): \(message)" }
}

/// A feature of a custom geometry reply, before it becomes a MapLibre shape.
struct CustomGeometryFeature {
    enum Geometry {
        /// Each polygon is its outer ring, then its inner rings.
        case polygons([[[CLLocationCoordinate2D]]])
        case lines([[CLLocationCoordinate2D]])
    }

    let geometry: Geometry
    /// A string, or an NSNumber made from an Int64, a Double or a Bool.
    let properties: [String: Any]

    /// The MapLibre feature: a polygon for one outer ring, a multipolygon for
    /// several, a polyline for one line and a multipolyline for several.
    func shape() -> MLNShape & MLNFeature {
        let feature: MLNShape & MLNFeature
        switch geometry {
        case let .polygons(polygons):
            if polygons.count == 1 {
                feature = Self.polygonFeature(polygons[0])
            } else {
                feature = MLNMultiPolygonFeature(polygons: polygons.map(Self.polygon))
            }
        case let .lines(lines):
            if lines.count == 1 {
                feature = Self.polylineFeature(lines[0])
            } else {
                feature = MLNMultiPolylineFeature(polylines: lines.map(Self.polyline))
            }
        }
        feature.attributes = properties
        return feature
    }

    private static func polygon(_ rings: [[CLLocationCoordinate2D]]) -> MLNPolygon {
        let interiors = rings.dropFirst().map { ring in
            ring.withUnsafeBufferPointer { MLNPolygon(coordinates: $0.baseAddress!, count: UInt($0.count)) }
        }
        return rings[0].withUnsafeBufferPointer {
            MLNPolygon(coordinates: $0.baseAddress!, count: UInt($0.count), interiorPolygons: interiors)
        }
    }

    private static func polygonFeature(_ rings: [[CLLocationCoordinate2D]]) -> MLNPolygonFeature {
        let interiors = rings.dropFirst().map { ring in
            ring.withUnsafeBufferPointer { MLNPolygon(coordinates: $0.baseAddress!, count: UInt($0.count)) }
        }
        return rings[0].withUnsafeBufferPointer {
            MLNPolygonFeature(coordinates: $0.baseAddress!, count: UInt($0.count), interiorPolygons: interiors)
        }
    }

    private static func polyline(_ points: [CLLocationCoordinate2D]) -> MLNPolyline {
        points.withUnsafeBufferPointer { MLNPolyline(coordinates: $0.baseAddress!, count: UInt($0.count)) }
    }

    private static func polylineFeature(_ points: [CLLocationCoordinate2D]) -> MLNPolylineFeature {
        points.withUnsafeBufferPointer { MLNPolylineFeature(coordinates: $0.baseAddress!, count: UInt($0.count)) }
    }
}

/// Reads a custom geometry reply, version 1 of `doc/custom-geometry-reply.md`.
///
/// The whole reply is checked before any feature is returned, so a malformed
/// reply gives no features at all. The checks run in the same order as the
/// Android reader's, so a reply that breaks several rules is reported under
/// the same one.
enum CustomGeometryReply {
    private static let magic: [UInt8] = [0x4D, 0x4C, 0x43, 0x47]
    private static let version = 1

    private static let kindOuter = 1
    private static let kindInner = 2
    private static let kindLine = 3

    private static let typeString = 1
    private static let typeDouble = 2
    private static let typeInt = 3
    private static let typeBool = 4

    // The fewest bytes each element can take, to check a count before
    // anything is allocated for it (rule 2).
    private static let minFeature = 2 + 4 // no attribute, the ring count
    private static let minAttribute = 2 + 1 + 1 + 1 // 1-byte key, a boolean
    private static let minRing = 1 + 4
    private static let point = 16

    /// The features of `data`, or `MalformedReplyError`.
    static func read(_ data: Data) throws -> [CustomGeometryFeature] {
        var r = Reader(bytes: [UInt8](data))
        try r.need(magic.count + 1 + 4, rule: 1, "the reply is shorter than its header")
        for b in magic where r.byte() != b {
            throw MalformedReplyError(rule: 1, message: "the reply does not start with MLCG")
        }
        let v = try r.u8()
        if v != version { throw MalformedReplyError(rule: 1, message: "unknown version \(v)") }
        let count = try r.count(minFeature, "featureCount")
        var features: [CustomGeometryFeature] = []
        features.reserveCapacity(count)
        for _ in 0 ..< count { features.append(try r.feature()) }
        if r.remaining > 0 {
            throw MalformedReplyError(rule: 1, message: "\(r.remaining) bytes follow the last feature")
        }
        return features
    }

    private struct Reader {
        let bytes: [UInt8]
        var position = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        var remaining: Int { bytes.count - position }

        func need(_ n: Int, rule: Int, _ what: @autoclosure () -> String) throws {
            if n < 0 || n > remaining { throw MalformedReplyError(rule: rule, message: what()) }
        }

        /// The next byte; the caller has checked it is there.
        mutating func byte() -> UInt8 {
            defer { position += 1 }
            return bytes[position]
        }

        /// The next `n` bytes as a little-endian unsigned integer; checked.
        private mutating func little(_ n: Int) throws -> UInt64 {
            try need(n, rule: 2, "the reply ends inside a value")
            var value: UInt64 = 0
            for i in 0 ..< n { value |= UInt64(bytes[position + i]) << (8 * UInt64(i)) }
            position += n
            return value
        }

        mutating func u8() throws -> Int { Int(try little(1)) }
        mutating func u16() throws -> Int { Int(try little(2)) }
        mutating func u32() throws -> Int { Int(try little(4)) }
        mutating func i64() throws -> Int64 { Int64(bitPattern: try little(8)) }
        mutating func f64() throws -> Double { Double(bitPattern: try little(8)) }

        /// A u32 count of elements of at least `minSize` bytes each, checked against the bytes left.
        mutating func count(_ minSize: Int, _ what: String) throws -> Int {
            let n = try u32()
            try need(n * minSize, rule: 2, "\(what) \(n) does not fit in the \(remaining) bytes left")
            return n
        }

        mutating func utf8(_ length: Int, _ what: String) throws -> String {
            try need(length, rule: 2, "\(what) of \(length) bytes does not fit in the \(remaining) bytes left")
            let slice = bytes[position ..< position + length]
            position += length
            var scalars = String.UnicodeScalarView()
            var iterator = slice.makeIterator()
            var decoder = UTF8()
            while true {
                switch decoder.decode(&iterator) {
                case let .scalarValue(scalar): scalars.append(scalar)
                case .emptyInput: return String(scalars)
                case .error: throw MalformedReplyError(rule: 3, message: "\(what) is not valid UTF-8")
                }
            }
        }

        mutating func feature() throws -> CustomGeometryFeature {
            let attributeCount = try u16()
            try need(attributeCount * CustomGeometryReply.minAttribute, rule: 2,
                     "attributeCount \(attributeCount) does not fit")
            var properties: [String: Any] = [:]
            for _ in 0 ..< attributeCount { try attribute(&properties) }
            let ringCount = try count(CustomGeometryReply.minRing, "ringCount")
            if ringCount == 0 { throw MalformedReplyError(rule: 4, message: "a feature has no rings") }
            var polygons: [[[CLLocationCoordinate2D]]] = []
            var lines: [[CLLocationCoordinate2D]] = []
            for _ in 0 ..< ringCount {
                let kind = try u8()
                let points = try ring(kind)
                switch kind {
                case CustomGeometryReply.kindOuter:
                    if !lines.isEmpty { throw MalformedReplyError(rule: 4, message: "a feature mixes lines and rings") }
                    polygons.append([points])
                case CustomGeometryReply.kindInner:
                    if !lines.isEmpty { throw MalformedReplyError(rule: 4, message: "a feature mixes lines and rings") }
                    if polygons.isEmpty {
                        throw MalformedReplyError(rule: 4, message: "an inner ring comes before any outer ring")
                    }
                    polygons[polygons.count - 1].append(points)
                default:
                    if !polygons.isEmpty {
                        throw MalformedReplyError(rule: 4, message: "a feature mixes lines and rings")
                    }
                    lines.append(points)
                }
            }
            return CustomGeometryFeature(
                geometry: polygons.isEmpty ? .lines(lines) : .polygons(polygons),
                properties: properties
            )
        }

        mutating func attribute(_ properties: inout [String: Any]) throws {
            let keyLength = try u16()
            if keyLength == 0 { throw MalformedReplyError(rule: 3, message: "an attribute key is empty") }
            let key = try utf8(keyLength, "an attribute key")
            // Swift compares strings by canonical equivalence, so the same
            // text in two spellings is the same key, as the format says.
            if properties[key] != nil {
                throw MalformedReplyError(rule: 3, message: "the attribute key '\(key)' comes twice")
            }
            switch try u8() {
            case CustomGeometryReply.typeString:
                let length = try u32()
                properties[key] = try utf8(length, "the value of '\(key)'")
            case CustomGeometryReply.typeDouble:
                let value = try f64()
                if !value.isFinite {
                    throw MalformedReplyError(rule: 3, message: "the value of '\(key)' is not finite")
                }
                properties[key] = NSNumber(value: value)
            case CustomGeometryReply.typeInt:
                properties[key] = NSNumber(value: try i64())
            case CustomGeometryReply.typeBool:
                switch try u8() {
                case 0: properties[key] = NSNumber(value: false)
                case 1: properties[key] = NSNumber(value: true)
                default: throw MalformedReplyError(rule: 3, message: "the boolean '\(key)' is neither 0 nor 1")
                }
            case let type:
                throw MalformedReplyError(rule: 3, message: "the attribute '\(key)' has the unknown type \(type)")
            }
        }

        mutating func ring(_ kind: Int) throws -> [CLLocationCoordinate2D] {
            if kind != CustomGeometryReply.kindOuter, kind != CustomGeometryReply.kindInner,
               kind != CustomGeometryReply.kindLine
            {
                throw MalformedReplyError(rule: 4, message: "unknown ring kind \(kind)")
            }
            let n = try count(CustomGeometryReply.point, "pointCount")
            var points: [CLLocationCoordinate2D] = []
            points.reserveCapacity(n)
            for _ in 0 ..< n {
                let lon = try f64()
                let lat = try f64()
                if !lon.isFinite || !lat.isFinite || lat < -90 || lat > 90 || lon < -360 || lon > 360 {
                    throw MalformedReplyError(rule: 6, message: "the point (\(lon), \(lat)) is out of range")
                }
                points.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
            if kind == CustomGeometryReply.kindLine {
                if n < 2 { throw MalformedReplyError(rule: 5, message: "a line has \(n) points") }
            } else {
                if n < 4 { throw MalformedReplyError(rule: 5, message: "a ring has \(n) points") }
                if points[0].latitude != points[n - 1].latitude || points[0].longitude != points[n - 1].longitude {
                    throw MalformedReplyError(rule: 5, message: "a ring is not closed")
                }
            }
            return points
        }
    }
}
