import ManpingCore
import SwiftUI

struct RecommendationFilterSettingsView: View {
  @ObservedObject var model: AppModel
  @ObservedObject private var store = RecommendationFilterStore.shared
  @StateObject private var directory = BrowsePartitionDirectory()
  @State private var kind: RecommendationRuleKind = .primaryPartition
  @State private var parentID: Int?
  @State private var childID: Int?
  @State private var authorID = ""
  @State private var authorName = ""
  @State private var message: String?
  @State private var videoFeedbackMessage: String?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("推荐过滤").font(Theme.Font.section).padding(.leading, 10)
      SettingsSectionCard(title: "新增规则", footer: "规则影响首页推荐与热门、分区推荐、视频页相关推荐和精选播放；收藏、稍后再看、历史记录、搜索、排行榜及按最新/热度等指标排序的分区列表不受影响。") {
        VStack(spacing: 0) {
          SettingsCardRow(title: "规则类型", controlWidth: 220) {
            Picker("规则类型", selection: $kind) {
              ForEach(RecommendationRuleKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden()
          }
          partitionEditor
          authorEditor
          if let validationError {
            Hairline().padding(.leading, 14)
            Text(validationError).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 14).padding(.vertical, 10)
          }
          Hairline().padding(.leading, 14)
          VStack(alignment: .leading, spacing: 8) {
            if let message {
              Text(message).font(Theme.Font.caption).foregroundStyle(
                message.hasPrefix("没能") || message.hasPrefix("规则") || message.hasPrefix("请")
                  ? Theme.danger(scheme) : Theme.secondaryText(scheme))
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
              Spacer(minLength: 0)
              Button("新增规则", action: addRule).buttonStyle(AppButtonStyle(role: .primary, size: .small))
                .disabled(!canAdd)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 14).padding(.vertical, 10)
          if let error = directory.error, directory.partitions.isEmpty {
            Hairline().padding(.leading, 14)
            HStack(spacing: 10) {
              Text("没能加载分区：\(error)").font(Theme.Font.caption).foregroundStyle(Theme.danger(scheme))
              Spacer(minLength: 0)
              Button("重试") { directory.load(service: model.service) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
          }
        }
      }

      SettingsSectionCard(title: "已有规则（\(store.filter.rules.count)）") {
        VStack(spacing: 0) {
          if store.filter.rules.isEmpty {
            Text("还没有推荐过滤规则。可在推荐视频的右键菜单中快速添加。")
              .font(Theme.Font.body).foregroundStyle(Theme.secondaryText(scheme))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 14).padding(.vertical, 12)
          } else {
            ForEach(Array(store.filter.rules.enumerated()), id: \.element.id) { index, rule in
              HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(rule.name).font(Theme.Font.body).lineLimit(1)
                  Text("\(rule.kind.title) · ID \(rule.valueID)").font(Theme.Font.caption2)
                    .foregroundStyle(Theme.tertiaryText(scheme))
                }
                Spacer(minLength: 0)
                Button { store.remove(id: rule.id) } label: {
                  Image(systemName: "trash").font(.system(size: 12))
                }.buttonStyle(AppButtonStyle(role: .plain, size: .small, iconOnly: true))
                  .help("删除规则").accessibilityLabel("删除 \(rule.kind.title) \(rule.name) 规则")
              }
              .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 52)
              if index < store.filter.rules.count - 1 { Hairline().padding(.leading, 14) }
            }
          }
        }
      }

      SettingsSectionCard(title: "单视频反馈（\(store.filter.hiddenVideos.count)）", footer: "清除后，这些视频会重新符合推荐条件；不会删除收藏、稍后再看或观看记录。") {
        VStack(spacing: 0) {
          if store.filter.hiddenVideos.isEmpty {
            Text("还没有隐藏的推荐视频。可在推荐视频右键菜单的「这个视频」中添加。")
              .font(Theme.Font.body).foregroundStyle(Theme.secondaryText(scheme))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 14).padding(.vertical, 12)
          } else {
            ForEach(Array(store.filter.hiddenVideos.enumerated()), id: \.element.id) { index, video in
              VStack(alignment: .leading, spacing: 2) {
                Text(video.title.isEmpty ? video.id : video.title).font(Theme.Font.body).lineLimit(1)
                Text(video.id).font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme))
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 14).padding(.vertical, 10)
              if index < store.filter.hiddenVideos.count - 1 { Hairline().padding(.leading, 14) }
            }
            Hairline().padding(.leading, 14)
            HStack {
              Spacer(minLength: 0)
              Button("清除单视频反馈", action: clearVideoFeedback)
                .buttonStyle(AppButtonStyle(role: .destructive, size: .small))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
          }
          if let videoFeedbackMessage {
            if !store.filter.hiddenVideos.isEmpty { Hairline().padding(.leading, 14) }
            Text(videoFeedbackMessage).font(Theme.Font.caption).foregroundStyle(
              videoFeedbackMessage.hasPrefix("没能") ? Theme.danger(scheme) : Theme.secondaryText(scheme))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 14).padding(.vertical, 10)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task { directory.loadIfNeeded(service: model.service) }
    .onDisappear { directory.cancel() }
    .onChange(of: parentID) { _, _ in childID = nil; message = nil }
    .onChange(of: kind) { _, _ in message = nil }
  }

  @ViewBuilder private var partitionEditor: some View {
    if kind == .primaryPartition || kind == .subpartition {
      Hairline().padding(.leading, 14)
      SettingsCardRow(title: "一级分区", controlWidth: 220) {
        Picker("一级分区", selection: $parentID) {
          Text("请选择一级分区").tag(Int?.none)
          ForEach(directory.partitions, id: \.id) { partition in
            Text(partition.title).tag(Optional(partition.id))
          }
        }.labelsHidden()
      }
      if kind == .subpartition {
        Hairline().padding(.leading, 14)
        SettingsCardRow(title: "二级分区", controlWidth: 220) {
          Picker("二级分区", selection: $childID) {
            Text("请选择二级分区").tag(Int?.none)
            ForEach(parent?.children ?? [], id: \.id) { child in
              Text(child.title).tag(Optional(child.id))
            }
          }.labelsHidden().disabled(parentID == nil)
        }
      }
      if directory.isLoading && directory.partitions.isEmpty {
        Hairline().padding(.leading, 14)
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("正在加载分区…").font(Theme.Font.caption).foregroundStyle(.secondary)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
      }
    }
  }

  @ViewBuilder private var authorEditor: some View {
    if kind == .author {
      Hairline().padding(.leading, 14)
      SettingsCardRow(title: "UP 主 UID", controlWidth: 220) {
        TextField("UP 主 UID", text: $authorID, prompt: Text("例如 208259")).labelsHidden()
          .textFieldStyle(.roundedBorder).frame(width: 220)
          .onSubmit(addRule)
      }
      Hairline().padding(.leading, 14)
      SettingsCardRow(title: "显示名称（可选）", controlWidth: 220) {
        TextField("显示名称（可选）", text: $authorName, prompt: Text("留空显示为 UID")).labelsHidden()
          .textFieldStyle(.roundedBorder).frame(width: 220)
          .onSubmit(addRule)
      }
    }
  }

  private var parent: VideoPartition? { directory.partitions.first { $0.id == parentID } }

  private var validationError: String? {
    switch kind {
    case .primaryPartition:
      return parentID == nil ? "请选择一级分区。" : nil
    case .subpartition:
      if parentID == nil { return "请选择一级分区。" }
      return childID == nil ? "请选择二级分区。" : nil
    case .author:
      let text = authorID.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let value = Int64(text), value > 0 else { return "请输入有效的 UP 主 UID（正整数）。" }
      return nil
    }
  }

  private var canAdd: Bool { validationError == nil }

  private func clearVideoFeedback() {
    videoFeedbackMessage = store.clearVideoFeedback() ? "已清除单视频反馈。" : "没能保存，请检查偏好设置写入权限后重试。"
  }

  private func addRule() {
    guard canAdd else { message = validationError; return }
    let name: String
    let id: Int64
    switch kind {
    case .primaryPartition:
      guard let parent, let parentID else { return }
      name = parent.title; id = Int64(parentID)
    case .subpartition:
      guard let childID, let child = parent?.children.first(where: { $0.id == childID }) else { return }
      name = child.title; id = Int64(childID)
    case .author:
      guard let parsed = Int64(authorID.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
      id = parsed
      let trimmed = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
      name = trimmed.isEmpty ? "UID \(parsed)" : trimmed
    }
    switch store.add(RecommendationFilterRule(kind: kind, valueID: id, name: name)) {
    case .added:
      message = "已添加：\(name)"
      authorID = ""; authorName = ""
    case .duplicate:
      message = "这条规则已经存在。"
    case .invalid:
      message = "规则内容无效，请重新选择。"
    case .persistenceFailed:
      message = "没能保存规则，请检查偏好设置写入权限后重试。"
    }
  }
}
