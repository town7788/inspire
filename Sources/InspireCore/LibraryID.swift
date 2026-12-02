import Foundation

/// 库级短 ID 生成：首字符标记类型（`G`=标签组、`A`=智能相册），其余为大写字母/数字。
/// 标签组与智能相册共用同一份生成逻辑，避免两处随机串规则漂移。
enum LibraryID {
    static let length = 8

    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    static func make(prefix: Character, excluding existing: Set<String>) -> String {
        while true {
            var chars: [Character] = [prefix]
            while chars.count < length {
                chars.append(alphabet[Int.random(in: 0..<alphabet.count)])
            }
            let candidate = String(chars)
            if !existing.contains(candidate) { return candidate }
        }
    }
}
