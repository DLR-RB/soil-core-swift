import Foundation
import Soil

/**
 A conversion between path components and directory names, used by ``FileStorage``.

 Implementations must follow these rules:
 - The conversion must be reversible: `component(forDirectoryName: directoryName(for: c)) == c`
 - Different components must produce different directory names, also on the file system in use (e.g. if it is case-insensitive)
 - Directory names must be valid on the file system in use

 ``FileStorage`` additionally rejects directory names that can't be used for nodes:
 - Empty names, and names containing `/` or a null character
 - Names starting with `.`, which are reserved for hidden files (e.g. `.DS_Store`, or temporary files)
 - The name of the samples file of the format in use, and the default names `samples.bin` and `samples.txt`
 - Names longer than 255 bytes (UTF-8)

 Components without a valid directory name can't be stored, and the error is reported to the logger of the storage.
 When reading, ``FileStorage`` ignores directories for which the conversion doesn't produce the same name again,
 so that non-canonical names are never mapped to the same component as another directory.

 The library provides the following implementations:
 - ``caseInsensitive``: Escapes all special characters and uppercase letters, which works on all common file systems (default)
 - ``caseSensitive``: Escapes all special characters, but keeps uppercase letters, which requires a case-sensitive file system
 - ``plain``: Uses components as-is, if possible, which gives the most readable names
 */
public protocol DirectoryNaming: Sendable {

    /**
     Convert a path component to a directory name.
     - Parameter component: The path component of a node
     - Returns: The name of the directory for the node, or `nil`, if the component is not supported
     */
    func directoryName(for component: PathComponent) -> String?

    /**
     Convert a directory name back to a path component.
     - Parameter name: The name of a directory in the storage
     - Returns: The path component, or `nil`, if the name was not produced by `directoryName(for:)`
     */
    func component(forDirectoryName name: String) -> PathComponent?
}

extension DirectoryNaming where Self == EscapedDirectoryNaming {

    /**
     Escape special characters and uppercase letters, which works on all common file systems.

     See ``EscapedDirectoryNaming`` for the escaping rules.
     */
    public static var caseInsensitive: Self {
        EscapedDirectoryNaming(escapeUppercaseLetters: true)
    }

    /**
     Escape special characters, but keep uppercase letters.

     This requires a case-sensitive file system, since components differing only in case (e.g. `a` and `A`) would otherwise share the same directory.
     See ``EscapedDirectoryNaming`` for the escaping rules.
     */
    public static var caseSensitive: Self {
        EscapedDirectoryNaming(escapeUppercaseLetters: false)
    }
}

extension DirectoryNaming where Self == PlainDirectoryNaming {

    /**
     Use path components as directory names, if possible.

     See ``PlainDirectoryNaming`` for the supported components.
     */
    public static var plain: Self {
        PlainDirectoryNaming()
    }
}

// MARK: - Escaped

/**
 A directory naming that escapes special characters, so that any path component can be stored.

 Path components are escaped as follows:
 - Lowercase ASCII letters, digits, `-` and `_` are used as-is
 - Uppercase ASCII letters are written as `^` followed by the lowercase letter (to support case-insensitive file systems),
   or used as-is, if `escapeUppercaseLetters` is disabled
 - All other bytes of the UTF-8 representation are percent-encoded (e.g. `.` becomes `%2E`)
 - An empty component is written as `%`

 Since `.` is always escaped, directory names never collide with the samples files, with `.` or `..`, or with hidden files.
 Note that escaping increases the length of the name, and file systems typically limit names to 255 bytes.
 */
public struct EscapedDirectoryNaming: DirectoryNaming {

    /// Indicate if uppercase letters are escaped, or used as-is
    public let escapeUppercaseLetters: Bool

    /**
     Create an escaped directory naming.
     - Parameter escapeUppercaseLetters: Escape uppercase letters (e.g. `^a` for `A`).
       Disable this to get more readable directory names, but only if the file system is case-sensitive,
       since path components differing only in case (e.g. `a` and `A`) would otherwise share the same directory.
     */
    public init(escapeUppercaseLetters: Bool = true) {
        self.escapeUppercaseLetters = escapeUppercaseLetters
    }

    /// The directory name representing an empty path component
    private static let emptyComponent = "%"

    /// The marker preceding an escaped uppercase letter
    private static let uppercaseMarker = UInt8(ascii: "^")

    /// The marker preceding a percent-encoded byte
    private static let percentMarker = UInt8(ascii: "%")

    private static let hexDigits = Array("0123456789ABCDEF".utf8)

    /// The offset between uppercase and lowercase ASCII letters
    private static let caseOffset = UInt8(ascii: "a") - UInt8(ascii: "A")

    public func directoryName(for component: PathComponent) -> String? {
        guard !component.isEmpty else {
            return Self.emptyComponent
        }
        var result: [UInt8] = []
        for byte in component.utf8 {
            if isUnescaped(byte) {
                result.append(byte)
            } else if Self.isUppercase(byte) {
                result.append(Self.uppercaseMarker)
                result.append(byte + Self.caseOffset)
            } else {
                result.append(Self.percentMarker)
                result.append(Self.hexDigits[Int(byte >> 4)])
                result.append(Self.hexDigits[Int(byte & 0x0F)])
            }
        }
        return String(decoding: result, as: UTF8.self)
    }

    public func component(forDirectoryName name: String) -> PathComponent? {
        guard name != Self.emptyComponent else {
            return ""
        }
        let bytes = Array(name.utf8)
        var result: [UInt8] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if isUnescaped(byte) {
                result.append(byte)
                index += 1
            } else if byte == Self.uppercaseMarker {
                guard index + 1 < bytes.count, Self.isLowercase(bytes[index + 1]) else {
                    return nil
                }
                result.append(bytes[index + 1] - Self.caseOffset)
                index += 2
            } else if byte == Self.percentMarker {
                guard index + 2 < bytes.count,
                      let high = Self.hexValue(bytes[index + 1]),
                      let low = Self.hexValue(bytes[index + 2]) else {
                    return nil
                }
                result.append(high << 4 | low)
                index += 3
            } else {
                return nil
            }
        }
        // Reject names that don't decode to valid UTF-8
        guard let component = String(bytes: result, encoding: .utf8) else {
            return nil
        }
        // Reject non-canonical names (e.g. `%61` for `a`, or `^a` if uppercase letters are not escaped)
        guard directoryName(for: component) == name else {
            return nil
        }
        return component
    }

    /// Check if a byte can be used without escaping
    private func isUnescaped(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
            return true
        case UInt8(ascii: "A")...UInt8(ascii: "Z"):
            return !escapeUppercaseLetters
        default:
            return false
        }
    }

    /// Check if a byte is an uppercase ASCII letter
    private static func isUppercase(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
    }

    /// Check if a byte is a lowercase ASCII letter
    private static func isLowercase(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
    }

    /// The value of an (uppercase) hex digit
    private static func hexValue(_ byte: UInt8) -> UInt8? {
        hexDigits.firstIndex(of: byte).map(UInt8.init)
    }
}

// MARK: - Plain

/**
 A directory naming that uses path components as directory names without changes.

 This produces the most readable directory names, but only supports components that are valid directory names:
 Components must not be empty, must not start with `.`, must not contain `/` or null characters,
 and must not be the name of a samples file (`samples.bin` or `samples.txt`).
 Other components are rejected by ``FileStorage``, and the error is reported to the logger.

 - Note: On case-insensitive file systems, components differing only in case (e.g. `a` and `A`) share the same directory.
   Similarly, file systems which normalize Unicode names (e.g. HFS+) may return different names than the stored components.
   Use this naming only if all components are known to be compatible with the file system.
 */
public struct PlainDirectoryNaming: DirectoryNaming {

    /// Create a plain directory naming
    public init() { }

    public func directoryName(for component: PathComponent) -> String? {
        component
    }

    public func component(forDirectoryName name: String) -> PathComponent? {
        name
    }
}
