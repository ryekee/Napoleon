import Foundation
import os

/// 中文（含日韩汉字）标题 → 拼音，供窗口搜索按拼音匹配。用系统 `CFStringTransform`：
/// 先 `kCFStringTransformMandarinLatin` 把汉字转成带声调拼音（音节间空格分隔），
/// 再 `kCFStringTransformStripDiacritics` 去声调。缓存原分词和连续汉字的连写别名。
///
/// 输入不含任何汉字（CJK 统一表意文字及其扩展区）时直接返回 nil——纯英文/数字标题
/// 没必要额外存一份拼音，`WindowInfo.pinyinTitle` 留空即可。
enum PinyinTransformer {
    // App names repeat within a scan, and unchanged titles repeat on the next scan.
    // Key by exact UTF-8 so even canonically equivalent titles retain their own result.
    // Bound the retained UTF-8 payload separately from the number of dictionary entries.
    private struct Cache {
        var current: [Data: String] = [:]
        var previous: [Data: String] = [:]
        var bytes = 0

        subscript(key: Data) -> String? { current[key] ?? previous[key] }

        mutating func insert(_ value: String, for key: Data) {
            let limit = 256 * 1024
            let cost = key.count + value.utf8.count
            guard cost <= limit, self[key] == nil else { return }
            if current.count >= 256 || bytes + cost > limit {
                previous = current
                current = [:]
                bytes = 0
            }
            current[key] = value
            bytes += cost
        }
    }

    private static let cache = OSAllocatedUnfairLock(initialState: Cache())

    static func pinyin(for text: String) -> String? {
        guard text.unicodeScalars.contains(where: isHan) else { return nil }

        let key = Data(text.utf8)
        if let cached = cache.withLock({ $0[key] }) { return cached }

        guard let spaced = transliterate(text) else { return nil }
        // 只合并连续汉字。直接删除整个标题里的空格会让 “New York 购物” 匹配 newyork。
        let runs = text.unicodeScalars.split(whereSeparator: { !isHan($0) })
        let compact: [String]
        if runs.count == 1, runs[0].count > 1,
           text.unicodeScalars.allSatisfy({ isHan($0) || !$0.properties.isAlphabetic }) {
            // 纯汉字或附带序号、标点时，原转换结果里的字母全部来自同一段汉字。
            compact = [spaced.filter(\.isLetter)]
        } else {
            compact = runs.filter { $0.count > 1 }.compactMap {
                transliterate(String($0))?.filter { $0 != " " }
            }
        }
        let result = ([spaced] + compact).joined(separator: "\n")
        cache.withLock { $0.insert(result, for: key) }
        return result
    }

    private static func transliterate(_ text: String) -> String? {
        let mutable = NSMutableString(string: text)
        var range = CFRangeMake(0, CFStringGetLength(mutable))
        guard CFStringTransform(mutable, &range, kCFStringTransformMandarinLatin, false) else { return nil }

        range = CFRangeMake(0, CFStringGetLength(mutable))
        CFStringTransform(mutable, &range, kCFStringTransformStripDiacritics, false)

        let result = (mutable as String).lowercased()
        return result.isEmpty ? nil : result
    }

    /// 粗粒度判断：字符串里是否含有汉字。只覆盖常见/扩展 A/兼容/扩展 B 区——够用于
    /// “要不要跑一遍拼音转换”这个判断，不追求覆盖全部生僻扩展区。
    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x2A6DF:
            return true
        default:
            return false
        }
    }
}
