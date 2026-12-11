import SwiftUI
import PostHog

// Picks 1.4.0(app-changes 「Picks 화면 개선 1.0」) 화면들이 같이 쓰는 것: 카드 표시 규칙, 🔥, 타일 5종, 길게 누르기 메뉴.

/// 화면 이동. 목록 → 상세 → 다른 픽 → 상세… 가 한 NavigationStack에 쌓인다.
enum PickRoute: Hashable {
    /// `source`·`position`은 PostHog(`pick_detail_viewed`·`pick_opened`)용.
    case detail(API.PickCard, source: String, position: Int?)
    case all(PickAllSection)
}

enum PickAllSection: Hashable {
    case match, latest
    /// 상세 아래 「다른 픽」의 전체보기. 제목은 그 섹션 제목.
    case others(API.PickCard)

    /// PostHog `source`(상세로 들어갈 때).
    var source: String {
        switch self {
        case .match: "all_match"
        case .latest: "all_latest"
        case .others: "all_others"
        }
    }

    /// PostHog `pick_all_viewed`·`pick_all_paged`의 `section`.
    var analyticsName: String {
        switch self {
        case .match: "match"
        case .latest: "latest"
        case .others(let card): "others_\(card.kind.rawValue)"
        }
    }
}

struct PickFire: Equatable {
    var mine: Bool
    var count: Int
}

// MARK: - 표시 규칙

enum PickBoard {
    /// 카드 제목. 유저 픽은 제목 수정의 낙관적 값이 먼저다.
    static func title(_ card: API.PickCard, in session: AppSession) -> String {
        let override = card.kind == .user ? session.pickTitles[card.pickId] : nil
        if let title = override ?? card.title, !title.isEmpty { return title }
        switch card.kind {
        case .weekly:
            // ponytail: 주간 추천 카드 제목은 기획 미정(app-changes 9번) — 시안 임시안 「11월 5주차 주간 추천」을 쓴다.
            let month = card.publishedAt.formatted(.dateTime.month(.wide))
            let week = Calendar.current.component(.weekOfMonth, from: card.publishedAt)
            return String(localized: "\(month) week \(week) picks")
        case .editor:
            return String(localized: "Dignify's pick")
        case .user:
            // 제목 없이 올린 옛 픽. 카드엔 폴백 제목(첫 곡·아티스트)을 만들 재료가 없다.
            return String(localized: "@\(card.nickname ?? "")'s pick")
        }
    }

    /// 방금 수정한 커버가 먼저다.
    static func cover(_ card: API.PickCard, in session: AppSession) -> String {
        (card.kind == .user ? session.pickCovers[card.pickId] : nil) ?? card.coverUrl
    }

    static func author(_ card: API.PickCard) -> String {
        card.nickname.map { "@\($0)" } ?? "Dignify"
    }

    /// `@유저 · 장르1, 장르2 · N곡`
    static func infoLine(_ card: API.PickCard) -> String {
        var parts = [author(card)]
        if !card.genres.isEmpty { parts.append(card.genres.joined(separator: ", ")) }
        parts.append(String(localized: "\(card.trackCount) tracks"))
        return parts.joined(separator: " · ")
    }

    /// 로컬 차단·신고 숨김·삭제를 거른다. 신고·차단은 유저 픽에만 있다.
    static func visible(_ cards: [API.PickCard], blocked: String, hidden: String,
                        deleted: Set<Int>) -> [API.PickCard] {
        let blocked = Set(LocalModeration.items(blocked))
        let hidden = Set(LocalModeration.items(hidden))
        return cards.filter { card in
            guard card.kind == .user else { return true }
            return !blocked.contains(card.nickname ?? "")
                && !hidden.contains(String(card.pickId))
                && !deleted.contains(card.pickId)
        }
    }

    /// 상세 아래 「다른 픽」 섹션 제목(= 그 전체보기의 내비 제목).
    static func othersTitle(_ card: API.PickCard) -> String {
        switch card.kind {
        case .user: String(localized: "@\(card.nickname ?? "")'s other picks")
        case .editor: String(localized: "More from Dignify")
        case .weekly: String(localized: "Past weekly picks")
        }
    }

    /// `pick_detail_viewed`·`pick_opened` 공통 속성. 이름은 `09_analytics_queries.md` 「1.4.0부터 픽 이벤트 재정의」(안드로이드와 같음).
    /// `position`은 프로필에선 없다(내 픽 목록 순서는 노출 순위가 아니다).
    static func properties(_ card: API.PickCard, source: String, position: Int?) -> [String: Any] {
        var props: [String: Any] = ["pick_id": card.pickId, "kind": card.kind.rawValue, "source": source]
        if let position { props["position"] = position }
        if let reason = card.reason { props["reason"] = reason }
        return props
    }
}

// MARK: - 🔥

extension AppSession {
    func fire(of card: API.PickCard) -> PickFire {
        pickFires[card.pickId] ?? PickFire(mine: card.myFire, count: card.fireCount)
    }

    /// 곡 하트와 같은 동작: 토글, 게스트는 로그인 유도, 내 픽은 표시만. 픽 🔥는 곡 좋아요 목록에 안 들어간다.
    /// 실패하면 그 사이 다른 누름이 없었을 때만 되돌린다.
    func toggleFire(_ card: API.PickCard, location: String) {
        guard card.kind == .user, !card.isMine else { return }
        if authState == .guest {
            requestSignIn(source: "pick_reaction")
            return
        }
        let before = fire(of: card)
        let after = PickFire(mine: !before.mine, count: max(0, before.count + (before.mine ? -1 : 1)))
        pickFires[card.pickId] = after
        PostHogSDK.shared.capture("pick_reacted", properties: [
            "pick_id": card.pickId, "on": after.mine, "location": location,
        ])
        let endpoint: Endpoint = after.mine ? .reactPick(id: card.pickId, emoji: PickReaction.primary)
                                            : .unreactPick(id: card.pickId)
        Task {
            do { try await api.send(endpoint) }
            catch { if pickFires[card.pickId] == after { pickFires[card.pickId] = before } }
        }
    }
}

/// 🔥 원. 목록은 32(숫자 없음), 상세는 56 사각.
struct PickFireButton: View {
    let card: API.PickCard
    var side: CGFloat = 32
    var location: String

    @Environment(AppSession.self) private var session
    /// 🔥를 켠 횟수. 피드 좋아요 버튼처럼 켤 때만 튄다(QA RX-05).
    @State private var popToken = 0

    var body: some View {
        let mine = session.fire(of: card).mine
        Button {
            session.toggleFire(card, location: location)
            if !mine, session.fire(of: card).mine { popToken += 1 }   // 게스트는 안 켜진다.
        } label: {
            Text(verbatim: PickReaction.primary)
                .font(.system(size: side > 40 ? 20 : 14))
                .frame(width: side, height: side)
                .background(mine ? DSColor.brand : DSColor.fillOnDarkSubtle,
                            in: side > 40 ? AnyShape(RoundedRectangle(cornerRadius: DSRadius.medium))
                                          : AnyShape(Circle()))
                .contentShape(Rectangle())
        }
        .buttonStyle(PickPressStyle(scale: 0.9))
        .sensoryFeedback(.impact, trigger: popToken)
        .keyframeAnimator(initialValue: 1.0, trigger: popToken) { content, scale in
            content.scaleEffect(scale)
        } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(1.35, duration: FeedView.LikeMotion.pop / 2, timingCurve: .easeOut)
                LinearKeyframe(1.0, duration: FeedView.LikeMotion.pop / 2, timingCurve: .easeOut)
            }
        }
        // 내 픽은 표시만(시안 `is-static` 50%).
        .opacity(card.isMine ? 0.5 : 1)
        .allowsHitTesting(!card.isMine)
        .accessibilityLabel(mine ? "Remove 🔥" : "Give 🔥")
    }
}

struct PickPressStyle: ButtonStyle {
    var scale: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// 탭 = 상세, 길게 누르기(0.5초) = 메뉴. `Button` + 롱프레스 제스처는 손을 뗄 때 탭까지 같이 터져서
/// 제스처 둘로 나눴다(롱프레스가 성공하면 탭은 안 온다).
private struct PickTapModifier: ViewModifier {
    let scale: CGFloat
    let onTap: () -> Void
    let onLongPress: (() -> Void)?
    @State private var pressed = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? scale : 1)
            .animation(.easeOut(duration: 0.15), value: pressed)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.5) {
                guard let onLongPress else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onLongPress()
            } onPressingChanged: { pressed = $0 }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "More") { onLongPress?() }
    }
}

extension View {
    func pickTap(scale: CGFloat = 0.97, onTap: @escaping () -> Void,
                 onLongPress: (() -> Void)?) -> some View {
        modifier(PickTapModifier(scale: scale, onTap: onTap, onLongPress: onLongPress))
    }
}

// MARK: - 타일 (Components › PickTile)

struct PickCover: View {
    let url: String
    var radius: CGFloat = DSRadius.medium

    var body: some View {
        // 받은 칸을 그대로 채우고 넘치는 쪽을 자른다(사진 커버도 정사각이지만 칸이 1.7:1일 때가 있다).
        Color.clear
            .overlay {
                RemoteImage(url: url.itunesArtworkURL(size: 600), missingIcon: "music.note") { DSColor.pickSurface }
                    .aspectRatio(contentMode: .fill)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct PickTile: View {
    enum Style { case rail, row, wide, grid, mini }

    let card: API.PickCard
    let style: Style
    let onOpen: () -> Void
    /// nil = 길게 누르기 없음(에디터·주간).
    let onMenu: (() -> Void)?

    @Environment(AppSession.self) private var session

    private var title: String { PickBoard.title(card, in: session) }

    var body: some View {
        switch style {
        case .rail: rail
        case .row: row
        case .wide: wide
        case .grid: grid
        case .mini: mini
        }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 8) {
            PickCover(url: PickBoard.cover(card, in: session)).frame(width: 185, height: 185)
            Text(title)
                .font(DSTypography.body)
                .foregroundStyle(.white)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
        }
        .frame(width: 185, alignment: .leading)
        .pickTap(onTap: onOpen, onLongPress: onMenu)
    }

    private var row: some View {
        HStack(spacing: 14) {
            PickCover(url: PickBoard.cover(card, in: session), radius: 12).frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DSTypography.bodyMedium)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                infoText
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if card.kind == .user {
                PickFireButton(card: card, location: "list")
            }
        }
        .pickTap(onTap: onOpen, onLongPress: onMenu)
    }

    private var wide: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 가운데 크롭 1.7:1. 뒤에 같은 커버를 흐리게 — 앞 커버가 늦게 와도 빈 칸이 안 보인다.
            Color.clear
                .aspectRatio(1.7, contentMode: .fit)
                .background { PickCover(url: PickBoard.cover(card, in: session)).blur(radius: 28) }
                .overlay { PickCover(url: PickBoard.cover(card, in: session)) }
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DSTypography.body)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                infoText
            }
        }
        .pickTap(scale: 0.98, onTap: onOpen, onLongPress: onMenu)
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { PickCover(url: PickBoard.cover(card, in: session)) }
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DSTypography.bodyMedium)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                infoText
            }
        }
        .pickTap(onTap: onOpen, onLongPress: onMenu)
    }

    private var mini: some View {
        VStack(alignment: .leading, spacing: 6) {
            PickCover(url: PickBoard.cover(card, in: session)).frame(width: 140, height: 140)
            Text(title)
                .font(DSTypography.bodyMedium)
                .foregroundStyle(.white)
                .lineLimit(1)
            Text("\(card.trackCount) tracks")
                .font(.system(size: 13))
                .foregroundStyle(DSColor.textOnDarkTertiary)
        }
        .frame(width: 140, alignment: .leading)
        .pickTap(onTap: onOpen, onLongPress: onMenu)
    }

    private var infoText: some View {
        Text(PickBoard.infoLine(card))
            .font(.system(size: 13))
            .foregroundStyle(DSColor.textOnDarkTertiary)
            .lineLimit(1)
    }
}

/// 섹션 제목 `title2` 흰색 + 「전체보기」(`pickAccent`).
struct PickSectionHeader: View {
    let title: String
    var onSeeAll: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(DSTypography.title2)
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 12)
            if let onSeeAll {
                Button("See all", action: onSeeAll)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DSColor.pickAccent)
            }
        }
        .padding(.horizontal, 20)
    }
}

/// 전체보기·상세 내비: 뒤로 + 왼쪽 제목, 탭바 숨김. 스크롤하면 시스템 바가 블러를 깐다.
extension View {
    func pickNavigation(title: String?) -> some View {
        self
            .navigationBarTitleDisplayMode(.inline)
            .pickLeadingTitle(title)
            .toolbarColorScheme(.dark, for: .navigationBar)
            // 메인이 내비바를 숨기고 그린다 — 밀어 넣은 화면은 다시 켠다.
            .toolbar(.visible, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .tint(.white)
    }

    /// iOS 26은 툴바 아이템마다 유리 버튼 지면을 깔아 제목이 「새…」로 눌린 버튼처럼 보였다 → 지면을 끈다.
    @ViewBuilder
    private func pickLeadingTitle(_ title: String?) -> some View {
        if let title {
            let label = Text(title)
                .font(DSTypography.title2)
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
            if #available(iOS 26.0, *) {
                toolbar {
                    ToolbarItem(placement: .topBarLeading) { label }
                        .sharedBackgroundVisibility(.hidden)
                }
            } else {
                toolbar { ToolbarItem(placement: .topBarLeading) { label } }
            }
        } else {
            self
        }
    }
}

// MARK: - 길게 누르기 메뉴

/// 기존 `PickMenuSheet`(신고·차단 / 수정·삭제)을 1.4.0 카드에 붙인다. 시트 순서·`onDismiss` 규칙은 옛 목록과 같다.
private struct PickMenuHost: ViewModifier {
    @Binding var target: API.PickCard?

    @Environment(AppSession.self) private var session
    @AppStorage(LocalModeration.blockedKey) private var blockedRaw = ""
    @AppStorage(LocalModeration.hiddenPicksKey) private var hiddenRaw = ""
    @State private var stage: PickMenuSheet.Stage = .actions
    @State private var sheetPick: API.Pick?
    @State private var pendingAction: PickMenuAction?
    @State private var blockTarget: API.Pick?
    @State private var blockFromReport = false
    @State private var editPick: API.Pick?

    func body(content: Content) -> some View {
        content
            .onChange(of: target) { _, card in
                guard let card else { return }
                target = nil
                guard card.kind == .user else { return }
                // 게스트는 메뉴 안의 셋을 하나도 끝까지 못 한다(옛 목록과 같은 판단).
                if session.authState == .guest {
                    session.requestSignIn(source: "pick_menu")
                    return
                }
                PostHogSDK.shared.capture("pick_menu_opened", properties: [
                    "pick_id": card.pickId, "is_mine": card.isMine,
                ])
                stage = .actions
                sheetPick = legacy(card)
            }
            .sheet(item: $sheetPick, onDismiss: runPendingAction) { pick in
                PickMenuSheet(pick: pick, stage: stage) { action in
                    pendingAction = action
                    sheetPick = nil
                }
            }
            .pickEditor(target: $editPick)
            .alert(blockTitle, isPresented: blockBinding, presenting: blockTarget) { pick in
                Button("Block", role: .destructive) {
                    blockedRaw = LocalModeration.adding(pick.nickname, to: blockedRaw)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(blockFromReport
                     ? "You reported their nickname. Blocking hides every pick from them, and you can undo it from My Page."
                     : "You won't see their picks anymore. Undo it from My Page.")
            }
    }

    /// 메뉴 시트는 옛 `API.Pick`을 받는다. 쓰는 건 id·제목·닉네임·isMine뿐.
    private func legacy(_ card: API.PickCard) -> API.Pick {
        API.Pick(pickId: card.pickId,
                        title: session.pickTitles[card.pickId] ?? card.title,
                        nickname: card.nickname ?? "", isMine: card.isMine,
                        createdAt: card.publishedAt, trackCount: card.trackCount,
                        distinctArtistCount: 1, firstArtistName: "", firstTrackName: "",
                        thumbnails: [card.coverUrl], reactions: [:], myReaction: nil)
    }

    private func runPendingAction() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        switch action {
        case .reasons(let pick):
            stage = .reasons
            sheetPick = pick
        case .detail(let pick):
            stage = .detail
            sheetPick = pick
        case .edit(let pick):
            editPick = pick
        case .report(let pick, let reason, let detail):
            report(pick, reason: reason, detail: detail)
        case .block(let pick):
            blockFromReport = false
            blockTarget = pick
        case .delete(let pick):
            delete(pick)
        case .cancel:
            break
        }
    }

    private func report(_ pick: API.Pick, reason: String, detail: String?) {
        PostHogSDK.shared.capture("pick_reported", properties: [
            "reason": reason, "has_detail": detail != nil,
        ])
        hiddenRaw = LocalModeration.adding(String(pick.pickId), to: hiddenRaw)
        session.toast = DSToastItem(title: String(localized: "Thanks — we'll take a look."))
        Task { try? await session.api.send(.reportPick(id: pick.pickId, reason: reason, detail: detail)) }
        if reason == "NICKNAME" {
            blockFromReport = true
            blockTarget = pick
        }
    }

    private func delete(_ pick: API.Pick) {
        PostHogSDK.shared.capture("pick_deleted", properties: ["source": "picks"])
        Task {
            do {
                try await session.api.send(.deletePick(id: pick.pickId))
                session.deletedPickIds.insert(pick.pickId)
            } catch {
                session.toast = DSToastItem(title: String(localized: "Couldn't delete. Please try again."))
            }
        }
    }

    private var blockBinding: Binding<Bool> {
        Binding(get: { blockTarget != nil }, set: { if !$0 { blockTarget = nil } })
    }

    private var blockTitle: LocalizedStringKey {
        let nickname = blockTarget?.nickname ?? ""
        return blockFromReport ? "Block @\(nickname) too?" : "Block @\(nickname)"
    }
}

extension View {
    /// `target`에 카드를 넣으면 메뉴 시트가 뜬다(유저 픽만).
    func pickMenu(target: Binding<API.PickCard?>) -> some View {
        modifier(PickMenuHost(target: target))
    }
}

extension View {
    /// 내 픽 수정 시트(새 픽 설정과 같은 화면). **빈 노드에 단다** — 메뉴 시트와 같은 노드면 서로 잡아먹는다.
    func pickEditor(target: Binding<API.Pick?>) -> some View {
        background {
            Color.clear.sheet(item: target) { PickComposeView(editing: $0.pickId) }
        }
    }
}

// MARK: - 공유 링크

/// `https://dignify.web.app/pick/user/123`. 앱이 있으면 픽 상세, 없으면 `dignify-web/pick.html`(스토어 안내).
/// 그 페이지의 「앱에서 열기」는 `dignify://pick/user/123`으로 온다.
enum PickLink {
    static let host = "dignify.web.app"

    /// 주간 추천은 본인만 볼 수 있어 링크가 없다.
    static func url(kind: API.PickCard.Kind, id: Int) -> URL? {
        kind == .weekly ? nil : URL(string: "https://\(host)/pick/\(kind.rawValue)/\(id)")
    }

    /// 상세는 kind와 id로 서버에서 다시 받으므로 나머지는 빈 값이다.
    static func card(from url: URL) -> API.PickCard? {
        var parts = url.pathComponents.filter { $0 != "/" }
        if url.scheme == "dignify" {
            parts.insert(url.host ?? "", at: 0)
        } else if url.scheme != "https" || url.host != host {
            return nil
        }
        guard parts.count == 3, parts[0] == "pick",
              let kind = API.PickCard.Kind(rawValue: parts[1]), kind != .weekly,
              let id = Int(parts[2]), id > 0 else { return nil }
        return API.PickCard(kind: kind, pickId: id, title: nil, nickname: nil, isMine: false,
                            publishedAt: .now, trackCount: 0, genres: [], coverUrl: "", description: nil,
                            fireCount: 0, myFire: false, reason: nil, round: nil)
    }
}

/// 공유 시트의 「링크 복사」. 이미지와 URL을 같이 넘기면 인스타그램처럼 이미지만 받는 앱이
/// 목록에서 빠질 수 있어, 이미지는 그대로 두고 링크는 동작 하나로 얹는다.
final class CopyPickLinkActivity: UIActivity {
    private let link: URL
    private let onCopy: () -> Void

    init(link: URL, onCopy: @escaping () -> Void) {
        self.link = link
        self.onCopy = onCopy
        super.init()
    }

    override class var activityCategory: UIActivity.Category { .action }
    override var activityType: UIActivity.ActivityType? { .init("parkjju.dignify.copyPickLink") }
    override var activityTitle: String? { String(localized: "Copy link") }
    override var activityImage: UIImage? { UIImage(systemName: "link") }
    override func canPerform(withActivityItems activityItems: [Any]) -> Bool { true }
    override func perform() {
        UIPasteboard.general.url = link
        onCopy()
        activityDidFinish(true)
    }
}

extension AppSession {
    func copyLinkActivities(kind: API.PickCard.Kind, id: Int, location: String) -> [UIActivity] {
        guard let link = PickLink.url(kind: kind, id: id) else { return [] }
        return [CopyPickLinkActivity(link: link) { [weak self] in
            PostHogSDK.shared.capture("pick_link_copied", properties: [
                "pick_id": id, "kind": kind.rawValue, "location": location,
            ])
            self?.toast = DSToastItem(title: String(localized: "Link copied"))
        }]
    }
}

// MARK: - 줄바꿈 가운데 정렬(장르 칩)

struct CenteredFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].indices.isEmpty ? size.width : spacing + size.width
            if rows[rows.count - 1].width + extra > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            let last = rows.count - 1
            rows[last].width += rows[last].indices.isEmpty ? size.width : spacing + size.width
            rows[last].height = max(rows[last].height, size.height)
            rows[last].indices.append(index)
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
