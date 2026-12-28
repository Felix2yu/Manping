import ManpingCore
import SwiftUI

/// Read-only live chat row: ordinary danmaku and connection notices.
struct LiveRichChatRow: View {
  let line: LiveChatLine
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    switch line.kind {
    case .notice:
      Text(line.text).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText(scheme))
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .padding(.vertical, 3)
    case .danmaku:
      VStack(alignment: .leading, spacing: 4) {
        InlineEmoteText(
          text: line.roomEmote["url"].string == nil ? line.text : "",
          emotes: line.inlineEmotes,
          liveHeader: LiveInlineHeader(
            medal: line.medal, guardLevel: line.guardLevel, user: line.user, own: line.isOwn,
            reply: line.reply["reply_uname"].string ?? line.reply["uname"].string))
        if let url = line.roomEmote["url"].string.flatMap(URL.init(string:)) {
          CachedImage(url: url).frame(width: 120, height: 76).accessibilityLabel(line.text)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

func guardName(_ level: Int64) -> String { level == 1 ? "总督" : level == 2 ? "提督" : "舰长" }
