// From the repository root on macOS:
// bench=$(mktemp -d)
// src=Sources/Napoleon/Windows/PinyinTransformer.swift
// git show 2bb7c3b:"$src" > "$bench/original.swift"
// xcrun swiftc -O "$bench/original.swift" Tests/Performance/Pinyin/main.swift -o "$bench/before"
// xcrun swiftc -O "$src" Tests/Performance/Pinyin/main.swift -o "$bench/after"
// "$bench/before" && "$bench/after"

import Foundation

let apps = ["访达", "备忘录", "Safari", "Xcode", "Terminal", "Mail"]
let titles = ["下载", "项目进度记录", "Release notes", "设置页面的交互与性能", "git status", "收件箱"]
let names = (0..<24).flatMap { index in
    [apps[index % apps.count], "\(titles[index % titles.count]) \(index)"]
}

func convert(_ names: [String]) -> Int {
    var size = 0
    for name in names {
        size += PinyinTransformer.pinyin(for: name)?.utf8.count ?? 0
    }
    return size
}

// Fixture preparation stays outside each timed batch. Each scan converts the app name and
// title for 24 windows, matching WindowEnumerator's two calls per window.
func measure(_ label: String, batch: (Int) -> [[String]]) {
    var samples: [UInt64] = []
    var checksum = 0
    for index in 0..<11 {
        let scans = batch(index)
        let start = DispatchTime.now().uptimeNanoseconds
        for scan in scans { checksum += convert(scan) }
        samples.append((DispatchTime.now().uptimeNanoseconds - start) / UInt64(scans.count))
    }
    print("\(label): \(samples.sorted()[samples.count / 2]) ns/scan, checksum \(checksum)")
}

let start = DispatchTime.now().uptimeNanoseconds
let initialChecksum = convert(names)
print("First scan: \(DispatchTime.now().uptimeNanoseconds - start) ns, checksum \(initialChecksum)")
measure("Unchanged titles") { _ in Array(repeating: names, count: 100) }
measure("One new Chinese title") { batch in
    (0..<100).map { refresh in
        var changed = names
        changed[3] = "实时协作文档 \(batch * 100 + refresh)"
        return changed
    }
}
