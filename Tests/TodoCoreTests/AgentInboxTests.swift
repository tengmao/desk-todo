import Foundation
import Testing
import TodoCore

@Suite
struct AgentInboxTests {
    @Test
    func readsFormatsAndClearsAgentInboxItems() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let inboxURL = dir.appendingPathComponent("agent-inbox.json")
        let store = AgentInboxStore(fileURL: inboxURL)
        #expect(try store.readPending().isEmpty)

        let payload = """
        {
          "version": 1,
          "items": [
            {
              "id": "hist-1",
              "project": "desk-todo",
              "title": "补齐初始化引导",
              "notes": "允许新用户扫描历史对话生成初始待办",
              "dueAt": "2026-12-26T18:00:00+08:00",
              "source": "conversation://11111111-2222-3333-4444-555555555555"
            },
            {
              "id": "hist-2",
              "title": "提交报销单"
            }
          ]
        }
        """
        try Data(payload.utf8).write(to: inboxURL)

        let items = try store.readPending()
        #expect(items.count == 2)
        #expect(items[0].taskTitle == "[desk-todo] 补齐初始化引导")
        #expect(items[0].dueAt != nil)
        #expect(items[0].taskNotes == "允许新用户扫描历史对话生成初始待办\n来源：conversation://11111111-2222-3333-4444-555555555555")
        #expect(items[1].taskTitle == "提交报销单")
        #expect(items[1].taskNotes == nil)

        try store.clear()
        #expect(try store.readPending().isEmpty)
    }
}
