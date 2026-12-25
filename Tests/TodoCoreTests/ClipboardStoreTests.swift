import Foundation
import Testing
@testable import TodoCore

@Suite
struct ClipboardStoreTests {
    @Test
    func deduplicatesTextBumpsOrderAndIgnoresBlankStrings() throws {
        let store = try ClipboardStore()
        let t1 = Date(timeIntervalSince1970: 1_765_000_000)
        let t2 = t1.addingTimeInterval(10)
        let t3 = t1.addingTimeInterval(20)

        #expect(try store.recordText("   \n\t  ", at: t1) == nil)
        let first = try #require(try store.recordText("第一条剪贴板", sourceApp: "Chrome", at: t1))
        let second = try #require(try store.recordText("第二条剪贴板", sourceApp: "Xcode", at: t2))
        let bumped = try #require(try store.recordText("第一条剪贴板", sourceApp: "Terminal", at: t3))

        #expect(bumped == first)
        let items = try store.entries()
        #expect(items.map(\.id) == [first, second])
        #expect(items[0].updatedAt == t3)
        #expect(items[0].sourceApp == "Terminal")
    }

    @Test
    func pinningSurvivesPruningAndClearUnpinned() throws {
        let store = try ClipboardStore(maxUnpinnedItems: 2)
        let base = Date(timeIntervalSince1970: 1_765_000_000)

        let pinnedID = try #require(try store.recordText("常驻片段", at: base))
        try store.setPinned(pinnedID, true)
        let oldID = try #require(try store.recordText("旧内容", at: base.addingTimeInterval(1)))
        let midID = try #require(try store.recordText("中间内容", at: base.addingTimeInterval(2)))
        let newID = try #require(try store.recordText("最新内容", at: base.addingTimeInterval(3)))

        let afterPrune = try store.entries()
        #expect(afterPrune.map(\.id) == [pinnedID, newID, midID])
        #expect(!afterPrune.contains(where: { $0.id == oldID }))

        try store.clearUnpinned()
        let afterClear = try store.entries()
        #expect(afterClear.map(\.id) == [pinnedID])
    }

    @Test
    func imageRecordingDeduplicatesAndDeletesFilesOnRemoval() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("clipboard.sqlite3")
        let store = try ClipboardStore(url: dbURL)

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        let id1 = try #require(try store.recordImage(png, sourceApp: "Preview", at: Date(timeIntervalSince1970: 100)))
        let id2 = try #require(try store.recordImage(png, sourceApp: "Preview", at: Date(timeIntervalSince1970: 200)))
        #expect(id1 == id2)

        let entry = try #require(try store.entries().first)
        let fileURL = try #require(store.imageURL(for: entry))
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        try store.delete(id1)
        #expect(try store.entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test
    func imageCapPrunesOldestUnpinnedImagesWhilePreservingPinnedAndText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipboardStore(url: root.appendingPathComponent("clipboard.sqlite3"),
                                       maxUnpinnedItems: 20, maxUnpinnedImages: 2)
        let base = Date(timeIntervalSince1970: 1_765_000_000)

        let textID = try #require(try store.recordText("文字不受图片上限影响", at: base))
        let pinnedImg = try #require(try store.recordImage(Data([1, 2, 3, 1]), at: base.addingTimeInterval(1)))
        try store.setPinned(pinnedImg, true)
        let oldImg = try #require(try store.recordImage(Data([1, 2, 3, 2]), at: base.addingTimeInterval(2)))
        let oldEntry = try #require(try store.entries().first(where: { $0.id == oldImg }))
        let oldURL = try #require(store.imageURL(for: oldEntry))
        #expect(FileManager.default.fileExists(atPath: oldURL.path))

        let midImg = try #require(try store.recordImage(Data([1, 2, 3, 3]), at: base.addingTimeInterval(3)))
        let newImg = try #require(try store.recordImage(Data([1, 2, 3, 4]), at: base.addingTimeInterval(4)))

        let remaining = try store.entries()
        #expect(remaining.map(\.id) == [pinnedImg, newImg, midImg, textID])
        #expect(!FileManager.default.fileExists(atPath: oldURL.path))
    }
}
