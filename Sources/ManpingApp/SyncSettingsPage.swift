import AppKit
import ManpingCore
import SwiftUI

/// 设置 › 通用 › iCloud 同步。
///
/// The folder is picked by the user and the file inside it is the whole protocol: this page never
/// claims to talk to iCloud, because it does not — iCloud Drive carries the file. That is also why
/// there is no account picker: the signed-in iCloud account is whatever the system is using.
struct SyncSettingsPage: View {
  @ObservedObject private var sync = SyncController.shared
  @Environment(\.colorScheme) private var scheme
  @State private var busy = false
  @State private var note: String?
  @State private var confirmsDelete = false
  @State private var showsConflicts = false

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("iCloud 同步").font(Theme.Font.section).foregroundStyle(Theme.text(scheme)).padding(.leading, 10)
      SettingsSectionCard(title: "同步", footer: "同步内容：应用设置、推荐屏蔽列表、弹幕偏好与屏蔽规则。不同步：登录账号信息与 Cookies、AI 密钥、代理密码、弹幕内容本体。"
        + "登录凭据与本机硬件绑定，换机需要重新登录。文件由 iCloud 云盘传输与静态加密，但不是端到端加密。") {
        SettingsCardRow(
          title: "启用 iCloud 同步",
          detail: "把应用设置与屏蔽规则写进 iCloud 云盘里的一个文件夹，其他 Mac 读取同一个文件。需要两台 Mac 登录同一个 iCloud 账号。",
          controlWidth: 52) {
          Toggle("", isOn: Binding(get: { sync.enabled }, set: { on in
            if on { chooseFolder() } else { sync.disable(deleteRemote: false) }
          }))
          .toggleStyle(.switch).controlSize(.small).labelsHidden()
          .disabled(busy)
        }
      }

      if sync.enabled {
        SettingsSectionCard(title: "同步文件夹") {
          SettingsCardRow(title: folderName, detail: sync.folderPath ?? "", controlWidth: 220) {
            HStack(spacing: 8) {
              Button("在访达中显示") { sync.openFolder() }
                .buttonStyle(AppButtonStyle(size: .small))
              Button("更换…") { chooseFolder() }
                .buttonStyle(AppButtonStyle(size: .small))
                .disabled(busy)
            }
          }
        }

        SettingsSectionCard(title: "状态") {
          VStack(spacing: 0) {
            SettingsCardRow(
              title: statusText,
              detail: sync.state == .blocked(.bookmarkUnresolvable)
                ? "文件夹可能被移走或删除，重新选择一次即可继续。" : "",
              controlWidth: 160) {
              HStack(spacing: 8) {
                if sync.state == .working || busy { ProgressView().controlSize(.small) }
                Button("立即同步") { Task { await sync.syncNow() } }
                  .buttonStyle(AppButtonStyle(size: .small))
                  .disabled(sync.state == .working || busy)
              }
            }
            if let note {
              Hairline().padding(.leading, 14)
              SettingsStatusLine(message: note, tone: .danger)
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            if !sync.conflicts.isEmpty {
              Hairline().padding(.leading, 14)
              VStack(alignment: .leading, spacing: 6) {
                DisclosureGroup(isExpanded: $showsConflicts) {
                  VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(sync.conflicts.enumerated()), id: \.offset) { _, conflict in
                      VStack(alignment: .leading, spacing: 1) {
                        Text(label(conflict)).font(Theme.Font.caption)
                        Text("保留 \(short(conflict.kept))，替换 \(short(conflict.replaced))")
                          .font(.system(size: 10, design: .monospaced))
                          .foregroundStyle(Theme.tertiaryText(scheme))
                          .lineLimit(2)
                      }
                    }
                  }.padding(.vertical, 2)
                } label: {
                  Text("最近合并记录（\(sync.conflicts.count)）").font(Theme.Font.caption)
                }
                Text("两台 Mac 在几乎同一时刻改了同一个值时才会出现。较旧的值已被替换，这里只是留个记录。")
                  .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
                  .fixedSize(horizontal: false, vertical: true)
              }
              .padding(.horizontal, 14).padding(.vertical, 10)
            }
          }
        }

        SettingsSectionCard(title: "同步文件") {
          SettingsCardRow(
            title: "删除云端的同步文件",
            detail: "只影响这个文件夹里的同步文件，不影响本机数据，也不会删除其他设置。",
            controlWidth: 180) {
            Button("删除云端的同步文件…") { confirmsDelete = true }
              .buttonStyle(AppButtonStyle(role: .destructive, size: .small))
              .disabled(busy)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .alert("删除云端的同步文件？", isPresented: $confirmsDelete) {
      Button("删除", role: .destructive) {
        sync.disable(deleteRemote: true)
        FeedbackCenter.shared.success("已删除云端的同步文件并关闭同步")
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("其他 Mac 会停止收到本机的设置，本机数据保持不变。")
    }
  }

  // MARK: - 文案

  private var folderName: String {
    guard let path = sync.folderPath else { return "尚未选择" }
    let name = (path as NSString).lastPathComponent
    return name.isEmpty ? path : name
  }

  private var statusText: String {
    switch sync.state {
    case .off: return "同步已关闭"
    case .working: return "正在同步…"
    case .blocked(let error): return error.errorDescription ?? "同步出现问题"
    case .idle:
      guard let at = sync.lastSyncAt else { return "尚未同步" }
      let time = at.formatted(date: .omitted, time: .shortened)
      return sync.note.map { "上次同步 \(time)；\($0)" } ?? "上次同步 \(time)"
    }
  }

  private func label(_ conflict: SyncConflict) -> String {
    let section: String
    switch conflict.section {
    case .settings: section = "设置"
    case .recommendationRules: section = "推荐规则"
    case .hiddenVideos: section = "隐藏视频"
    case .danmakuSource: section = "屏蔽来源"
    case .danmakuFlags: section = "弹幕开关"
    case .danmakuRules: section = "弹幕规则"
    }
    return "\(section) · \(conflict.identity)"
  }

  private func short(_ text: String) -> String {
    text.count <= 120 ? text : String(text.prefix(117)) + "…"
  }

  // MARK: - 选择文件夹

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.message = "选择一个用于同步的文件夹。放在 iCloud 云盘里，其他 Mac 才能读到；新建一个「满屏」文件夹即可。"
    panel.prompt = "使用此文件夹"
    panel.directoryURL = defaultDirectory
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      Task { @MainActor in await prepare(url) }
    }
  }

  /// iCloud Drive when this process may read it, otherwise home. The open panel has its own
  /// privileges, so it can still browse into iCloud Drive from there.
  private var defaultDirectory: URL {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let cloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    if (try? FileManager.default.contentsOfDirectory(atPath: cloud.path)) != nil { return cloud }
    return home
  }

  private func prepare(_ folder: URL) async {
    note = nil
    switch sync.previewEnable(at: folder) {
    case .failure(let error):
      note = error.errorDescription
      FeedbackCenter.shared.failure(error.errorDescription ?? "无法使用这个文件夹")
    case .success(let preview):
      guard preview.hasRemote else {
        await commit(folder, .merge)
        return
      }
      let alert = NSAlert()
      alert.messageText = "这个文件夹里已有同步数据"
      alert.informativeText = preview.summary + "\n\n合并会保留两边最新的值；覆盖会用一侧替换另一侧。"
      alert.addButton(withTitle: "合并")
      alert.addButton(withTitle: "用本机覆盖")
      alert.addButton(withTitle: "用云端覆盖")
      alert.addButton(withTitle: "取消")
      switch alert.runModal() {
      case .alertFirstButtonReturn: await commit(folder, .merge)
      case .alertSecondButtonReturn: await commit(folder, .thisMac)
      case .alertThirdButtonReturn: await commit(folder, .otherMac)
      default: return
      }
    }
  }

  private func commit(_ folder: URL, _ mode: SyncController.EnableMode) async {
    busy = true
    defer { busy = false }
    do {
      try await sync.enable(at: folder, mode: mode)
      note = nil
      FeedbackCenter.shared.success("已开始同步")
    } catch let error as SyncError {
      note = error.errorDescription
      FeedbackCenter.shared.failure(error.errorDescription ?? "同步未能开启")
    } catch {
      note = error.localizedDescription
      FeedbackCenter.shared.failure("同步未能开启")
    }
  }
}
