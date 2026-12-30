import SwiftUI
import MacVitalKit

struct SettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppSettings.self) private var settings

    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("通用", systemImage: "gearshape") }
            AdvisorSettings()
                .tabItem { Label("AI 判定", systemImage: "sparkles") }
            ScanSettings()
                .tabItem { Label("扫描", systemImage: "magnifyingglass") }
            SafetySettings()
                .tabItem { Label("安全", systemImage: "shield") }
        }
        // No padding of its own: a grouped form already insets itself the
        // way System Settings does, and an extra 20pt made every tab look
        // like a card floating in a box.
        .frame(width: 540, height: 480)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Form {
            Section {
                Picker("外观", selection: Bindable(settings).appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbolName).tag(mode)
                    }
                }
                .pickerStyle(.inline)
            } footer: {
                Text("默认跟随系统的浅色/深色设置。这里的选择只影响 PureMark 自己。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("关闭窗口后继续在后台运行", isOn: Bindable(settings).keepRunningInBackground)
            } header: {
                Text("后台")
            } footer: {
                Text("开启后关闭窗口不退出 App，菜单栏网速、屏幕画笔和隔离区到期清扫继续工作。点 Dock 图标或菜单栏的「打开 PureMark」可以随时把窗口叫回来，⌘Q 仍然是退出。关闭后恢复成关窗即退出。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("在菜单栏显示网速", isOn: Bindable(settings).showMenuBarSpeed)
                    .onChange(of: settings.showMenuBarSpeed) { _, _ in
                        environment.applyMenuBarSpeedSetting()
                    }
                Toggle("在菜单栏显示快捷工具", isOn: Bindable(settings).showMenuBarPen)
                    .onChange(of: settings.showMenuBarPen) { _, _ in
                        environment.applyMenuBarPenSetting()
                    }
            } header: {
                Text("菜单栏")
            } footer: {
                Text("网速每秒读取一次网卡计数器，点开还能看到可用空间和隔离区占用。快捷工具包含截图和屏幕画笔；画笔开启后按 esc 退出。两者关闭后都不再占用资源。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Advisor

struct AdvisorSettings: View {
    @Environment(AppSettings.self) private var settings
    @State private var apiKeyDraft: String = ""
    @State private var apiKeyMessage: String?
    @State private var apiKeyIsError = false
    @State private var localReachable: Bool?

    var body: some View {
        Form {
            Section {
                Picker("判定方式", selection: Bindable(settings).advisorMode) {
                    ForEach(AdvisorMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                Text(settings.advisorMode.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("解释与归因")
            } footer: {
                Text("无论选哪一种，模型都只负责解释、归因和排序。是否允许删除始终由内置的确定性规则引擎判定。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if settings.advisorMode == .local {
                Section("本地模型") {
                    TextField("地址", text: Bindable(settings).localModelEndpoint)
                    TextField("模型名", text: Bindable(settings).localModelName)
                    HStack {
                        Button("测试连接") { Task { await testLocal() } }
                        if let localReachable {
                            Label(
                                localReachable ? "可以连接" : "连接失败",
                                systemImage: localReachable ? "checkmark.circle" : "xmark.circle"
                            )
                            .foregroundStyle(localReachable ? .green : .red)
                            .font(.caption)
                        }
                    }
                    Text("地址必须指向 127.0.0.1。指向其他主机会被直接拒绝，以免把文件路径发到本机之外。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if settings.advisorMode == .cloud {
                Section("Anthropic API") {
                    TextField("模型名", text: Bindable(settings).cloudModelName)
                    SecureField("API Key", text: $apiKeyDraft, prompt: Text(settings.hasCloudKey ? "已保存（留空则不修改）" : "sk-ant-..."))
                    HStack {
                        Button("保存") {
                            saveCloudKey()
                        }
                        .disabled(apiKeyDraft.isEmpty)
                        Button("清除", role: .destructive) {
                            clearCloudKey()
                        }
                        .disabled(!settings.hasCloudKey)
                        if let apiKeyMessage {
                            Label(
                                apiKeyMessage,
                                systemImage: apiKeyIsError ? "exclamationmark.triangle.fill" : "checkmark.circle"
                            )
                            .foregroundStyle(apiKeyIsError ? .red : .green)
                            .font(.caption)
                        }
                    }
                    Text("Key 保存在系统钥匙串，不会写入配置文件。发送到云端的只有脱敏后的元数据：路径中的用户名会替换为 <user>，文件内容不会上传。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func saveCloudKey() {
        do {
            try settings.setCloudKey(apiKeyDraft)
            apiKeyDraft = ""
            apiKeyIsError = false
            apiKeyMessage = "已保存到钥匙串"
        } catch {
            apiKeyIsError = true
            apiKeyMessage = error.localizedDescription
        }
    }

    private func clearCloudKey() {
        do {
            try settings.setCloudKey(nil)
            apiKeyDraft = ""
            apiKeyIsError = false
            apiKeyMessage = "已清除"
        } catch {
            apiKeyIsError = true
            apiKeyMessage = error.localizedDescription
        }
    }

    private func testLocal() async {
        guard let url = URL(string: settings.localModelEndpoint) else {
            localReachable = false
            return
        }
        let advisor = LocalModelAdvisor(configuration: .init(endpoint: url, model: settings.localModelName))
        localReachable = await advisor.ping()
    }
}

// MARK: - Scan

struct ScanSettings: View {
    @Environment(AppSettings.self) private var settings
    @State private var rootsDraft: String = ""

    var body: some View {
        Form {
            Section("项目目录") {
                TextEditor(text: $rootsDraft)
                    .font(.callout.monospaced())
                    .frame(height: 110)
                HStack {
                    Button("保存") {
                        settings.projectRoots = rootsDraft
                            .split(separator: "\n")
                            .map { String($0).trimmingCharacters(in: .whitespaces) }
                    }
                    Button("恢复默认") {
                        settings.projectRoots = []
                        rootsDraft = ScanOptions().projectRoots.joined(separator: "\n")
                    }
                }
                Text("每行一个目录。PureMark 只在这些目录下搜索 node_modules、Pods、target 等构建产物。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("阈值") {
                Stepper(
                    "大文件阈值：\(settings.largeFileThresholdMB) MB",
                    value: Bindable(settings).largeFileThresholdMB,
                    in: 50...4096,
                    step: 50
                )
                Stepper(
                    "项目搜索深度：\(settings.projectSearchDepth) 层",
                    value: Bindable(settings).projectSearchDepth,
                    in: 2...8
                )
            }
        }
        .formStyle(.grouped)
        .onAppear { rootsDraft = settings.projectRoots.joined(separator: "\n") }
    }
}

// MARK: - Safety

struct SafetySettings: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Form {
            Section("隔离区") {
                Stepper(
                    "保留天数：\(settings.retentionDays) 天",
                    value: Bindable(settings).retentionDays,
                    in: 1...30
                )
                Text("移入隔离区的文件在保留期内随时可以还原，到期后才真正删除。改动只影响之后的清理操作。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("当前占用", value: ByteFormat.string(environment.quarantineBytes))
            }

            Section("特权助手") {
                LabeledContent("状态", value: environment.helperStatus.summary)
                HStack {
                    Button("安装") { environment.installHelper() }
                        .disabled(
                            environment.helperStatus == .enabled
                                || environment.helperStatus == .unsupported
                                || environment.helperStatus == .notFound
                        )
                    Button("卸载", role: .destructive) {
                        Task { await environment.removeHelper() }
                    }
                    .disabled(
                        environment.helperStatus == .notRegistered
                            || environment.helperStatus == .unsupported
                    )
                    Button("刷新状态") { environment.refreshHelperStatus() }
                }
                if let helperError = environment.helperErrorMessage {
                    Label(helperError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("主程序永远以普通用户身份运行。只有清理 /Library 下的系统级残留、/private/var/db/receipts 安装回执或安装器写入的 /Applications 应用（uninstall.rootAppBundle）时才会调用助手，且助手会用同一套规则再校验一遍路径。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("权限") {
                LabeledContent("完整磁盘访问") {
                    stateLabel(environment.permissions.fullDiskAccess)
                }
                LabeledContent("屏幕录制") {
                    stateLabel(environment.permissions.screenRecording, unknown: "检测中…")
                }
                HStack {
                    Button("完整磁盘访问…") { environment.permissions.openSystemSettings() }
                    Button("屏幕录制…") { environment.permissions.openScreenRecordingSettings() }
                }
                if environment.permissions.grantsExpireOnRebuild {
                    Text("这是 ad-hoc 签名的本地构建，授权绑在可执行文件的哈希上，重新编译即失效。用 make build-selfsigned 换成证书签名后就不用每次重新授权。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            environment.permissions.refresh()
            Task { await environment.permissions.refreshScreenRecording() }
        }
    }

    @ViewBuilder
    private func stateLabel(_ state: PermissionsCoordinator.State, unknown: String = "未知") -> some View {
        switch state {
        case .granted: Label("已授权", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .denied: Label("未授权", systemImage: "xmark.circle").foregroundStyle(.orange)
        case .unknown: Text(unknown)
        }
    }
}
