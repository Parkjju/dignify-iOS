import SwiftUI
import PostHog

/// 픽 상세(1.4.0 신규). 카드 탭 = 여기. **진입해도 자동재생하지 않는다.**
/// 「전체 재생」 = 첫 곡부터, 곡 행 탭 = 그 곡부터 — 둘 다 기존 픽 재생(`FeedView(.pick)`).
/// 진입은 재생 수를 안 센다(`GET /picks/{kind}/{id}`). 유저 픽 재생 수는 재생할 때 `GET /picks/{id}`가 센다.
struct PickDetailView: View {
    let card: API.PickCard
    /// PostHog: 어디서 들어왔나·몇 번째 카드였나.
    let source: String
    let position: Int?

    @Environment(AppSession.self) private var session
    @State private var detail: API.PickBoardDetail?
    @State private var loadFailed = false
    /// 지워진 픽(공유 링크·옛 목록). 다시 시도해도 안 나오니 안내만 한다.
    @State private var isGone = false
    /// 재생 화면이 닫힌 뒤 로그인 시트를 띄울 것.
    @State private var signInAfterPlay = false
    @State private var others: [API.PickCard] = []
    @State private var playing: PickPlayback?
    @State private var next: PickRoute?
    @State private var trackDetail: TrackRef?
    @State private var shareImage: ShareImage?
    @State private var isPreparingShare = false
    @State private var descExpanded = false
    @State private var descFullHeight: CGFloat = 0
    @State private var descShownHeight: CGFloat = 0

    @AppStorage(LocalModeration.blockedKey) private var blockedRaw = ""
    @AppStorage(LocalModeration.hiddenPicksKey) private var hiddenRaw = ""

    private struct TrackRef: Identifiable { let id: Int }

    /// 서버가 준 최신 카드가 있으면 그것(🔥 수·제목이 더 새롭다).
    private var pick: API.PickCard { detail?.pick ?? card }
    private var title: String { PickBoard.title(pick, in: session) }

    var body: some View {
        // 상세·다른 픽을 다 받은 뒤에 한 번에 그린다. 카드 값으로 먼저 그리면 장르 칩·소개·곡 목록이
        // 차례로 끼어들며 화면이 출렁인다(프로필에서 들어올 땐 카드에 장르·소개가 아예 없다).
        // ZStack으로 정체성을 고정해야 분기가 바뀌어도 `.task`가 취소되지 않는다.
        ZStack {
            if detail != nil {
                ScrollView {
                    VStack(spacing: 0) {
                        hero
                        playRow.padding(.top, 24)
                        tracksSection.padding(.top, 32)
                        othersSection
                    }
                    .padding(.bottom, 40)
                }
                .ignoresSafeArea(edges: .top)
                .transition(.opacity)
            } else if isGone {
                Text("This pick was deleted")
                    .font(DSTypography.body)
                    .foregroundStyle(DSColor.textOnDarkSecondary)
            } else if loadFailed {
                Button { Task { await load() } } label: {
                    Label("Try again", systemImage: "arrow.clockwise").font(.system(size: 14))
                }
                .foregroundStyle(.white.opacity(0.75))
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DSColor.pickBackground)
        .pickNavigation(title: nil)
        .navigationDestination(item: $next) { PickRouteView(route: $0) }
        .fullScreenCover(item: $playing, onDismiss: {
            guard signInAfterPlay else { return }
            signInAfterPlay = false
            session.pendingSignIn = true
        }) { FeedView(mode: .pick($0)) }
        // 로그인 시트는 `MainTabView`가 띄운다 — 재생 화면이 덮고 있으면 못 올라오니 먼저 닫는다(게스트).
        .onChange(of: session.pendingSignIn) { _, wants in
            guard wants, playing != nil else { return }
            session.pendingSignIn = false
            signInAfterPlay = true
            playing = nil
        }
        .onChange(of: session.pickEditToken) { Task { await load() } }
        // 시트는 노드마다 하나(같은 노드에 둘이면 서로 잡아먹는다). 화면 밖으로 넓힌 스크롤 뷰가 아니라
        // 크기가 화면과 같은 빈 노드에 달아 제시 기준이 흔들리지 않게 한다.
        .background {
            Color.clear.sheet(item: $trackDetail) { TrackDetailView(trackId: $0.id) }
        }
        .background {
            Color.clear.sheet(item: $shareImage) {
                ShareSheet(items: [ImageShareSource(image: $0.image)],
                           activities: session.copyLinkActivities(kind: pick.kind, id: pick.pickId, location: "detail"))
            }
        }
        .task {
            guard detail == nil else { return }
            PostHogSDK.shared.capture("pick_detail_viewed",
                                      properties: PickBoard.properties(card, source: source, position: position))
            await load()
        }
    }

    // MARK: - Hero (Components › PickHero)

    private var hero: some View {
        VStack(spacing: 0) {
            PickCover(url: PickBoard.cover(pick, in: session))
                .frame(width: 180, height: 180)
                .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
            Text(title)
                .font(DSTypography.title1)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.top, 20)
            authorLine.padding(.top, 8)
            if let genres = detail?.genres, !genres.isEmpty {
                CenteredFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(genres, id: \.self) { genre in
                        Text(genre)
                            .font(DSTypography.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(DSColor.fillOnDarkSubtle, in: Capsule())
                            .overlay { Capsule().stroke(DSColor.strokeOnDark, lineWidth: 1) }
                    }
                }
                .padding(.top, 14)
            }
            if let description = pick.description, !description.isEmpty {
                descriptionView(description).padding(.top, 16)
            }
        }
        .padding(.horizontal, 20)
        // 위 여백 110 = 상태바 + 내비 아래(시안).
        .padding(.top, 110)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            // 흐린 커버(blur 40, 70%) — 아래로 지면색에 녹는다.
            PickCover(url: PickBoard.cover(pick, in: session), radius: 0)
                .frame(height: 420)
                .frame(maxWidth: .infinity)
                .blur(radius: 40)
                .opacity(0.7)
                .mask {
                    LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom)
                }
                .clipped()
                .allowsHitTesting(false)
        }
    }

    /// `@유저 • 🔥 300` — 🔥 수는 유저 픽만, 0이면 구분점째 안 그린다.
    private var authorLine: some View {
        let fire = session.fire(of: pick)
        return HStack(spacing: 8) {
            Text(PickBoard.author(pick))
                .font(DSTypography.bodySmall)
                .foregroundStyle(DSColor.textOnDarkSecondary)
                .lineLimit(1)
            if pick.kind == .user, fire.count > 0 {
                Circle().fill(DSColor.textOnDarkTertiary).frame(width: 3, height: 3)
                HStack(spacing: 3) {
                    Text(verbatim: PickReaction.primary).font(.system(size: 13))
                    Text(fire.count.formatted())
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
            }
        }
    }

    /// 3줄 + 「더보기」. **3줄을 넘을 때만** 붙는다 — 전체 높이(숨긴 사본)와 보이는 높이를 비교한다.
    private func descriptionView(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(DSTypography.bodySmall)
                .foregroundStyle(DSColor.textOnDarkSecondary)
                .lineLimit(descExpanded ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { descShownHeight = $0 }
                .background(alignment: .top) {
                    Text(text)
                        .font(DSTypography.bodySmall)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { descFullHeight = $0 }
                }
            if !descExpanded, descFullHeight > descShownHeight + 1 {
                Button("More") {
                    PostHogSDK.shared.capture("pick_description_expanded", properties: ["pick_id": pick.pickId])
                    withAnimation(.easeOut(duration: 0.25)) { descExpanded = true }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            }
        }
    }

    // MARK: - 재생 줄

    private var playRow: some View {
        HStack(spacing: 8) {
            Button { play(from: 0, mode: "all") } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill").font(.system(size: 14))
                    Text("Play all").font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(DSColor.brand, in: RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
            }
            .buttonStyle(PickPressStyle(scale: 0.98))
            .disabled(detail == nil)
            if pick.kind == .user {
                PickFireButton(card: pick, side: 56, location: "detail")
            }
            Button { Task { await share() } } label: {
                Group {
                    if isPreparingShare {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 56, height: 56)
                .background(DSColor.fillOnDarkSubtle, in: RoundedRectangle(cornerRadius: DSRadius.medium))
            }
            .buttonStyle(PickPressStyle(scale: 0.9))
            .disabled(detail == nil || isPreparingShare)
            .accessibilityLabel("Share")
        }
        .padding(.horizontal, 20)
    }

    // MARK: - 곡 목록 (Components › PickTrackRow)

    @ViewBuilder
    private var tracksSection: some View {
        if let tracks = detail?.tracks {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(tracks.count) tracks")
                    .font(DSTypography.title2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                        trackRow(track, index: index)
                    }
                }
            }
        }
    }

    private func trackRow(_ track: API.FeedItem, index: Int) -> some View {
        // 행마다 0.6초씩 엇갈려 출발, 가수 줄은 0.8초 더 늦게. 6행마다 다시 0부터 — 아래 행이 한참 뒤에 출발하지 않게.
        let delay = Double(index % 6) * 0.6
        return HStack(spacing: 12) {
            RemoteImage(url: track.artworkUrl.itunesArtworkURL(size: 200)) { DSColor.pickSurface }
                .aspectRatio(contentMode: .fill)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                MarqueeText(text: track.trackName, delay: delay)
                    .font(DSTypography.bodyMedium)
                    .foregroundStyle(.white)
                MarqueeText(text: track.artistName, delay: delay + 0.8)
                    .font(.system(size: 13))
                    .foregroundStyle(DSColor.textOnDarkTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                // 곡 상세는 로그인 유저용이다(피드의 `···`와 같다).
                if session.authState == .guest { session.requestSignIn(source: "track_detail") } else { trackDetail = TrackRef(id: track.trackId) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18))
                    .foregroundStyle(DSColor.textOnDarkSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More")
        }
        .padding(.vertical, 10)
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .contentShape(Rectangle())
        .onTapGesture { play(from: index, mode: "track") }
    }

    // MARK: - 다른 픽

    @ViewBuilder
    private var othersSection: some View {
        let shown = PickBoard.visible(others, blocked: blockedRaw, hidden: hiddenRaw,
                                      deleted: session.deletedPickIds)
        if !shown.isEmpty {
            // 유저 픽은 다른 픽이 3개 이상일 때만 전체보기(적은데 있으면 콘텐츠가 없어 보인다). 에디터·주간은 늘.
            let seeAll = pick.kind != .user || (detail?.otherCount ?? 0) >= 3
            VStack(alignment: .leading, spacing: 14) {
                PickSectionHeader(title: PickBoard.othersTitle(pick),
                                  onSeeAll: seeAll ? { next = .all(.others(pick)) } : nil)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, other in
                            PickTile(card: other, style: .mini,
                                     onOpen: { next = .detail(other, source: "detail_others", position: index) },
                                     onMenu: nil)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 40)
        }
    }

    // MARK: - Actions

    /// 상세와 다른 픽 첫 페이지를 나란히 받아 같이 넣는다. 다른 픽은 실패해도 화면은 연다(섹션만 없다).
    private func load() async {
        loadFailed = false
        async let detailRequest = session.api.send(.pickBoardDetail(kind: card.kind.rawValue, id: card.pickId),
                                                   as: API.PickBoardDetail.self)
        async let othersRequest = try? session.api.send(.pickOthers(kind: card.kind.rawValue, id: card.pickId, cursor: nil),
                                                        as: API.PickCardPage.self)
        do {
            let loaded = try await detailRequest
            let page = await othersRequest
            withAnimation(.easeOut(duration: 0.2)) {
                others = page?.items ?? []
                detail = loaded
            }
        } catch {
            _ = await othersRequest
            if case APIError.server("PICK_DOES_NOT_EXIST", _, _) = error, !isGone {
                isGone = true
                PostHogSDK.shared.capture("pick_unavailable", properties: [
                    "pick_id": card.pickId, "kind": card.kind.rawValue, "source": source,
                ])
            }
            loadFailed = true
        }
    }

    private func play(from index: Int, mode: String) {
        guard let detail else { return }
        // `source`·`position`은 정본 표에 없지만 같이 싣는다 — 옛 판독 쿼리의 `source != 'profile'` 규칙이 이걸 본다.
        var props = PickBoard.properties(card, source: source, position: position)
        props["mode"] = mode
        props["track_index"] = index
        PostHogSDK.shared.capture("pick_opened", properties: props)
        // 유저 픽은 곡을 다시 받는다 — 그 요청이 재생 수를 센다. 에디터·주간은 받아 둔 곡으로.
        playing = PickPlayback(kind: pick.kind, pickId: pick.pickId, nickname: pick.nickname,
                               start: index, tracks: pick.kind == .user ? nil : detail.tracks)
    }

    private func share() async {
        guard let detail, !isPreparingShare else { return }
        isPreparingShare = true
        defer { isPreparingShare = false }
        PostHogSDK.shared.capture("pick_shared", properties: [
            "pick_id": pick.pickId, "kind": pick.kind.rawValue, "location": "detail",
        ])
        guard let image = await PickShareCard.render(coverURL: PickBoard.cover(pick, in: session), title: title,
                                                     author: PickBoard.author(pick),
                                                     trackCount: detail.tracks.count, tracks: detail.tracks)
        else { return }
        shareImage = ShareImage(image: image)
    }
}
