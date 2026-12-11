import SwiftUI
import PostHog

/// 전체보기 3종. 1번(취향 맞춤) = 1열 큰 카드, 2번(새로 올라온)·다른 픽 = 2열 그리드. 페이지 10, 끝에서 3번째가 보이면 다음.
/// 1번은 서버가 같은 순서를 끝없이 반복해 내려 준다 — 카드 id에 바퀴(`round`)가 들어 있어 겹치지 않는다.
struct PickAllView: View {
    let section: PickAllSection

    @Environment(AppSession.self) private var session
    @State private var items: [API.PickCard] = []
    @State private var cursor: String?
    @State private var reachedEnd = false
    @State private var isPaging = false
    @State private var loadFailed = false
    @State private var showConnectionLost = false
    /// 받은 페이지 수 = 스크롤 깊이(PostHog).
    @State private var pages = 0
    @State private var next: PickRoute?
    @State private var menuTarget: API.PickCard?

    @AppStorage(LocalModeration.blockedKey) private var blockedRaw = ""
    @AppStorage(LocalModeration.hiddenPicksKey) private var hiddenRaw = ""

    private var visible: [API.PickCard] {
        PickBoard.visible(items, blocked: blockedRaw, hidden: hiddenRaw, deleted: session.deletedPickIds)
    }

    private var title: String {
        switch section {
        case .match: String(localized: "Picks that match your taste")
        case .latest: String(localized: "New picks")
        case .others(let card): PickBoard.othersTitle(card)
        }
    }

    var body: some View {
        ScrollView {
            Group {
                if case .match = section {
                    LazyVStack(spacing: 28) {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { index, card in
                            tile(card, style: .wide, position: index)
                        }
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                              spacing: 20) {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { index, card in
                            tile(card, style: .grid, position: index)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)

            if isPaging {
                ProgressView().tint(.white).padding(.bottom, 24)
            } else if loadFailed {
                Button("Try again") { Task { await loadMore() } }
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.bottom, 24)
            }
        }
        .background(DSColor.pickBackground)
        .pickNavigation(title: title)
        .navigationDestination(item: $next) { PickRouteView(route: $0) }
        .pickMenu(target: $menuTarget)
        .connectionLostPopup(isPresented: $showConnectionLost, screen: "pick_all")
        .task {
            guard items.isEmpty else { return }
            PostHogSDK.shared.capture("pick_all_viewed", properties: ["section": section.analyticsName])
            await loadMore()
        }
    }

    private func tile(_ card: API.PickCard, style: PickTile.Style, position: Int) -> some View {
        PickTile(card: card, style: style,
                 onOpen: { next = .detail(card, source: section.source, position: position) },
                 onMenu: card.kind == .user ? { menuTarget = card } : nil)
            .onAppear {
                // 끝에서 3번째 카드가 보이면 다음 페이지.
                if position >= visible.count - 3 { Task { await loadMore() } }
            }
    }

    private func loadMore() async {
        guard !reachedEnd, !isPaging else { return }
        isPaging = true
        // 스크롤할 때마다 자동으로 다시 부르므로, 끊긴 채로는 팝업을 처음 한 번만 띄운다.
        let alreadyFailed = loadFailed
        loadFailed = false
        defer { isPaging = false }
        let endpoint: Endpoint = switch section {
        case .match: .pickMatch(cursor: cursor)
        case .latest: .pickLatest(cursor: cursor)
        case .others(let card): .pickOthers(kind: card.kind.rawValue, id: card.pickId, cursor: cursor)
        }
        do {
            let page = try await session.api.send(endpoint, as: API.PickCardPage.self)
            // 서버가 반복을 내려 줘도 같은 id(바퀴까지 같음)가 또 오면 거른다 — ForEach id가 겹치면 행이 사라진다.
            let known = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { !known.contains($0.id) })
            cursor = page.nextCursor
            reachedEnd = page.nextCursor == nil || page.items.isEmpty
            pages += 1
            // 스크롤 깊이 = 받은 페이지 수(첫 페이지 포함).
            PostHogSDK.shared.capture("pick_all_paged", properties: [
                "section": section.analyticsName, "page": pages,
            ])
        } catch {
            loadFailed = true
            if !alreadyFailed, APIError.isConnectionFailure(error) { withAnimation { showConnectionLost = true } }
        }
    }
}
