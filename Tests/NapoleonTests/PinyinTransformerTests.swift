import Testing
import NapoleonCore
@testable import Napoleon

// `CFStringTransform` (kCFStringTransformMandarinLatin then kCFStringTransformStripDiacritics) is a
// system API — no need to fake it, this exercises the real transform.
@Suite struct PinyinTransformerTests {
    @Test func searchesRealAppAndTitlePinyinWithoutJoiningWordsOrFields() {
        let name = "访达"
        let title = "GitHub Issues 购物清单"
        let window = WindowInfo(
            id: 1, pid: 1, appName: name, appBundleID: nil, title: title,
            pinyinAppName: PinyinTransformer.pinyin(for: name),
            pinyinTitle: PinyinTransformer.pinyin(for: title)
        )
        for query in ["", "g", "gou", "gouw", "gouwu", "GOUWU", "gou wu", "wuqing", "fangda", "fang da"] {
            #expect(WindowFilter.search([window], query: query) == [window])
        }
        for query in ["gouwu", "gou wu", "fangda"] {
            #expect(WindowFilter.search([window], query: query, includePinyin: false).isEmpty)
        }
        for query in ["购物", "github issues"] {
            #expect(WindowFilter.search([window], query: query, includePinyin: false) == [window])
        }
        for query in ["githubissues", "dagithub", "danfang", "gouwudan"] {
            #expect(WindowFilter.search([window], query: query).isEmpty)
        }
    }

    @Test func searchesAnEntireHanTitleAndStopsAtPunctuation() {
        let windows = ["购物清单", "购物-清单"].enumerated().map { index, title in
            WindowInfo(id: UInt32(index + 1), pid: 1, appName: "Notes", appBundleID: nil,
                       title: title, pinyinTitle: PinyinTransformer.pinyin(for: title))
        }
        #expect(WindowFilter.search(windows, query: "gouwuqingdan") == [windows[0]])
        #expect(WindowFilter.search(windows, query: "qingdan") == windows)
    }

    @Test func chineseTitleProducesLowercasePinyinContainingExpectedSyllables() throws {
        let result = PinyinTransformer.pinyin(for: "购物清单")

        let pinyin = try #require(result)
        #expect(pinyin == pinyin.lowercased())
        #expect(pinyin.contains("gou"))
        #expect(pinyin.contains("wu"))
        #expect(pinyin.contains("qing"))
        #expect(pinyin.contains("dan"))
    }

    @Test func nonChineseTextReturnsNil() {
        #expect(PinyinTransformer.pinyin(for: "Safari") == nil)
    }

    @Test func localizedFinderNameProducesSearchableInitial() throws {
        let result = try #require(PinyinTransformer.pinyin(for: "访达"))
        #expect(result.contains("fang"))
        #expect(result.hasPrefix("f"))
    }

    @Test func changingTitlesRemainSearchableAcrossCacheRotations() async {
        // AX title changes and background enumeration can convert titles concurrently.
        await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    for row in 0..<160 {
                        let index = row * 4 + worker
                        let result = PinyinTransformer.pinyin(for: "窗口 \(index)")
                        guard result == "chuang kou \(index)\nchuangkou" else { return false }
                    }
                    return true
                }
            }
            for await matches in group { #expect(matches) }
        }
        #expect(PinyinTransformer.pinyin(for: "窗口 0") == "chuang kou 0\nchuangkou")
    }
}
