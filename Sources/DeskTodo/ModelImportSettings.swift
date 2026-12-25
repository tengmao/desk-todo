import Foundation
import Security
import SwiftUI
import TodoCore

enum ModelPreferences {
    private static let defaultBaseURL = "https://api.openai.com/v1/"
    private static let defaultModel = "gpt-4o-mini"

    static var baseURL: String {
        UserDefaults.standard.string(forKey: "modelImportBaseURL")
            ?? ProcessInfo.processInfo.environment["OPENAI_BASE_URL"] ?? defaultBaseURL
    }

    static var model: String {
        UserDefaults.standard.string(forKey: "modelImportName")
            ?? ProcessInfo.processInfo.environment["MODEL_NAME"] ?? defaultModel
    }

    static func configuration() throws -> ModelImportConfiguration {
        try ModelImportConfiguration(baseURL: baseURL, model: model)
    }

    static func apiKey(for configuration: ModelImportConfiguration) throws -> String {
        let env = ProcessInfo.processInfo.environment
        if let base = env["OPENAI_BASE_URL"],
           let inherited = try? ModelImportConfiguration(baseURL: base, model: configuration.model),
           inherited.baseURL == configuration.baseURL,
           let key = env["OPENAI_API_KEY"], !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return key
        }
        var query = keychainQuery(for: configuration)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { throw ModelImportError.missingKey }
        guard status == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8) else { throw KeychainError(status: status) }
        return key
    }

    static func save(_ configuration: ModelImportConfiguration, key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            guard !key.contains(where: \.isNewline) else { throw ModelImportError.missingKey }
            let query = keychainQuery(for: configuration)
            let value = Data(key.utf8)
            var newItem = query
            newItem[kSecValueData as String] = value
            let status = SecItemAdd(newItem as CFDictionary, nil)
            if status == errSecDuplicateItem {
                let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
                guard updated == errSecSuccess else { throw KeychainError(status: updated) }
            } else if status != errSecSuccess {
                throw KeychainError(status: status)
            }
        }
        UserDefaults.standard.set(configuration.baseURL.absoluteString, forKey: "modelImportBaseURL")
        UserDefaults.standard.set(configuration.model, forKey: "modelImportName")
    }

    private static func keychainQuery(for configuration: ModelImportConfiguration) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.maoteng.desktodo.model-import",
            kSecAttrAccount as String: configuration.baseURL.absoluteString,
            kSecAttrSynchronizable as String: false
        ]
    }

    private struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "无法访问 macOS 钥匙串（\(status)）。" }
    }
}

struct ModelImportSettings: View {
    let finish: () -> Void
    @ViewState private var baseURL: String = ModelPreferences.baseURL
    @ViewState private var model: String = ModelPreferences.model
    @ViewState private var apiKey: String = ""
    @ViewState private var error: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("模型配置")
                .font(.system(size: 17, weight: .semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text("API 地址")
                TextField("HTTPS 接口地址", text: $baseURL)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("模型名")
                TextField("模型名称", text: $model)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("API 密钥")
                SecureField("留空保留该地址的已存密钥", text: $apiKey)
            }
            .textFieldStyle(.roundedBorder)
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", action: finish)
                Button("保存") {
                    do {
                        let configuration = try ModelImportConfiguration(baseURL: baseURL, model: model)
                        try ModelPreferences.save(configuration, key: apiKey)
                        apiKey = ""
                        finish()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 330)
        .background(NotePalette.paper)
        .foregroundStyle(NotePalette.ink)
        .tint(NotePalette.green)
    }
}
