import SwiftUI

/// "通用" category (design guide §34): preferences that only affect this app,
/// and the developer tools that send nothing to a board.
struct ApplicationSettingsView: View {
    @Environment(BootLoaderModel.self) private var bootLoader
    @AppStorage(AppSettingsKey.showBoardPhoto) private var showBoardPhoto = true
    @AppStorage(AppSettingsKey.hapticsEnabled) private var hapticsEnabled = true
    @AppStorage(AppSettingsKey.keepScreenAwake) private var keepScreenAwake = false
    @AppStorage(AppSettingsKey.restoreLastTab) private var restoreLastTab = false
    #if DEBUG
    @AppStorage("bootMinimumDisplay") private var bootMinimumDisplay = 0.0
    #endif
    @State private var language = AppLanguage.saved

    var body: some View {
        Form {
            Group {
                Section {
                    Toggle(isOn: $showBoardPhoto) {
                        Label("显示面板照片", systemImage: "photo")
                    }
                } header: {
                    Text("显示").smallSectionHeading()
                } footer: {
                    Text("在预览的 LED 点阵后面显示璃奈板的照片。")
                }

                Section {
                    Toggle(isOn: $hapticsEnabled) {
                        Label("触感反馈", systemImage: "hand.tap")
                    }
                    Toggle(isOn: $keepScreenAwake) {
                        Label("控制时保持屏幕常亮", systemImage: "sun.max")
                    }
                    Toggle(isOn: $restoreLastTab) {
                        Label("记住上次的标签页", systemImage: "square.on.square")
                    }
                } header: {
                    Text("行为").smallSectionHeading()
                } footer: {
                    Text("这些选项只影响这台设备上的 App，不会发送到璃奈板。")
                }

                Section {
                    Picker(selection: $language) {
                        ForEach(AppLanguage.allCases) { option in
                            if let name = option.nativeName {
                                Text(verbatim: name).tag(option)
                            } else {
                                Text("跟随系统").tag(option)
                            }
                        }
                    } label: {
                        Label("语言", systemImage: "globe")
                    }
                    .onChange(of: language) { _, newValue in newValue.save() }
                } header: {
                    Text("语言").smallSectionHeading()
                } footer: {
                    if language.needsRelaunch {
                        Text("重新打开应用后将切换为所选语言。")
                    } else {
                        Text("App 界面使用的语言。")
                    }
                }

                developerSection
            }
            .rinaTranslucentRows()
        }
        .listSectionSpacing(.compact)
        .rinaScrollBackground()
        .navigationTitle("通用")
    }

    /// App-only tools that used to sit among the board's debug tools.
    private var developerSection: some View {
        Section {
            Button("重新播放启动动画") { bootLoader.replay() }
                .accessibilityIdentifier("debug.boot.replay")
            #if DEBUG
            VStack(alignment: .leading) {
                Text("启动动画最短停留：\(Int(bootMinimumDisplay)) 秒")
                Slider(value: $bootMinimumDisplay, in: 0...60, step: 5)
                    .accessibilityLabel("启动动画最短停留秒数")
                    .accessibilityIdentifier("debug.boot.minimumDisplay")
                Text("临时调试：延长呼吸阶段，便于测试折叠和旋转；0 秒恢复默认。下次播放生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #endif
        } header: {
            Text("开发").smallSectionHeading()
        } footer: {
            Text("只在当前 App 中重放启动动画，不向面板发送数据。")
        }
    }
}
