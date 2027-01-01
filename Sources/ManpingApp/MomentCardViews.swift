import AppKit
import ManpingCore
import SwiftUI

enum MomentVideoGridMetrics {
  static let minimumWidth: CGFloat = 260
  private static let cardHorizontalPadding: CGFloat = 24
  // Cover plus two title lines, metadata, card padding and stack spacing.
  private static let estimatedCardChromeHeight: CGFloat = 104

  static func batchSize(for viewport: CGSize) -> Int {
    guard viewport.width.isFinite, viewport.height.isFinite,
      viewport.width > 0, viewport.height > 0 else { return 2 }
    let contentWidth = max(1, viewport.width - 2 * Theme.gridPadding)
    let columns = max(1, Int(floor(
      (contentWidth + Theme.gridSpacing) / (minimumWidth + Theme.gridSpacing))))
    let cardWidth = (contentWidth - CGFloat(columns - 1) * Theme.gridSpacing) / CGFloat(columns)
    let cardHeight = max(1, (cardWidth - cardHorizontalPadding) * 9 / 16 + estimatedCardChromeHeight)
    let contentHeight = max(1, viewport.height - 2 * Theme.gridPadding)
    let rows = max(1, Int(ceil(contentHeight / cardHeight)))
    return max(2, columns * rows * 2)
  }
}

/// 动态页所有带封面的投稿视频共用的封面：视频网格与综合动态里的内嵌卡片都走这里。
/// 播放数、时长与已看状态由 `VideoCover` 统一呈现，字段只从 `MomentMedia` 映射一次。
private struct MomentVideoCover: View {
  let media: MomentMedia
  var compact = false
  var body: some View {
    VideoCover(url: media.cover, duration: media.duration.map(Int.init),
      viewsText: media.playText, bvid: media.bvid, watchedCompact: compact,
      memberOnly: media.isMemberOnly)
  }
}

struct MomentVideoCard: View {
  let item: RPCDynamic
  @ObservedObject var feed: MomentFeedModel
  @ObservedObject var model: AppModel
  @Environment(\.colorScheme) private var scheme
  private var media: MomentMedia? { MomentMedia.find(item.content) }
  private var usesDescriptionAsTitle: Bool {
    guard let media else { return false }
    return media.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !item.text.isEmpty
  }
  static func title(for item: RPCDynamic) -> String {
    guard let media = MomentMedia.find(item.content) else { return "" }
    let title = media.title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty { return title }
    let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "视频" : text
  }
  /// 动态投稿卡片封面上的播放数，供映射测试与共用封面校验使用。
  static func playText(for item: RPCDynamic) -> String? { MomentMedia.find(item.content)?.playText }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let media {
        Button { media.open(model: model) } label: {
          MomentVideoCover(media: media)
        }.buttonStyle(CardPressStyle())
        HStack(alignment: .top, spacing: 4) {
          Button { media.open(model: model) } label: {
            Text(Self.title(for: item)).font(Theme.Font.headline).lineLimit(2)
              .frame(maxWidth: .infinity, alignment: .leading)
          }.buttonStyle(.plain)
          if !item.text.isEmpty && !usesDescriptionAsTitle { MomentDescriptionButton(text: item.text, emotes: item.emotes) }
        }
      } else if !item.text.isEmpty {
        MomentDescriptionButton(text: item.text, emotes: item.emotes)
      }
      MomentVideoMetadata(item: item, feed: feed, model: model)
    }.padding(12).frame(maxWidth: .infinity, alignment: .topLeading)
      .foregroundStyle(Theme.text(scheme)).cardSurface(scheme)
      .contextMenu { MomentMenu(item: item, model: model) }
  }
}

private struct MomentDescriptionButton: View {
  let text: String
  let emotes: [RPCEmote]
  @State private var showingDescription = false
  var body: some View {
    Button { showingDescription.toggle() } label: {
      Image(systemName: "text.bubble").font(.system(size: 11)).frame(width: 24, height: 24)
    }.buttonStyle(ChromeButtonStyle(icon: true, capsule: true)).help("动态描述")
      .accessibilityLabel("动态描述")
      .popover(isPresented: $showingDescription) {
        MomentRichText(text: text, emotes: emotes, maxLines: nil).padding(16).frame(width: 400)
      }
  }
}

struct MomentFullCard: View {
  let item: RPCDynamic
  @ObservedObject var feed: MomentFeedModel
  @ObservedObject var model: AppModel
  let showComments: () -> Void
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      MomentAuthor(item: item, model: model)
      if !item.text.isEmpty { MomentRichText(text: item.text, emotes: item.emotes) }
      MomentContent(content: item.content, model: model)
      MomentOperationRow(item: item, feed: feed, model: model, showComments: showComments)
    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(Theme.text(scheme)).cardSurface(scheme)
      .contextMenu { MomentMenu(item: item, model: model) }
  }
}

private struct MomentAuthor: View {
  let item: RPCDynamic
  let model: AppModel
  var compact = false
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    HStack(spacing: compact ? 6 : 12) {
      Button { if let mid = item.author?.mid, mid > 0 { model.openOverlay(.userSpace(mid)) } } label: {
        Thumbnail(url: item.author?.avatar, width: compact ? 24 : 36, height: compact ? 24 : 36).clipShape(Circle())
      }.buttonStyle(.plain).accessibilityHidden(true).disabled((item.author?.mid ?? 0) <= 0)
      VStack(alignment: .leading, spacing: compact ? 1 : 2) {
        Button { if let mid = item.author?.mid, mid > 0 { model.openOverlay(.userSpace(mid)) } } label: {
          Text(item.author?.name ?? "动态").font(compact ? Theme.Font.caption : Theme.Font.headline).lineLimit(1)
        }.buttonStyle(.plain).help("进入 \(item.author?.name ?? "动态") 的空间")
          .accessibilityLabel("进入 UP 主空间：\(item.author?.name ?? "动态")")
          .disabled((item.author?.mid ?? 0) <= 0)
        Text(item.timeLabel).font(Theme.Font.caption2).foregroundStyle(Theme.tertiaryText(scheme)).lineLimit(1)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct MomentVideoMetadata: View {
  let item: RPCDynamic
  let feed: MomentFeedModel
  let model: AppModel
  var body: some View {
    HStack(spacing: 6) {
      MomentAuthor(item: item, model: model, compact: true)
      Button { Task { await feed.toggleLike(item) { model.showingLogin = true } } } label: {
        Image(systemName: feed.isLiked(item) ? "hand.thumbsup.fill" : "hand.thumbsup")
          .font(.system(size: 11)).opacity(feed.busy.contains(item.id) ? 0.5 : 1)
      }.buttonStyle(ChromeButtonStyle(selected: feed.isLiked(item), icon: true, capsule: true))
        .frame(width: 26, height: 26).disabled(!feed.canLike(item)).help("点赞")
        .accessibilityLabel(feed.isLiked(item) ? "取消点赞" : "点赞")
    }
  }
}

struct MomentRichText: View {
  let text: String
  let emotes: [RPCEmote]
  var maxLines: Int? = 4
  var body: some View { InlineEmoteText(text: text, emotes: emotes, maxLines: maxLines) }
}

private struct MomentOperationRow: View {
  let item: RPCDynamic
  let feed: MomentFeedModel
  let model: AppModel
  let showComments: () -> Void
  var body: some View {
    HStack(spacing: 12) {
      Button { Task { await feed.toggleLike(item) { model.showingLogin = true } } } label: {
        HStack(spacing: 8) {
          Image(systemName: feed.isLiked(item) ? "hand.thumbsup.fill" : "hand.thumbsup")
          Text("\(feed.likeCount(item))").monospacedDigit()
        }.font(Theme.Font.caption).frame(height: 28).padding(.horizontal, 10)
          .opacity(feed.busy.contains(item.id) ? 0.5 : 1)
      }.buttonStyle(ChromeButtonStyle(selected: feed.isLiked(item), capsule: true)).disabled(!feed.canLike(item)).help("点赞")
      Button(action: showComments) {
        Label("\(item.replies)", systemImage: "bubble.right").font(Theme.Font.caption)
          .frame(height: 28).padding(.horizontal, 10)
      }.buttonStyle(ChromeButtonStyle(capsule: true)).disabled(M4CommentTarget(dynamic: item) == nil).help("评论")
      Spacer(minLength: 0)
    }
  }
}

private enum MomentMedia {
  case video(Video), episode(RPCEpisodeCard)
  static func find(_ content: RPCDynamicContent, depth: Int = 0) -> Self? {
    guard depth <= 8 else { return nil }
    switch content {
    case .video(let card):
      if case .video(let video) = LibraryEntry.rpcVideo(card).destination { return .video(video) }
      return nil
    case .episode(let episode): return .episode(episode)
    case .forward(let original): return find(original.content, depth: depth + 1)
    default: return nil
    }
  }
  var title: String { switch self { case .video(let video): video.title; case .episode(let episode): episode.title } }
  var cover: URL? { switch self { case .video(let video): video.cover; case .episode(let episode): episode.cover } }
  var duration: Int64? { if case .video(let video) = self { return Int64(video.duration) }; return nil }
  var views: Int? { if case .video(let video) = self { return video.views }; return nil }
  /// 与推荐、空间等投稿列表共用 VideoCover.count 的播放数口径；PGC 剧集没有播放数字段。
  var playText: String? {
    guard let views, views > 0 else { return nil }
    return VideoCover.count(views)
  }
  /// PGC episodes have no bvid, so bili-history only tracks ordinary videos here.
  /// Uses `watchBVID` like `VideoCard` so aid-only dynamic cards still hit the watch cache.
  var bvid: String? {
    if case .video(let video) = self, !video.watchBVID.isEmpty { return video.watchBVID }
    return nil
  }
  var isMemberOnly: Bool { if case .video(let video) = self { return video.isMemberOnly }; return false }
  var video: Video? { if case .video(let video) = self { return video }; return nil }
  @MainActor func open(model: AppModel) {
    switch self {
    case .video(let video): model.open(video)
    case .episode(let episode):
      model.openPGC(PGCSelection(seasonID: episode.seasonID > 0 ? episode.seasonID : nil,
        episodeID: episode.episodeID > 0 ? episode.episodeID : nil))
    }
  }
}

private struct MomentContent: View {
  let content: RPCDynamicContent
  let model: AppModel
  @Environment(\.colorScheme) private var scheme
  var body: some View { rendered(content, depth: 0) }
  // Type erasure bounds recursive forwards without recursively expanding the SwiftUI body type.
  private func rendered(_ content: RPCDynamicContent, depth: Int) -> AnyView {
    guard depth <= 8 else { return AnyView(Text("转发层级过多")) }
    switch content {
    case .video, .episode:
      guard let media = MomentMedia.find(content) else { return AnyView(EmptyView()) }
      return AnyView(Button { media.open(model: model) } label: {
        HStack(spacing: 12) {
          MomentVideoCover(media: media, compact: true).frame(width: 160)
          Text(media.title).font(Theme.Font.body).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(8).background(Theme.fill(scheme)).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
      }.buttonStyle(CardPressStyle()))
    case .images(let images): return AnyView(MomentImages(images: images))
    case .article(let article):
      return AnyView(Button {
        model.openOverlay(.article(article.id))
      } label: {
        HStack(spacing: 12) {
          if let image = article.covers.first {
            Thumbnail(url: image, width: 120, height: 76).clipped()
              .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
          }
          VStack(alignment: .leading, spacing: 6) {
            Text(article.title).font(Theme.Font.headline).lineLimit(2)
            Text(article.text).font(Theme.Font.caption).lineLimit(2).foregroundStyle(Theme.secondaryText(scheme))
          }.frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "arrow.up.right.square")
        }.padding(10).background(Theme.fill(scheme)).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
      }.buttonStyle(CardPressStyle()))
    case .forward(let original):
      return AnyView(VStack(alignment: .leading, spacing: 12) {
        Button {
          if let mid = original.author?.mid, mid > 0 { model.openOverlay(.userSpace(mid)) }
        } label: { Text(original.author.map { "@\($0.name)" } ?? "转发动态").font(Theme.Font.headline).foregroundStyle(Theme.accentText(scheme)) }
          .buttonStyle(.plain)
        if !original.text.isEmpty { MomentRichText(text: original.text, emotes: original.emotes) }
        rendered(original.content, depth: depth + 1)
      }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.fill(scheme))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)))
    case .unsupported: return AnyView(Text("此类动态可通过菜单在浏览器查看").font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme)))
    case .text: return AnyView(EmptyView())
    }
  }
}

private struct MomentImages: View {
  let images: [URL]
  @State private var selected: Int?
  var body: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: min(3, max(1, images.count))), spacing: 8) {
      ForEach(Array(images.enumerated()), id: \.offset) { index, url in
        Button { selected = index } label: {
          Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { CachedImage(url: url) }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }.buttonStyle(CardPressStyle()).help("查看图片")
      }
    }.frame(maxWidth: 600)
      .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
        MomentImageGallery(images: images, index: selected ?? 0)
      }
  }
}

private struct MomentImageGallery: View {
  let images: [URL]
  @State var index: Int
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  /// 预览窗口跟随主窗口，避免固定的 760×620 在大窗口里显得过小、竖图两侧留白过多。
  private var viewerSize: CGSize {
    let host = NSApp.mainWindow?.frame.size ?? NSScreen.main?.visibleFrame.size
      ?? CGSize(width: 1280, height: 800)
    return CGSize(width: min(1600, max(900, host.width * 0.86)),
                  height: min(1100, max(700, host.height * 0.86)))
  }
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Button { index = max(0, index - 1) } label: { Image(systemName: "chevron.left") }
          .buttonStyle(AppButtonStyle(size: .small, iconOnly: true))
          .keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
        Text("\(index + 1) / \(images.count)").font(Theme.Font.caption.monospacedDigit())
        Button { index = min(images.count - 1, index + 1) } label: { Image(systemName: "chevron.right") }
          .buttonStyle(AppButtonStyle(size: .small, iconOnly: true))
          .keyboardShortcut(.rightArrow, modifiers: []).disabled(index >= images.count - 1)
        Spacer()
        Button("查看原图") { if images.indices.contains(index) { NSWorkspace.shared.open(images[index]) } }
          .buttonStyle(AppButtonStyle(size: .small))
        Button("关闭") { dismiss() }.buttonStyle(AppButtonStyle(role: .primary, size: .small)).keyboardShortcut(.cancelAction)
      }
      if images.indices.contains(index) {
        CachedImage(url: images[index], maxPixelSize: 2400)
          .scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.padding(16).frame(width: viewerSize.width, height: viewerSize.height)
      .foregroundStyle(Theme.text(scheme))
  }
}

/// 加入稍后再看 — 拷贝链接 / 在浏览器中打开 — 进入 UP 主空间.
private struct MomentMenu: View {
  let item: RPCDynamic
  let model: AppModel
  @Environment(\.cardActions) private var actions
  @Environment(\.viewLaterActions) private var viewLater
  var body: some View {
    // 稍后再看 only takes a submission; a forwarded or PGC-only 动态 keeps the link items alone.
    if let video = MomentMedia.find(item.content)?.video, let aid = video.aid, aid > 0, let actions {
      let added = viewLater?.isAdded(aid) == true
      Button { actions.addViewLater(video) } label: {
        Label(added ? "已加入稍后再看" : "加入稍后再看",
              systemImage: added ? "checkmark.circle" : "clock")
      }.disabled(added || viewLater?.isBusy(aid) == true)
      if let viewLater, let error = viewLater.error(for: aid) {
        Text(error).foregroundStyle(.red)
      }
      Divider()
    }
    Button("拷贝链接") { copyMomentURL(item) }
    Button("在浏览器中打开") { openMomentInBrowser(item) }
    if let mid = item.author?.mid, mid > 0 {
      Divider()
      Button("进入 UP 主空间") { model.openOverlay(.userSpace(mid)) }
    }
  }
}
@MainActor private func openMomentInBrowser(_ item: RPCDynamic) {
  if let url = URL(string: "https://t.bilibili.com/\(item.id)") { ExternalWebLink.open(url) }
}
private func copyMomentURL(_ item: RPCDynamic) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString("https://t.bilibili.com/\(item.id)", forType: .string)
}
