import SwiftUI
import PostHog

/// 픽 지면(1.4.0, app-changes 「Picks 화면 개선 1.0」). 큰 제목 없이 두 섹션:
/// 「내 취향과 겹치는 Pick」(가로, 최대 10) · 「새로 올라온 Pick」(세로, 최신 10). 순서·제외 규칙은 서버(`GET /picks/home`)가 정한다.
/// 카드 탭 = 상세(바로 재생 아님), 길게 누르기 = 메뉴.
struct PickListView: View {
    @Environment(AppSession.self) private var session

    @State private var home: API.PickHome?
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var showCompose = false
    @State private var next: PickRoute?
    @State private var menuTarget: API.PickCard?

    @AppStorage(LocalModeration.blockedKey) private var blockedRaw = ""
    @AppStorage(LocalModeration.hiddenPicksKey) private var hiddenRaw = ""
    /// 푸시 소프트 프롬프트. **피드와 같은 플래그를 공유한다** — 한 유저에게 한 번이면 충분하다.
    @AppStorage("didOfferPush") private var didOfferPush = false
    @State private var showPushOffer = false
    /// 방금 픽을 올렸는가. 만들기 시트가 **완전히 닫힌 뒤** 토스트·알림 권유를 띄우려고 잠깐 들고 있는다.
    @State private var justCreatedPick = false

    private var match: [API.PickCard] { visible(home?.match ?? []) }
    private var latest: [API.PickCard] { visible(home?.latest ?? []) }

    private func visible(_ cards: [API.PickCard]) -> [API.PickCard] {
        PickBoard.visible(cards, blocked: blockedRaw, hidden: hiddenRaw, deleted: session.deletedPickIds)
    }

    var body: some View {
        // **`content`를 그대로 두고 `.task`를 붙이면 안 된다.** 조건 분기가 바뀔 때마다 뷰 정체성이 갈려
        // 진행 중이던 요청이 취소된다. ZStack 하나로 정체성을 고정한다.
        ZStack { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(DSColor.pickBackground)
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .bottom) { if home != nil, !(match.isEmpty && latest.isEmpty) { composeButton } }
            // 탭에 **도달한** 사람 수(앱 실행당 첫 진입).
            .task {
                PostHogSDK.shared.capture("pick_list_viewed")
                await load()
            }
            .navigationDestination(item: $next) { PickRouteView(route: $0) }
            .pickMenu(target: $menuTarget)
            // 게시 직후가 아니라 **시트가 닫힌 뒤**에 토스트·알림 권유. 시트 위에 띄우면 같이 사라진다.
            .sheet(isPresented: $showCompose, onDismiss: afterCompose) {
                PickComposeView {
                    justCreatedPick = true
                    await load(force: true)
                }
            }
            .overlay {
                if showPushOffer {
                    PushOptInPopup(
                        title: "Your pick is up",
                        message: "We'll let you know when someone drops a 🔥 on it.",
                        onAccept: {
                            PostHogSDK.shared.capture("push_optin_accepted", properties: ["source": "pick_created"])
                            session.requestPushAuthorization(source: "pick_created")
                            withAnimation { showPushOffer = false }
                        },
                        onDecline: {
                            PostHogSDK.shared.capture("push_optin_declined", properties: ["source": "pick_created"])
                            withAnimation { showPushOffer = false }
                        }
                    )
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && home == nil {
            PickHomeSkeleton()
        } else if loadFailed && home == nil {
            pullable { errorView }
        } else if match.isEmpty && latest.isEmpty {
            pullable { emptyView }
        } else {
            sections
        }
    }

    private var sections: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if !match.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        PickSectionHeader(title: String(localized: "Picks that match your taste")) {
                            openAll(.match)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(Array(match.enumerated()), id: \.element.id) { index, card in
                                    tile(card, style: .rail, source: "main_match", position: index)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
                if !latest.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        PickSectionHeader(title: String(localized: "New picks")) { openAll(.latest) }
                        LazyVStack(spacing: 16) {
                            ForEach(Array(latest.enumerated()), id: \.element.id) { index, card in
                                tile(card, style: .row, source: "main_latest", position: index)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.top, 16)
            // 떠 있는 만들기 버튼이 마지막 행을 가리지 않게.
            .padding(.bottom, 88)
        }
        .refreshable { await load(force: true) }
    }

    private func tile(_ card: API.PickCard, style: PickTile.Style, source: String, position: Int) -> some View {
        PickTile(card: card, style: style,
                 onOpen: { next = .detail(card, source: source, position: position) },
                 onMenu: card.kind == .user ? { menuTarget = card } : nil)
    }

    private func openAll(_ section: PickAllSection) {
        PostHogSDK.shared.capture("pick_see_all_tapped", properties: ["section": section.source])
        next = .all(section)
    }

    /// 당겨서 새로고침은 스크롤 뷰가 있어야 생긴다 — 빈 화면·오류 화면도 당겨지게.
    private func pullable<V: View>(@ViewBuilder _ view: () -> V) -> some View {
        ScrollView {
            view().containerRelativeFrame(.vertical)
        }
        .scrollBounceBehavior(.always)
        .refreshable { await load(force: true) }
    }

    private var emptyView: some View {
        VStack(spacing: 0) {
            Text(verbatim: "🎵")
                .font(.system(size: 32))
                .frame(width: 72, height: 72)
                .background(DSColor.pickSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding(.bottom, 20)
            Text("No picks yet")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
            Text("Put a few tracks together and send them out.")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.6))
                .lineSpacing(3)
                .padding(.top, 8)
            Button("Make a pick") { if requireAccount() { showCompose = true } }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .frame(height: 48)
                .background(DSColor.brand, in: RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
                .padding(.top, 24)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.bottom, 64)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var errorView: some View {
        VStack(spacing: 0) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.white.opacity(0.35))
                .padding(.bottom, 16)
            Text("Couldn't load")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
            Text("Please try again in a moment.")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 4)
            Button { Task { await load(force: true) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                    Text("Try again").font(.system(size: 14))
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 20)
                .frame(height: 40)
                .overlay { Capsule().stroke(.white.opacity(0.25), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
        }
        .multilineTextAlignment(.center)
        .padding(.bottom, 64)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 만들기 진입점(「새 픽」 떠 있는 버튼 그대로).
    private var composeButton: some View {
        Button {
            if requireAccount() { showCompose = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 14, weight: .bold))
                Text("New pick").font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(height: 48)
            .background(DSColor.brand, in: Capsule())
            .shadow(color: DSColor.brand.opacity(0.35), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 16)
    }

    // MARK: - Loading

    private func load(force: Bool = false) async {
        guard force || home == nil else { return }
        if !force { isLoading = true }
        loadFailed = false
        do {
            home = try await session.api.send(.pickHome, as: API.PickHome.self)
        } catch {
            // 취소는 실패가 아니다(탭을 옮기면 `.task`가 요청을 취소한다).
            var cancelled = false
            if let api = error as? APIError, case .transport(let underlying) = api {
                cancelled = (underlying as? URLError)?.code == .cancelled
            }
            if !cancelled { loadFailed = home == nil }
        }
        isLoading = false
    }

    // MARK: - After compose

    /// 시트가 닫힌 뒤: 토스트 「새 픽 업로드 성공!」 → 첫 픽이면 알림 권유.
    private func afterCompose() {
        guard justCreatedPick else { return }
        justCreatedPick = false
        session.toast = DSToastItem(title: String(localized: "New pick uploaded!"))
        // 첫 픽을 올린 직후에만 묻는다 — 반응 알림이 알릴 대상이 방금 생겼다.
        guard !didOfferPush, session.authState == .signedIn, !session.didShowPermissionPopup else { return }
        Task {
            guard await session.pushAuthorizationUndecided() else { return }
            PostHogSDK.shared.capture("push_optin_shown", properties: ["source": "pick_created"])
            didOfferPush = true
            session.didShowPermissionPopup = true
            withAnimation(.easeOut(duration: 0.2)) { showPushOffer = true }
        }
    }

    /// 게스트는 읽기·재생만. 게시는 로그인 시트로 보낸다.
    private func requireAccount() -> Bool {
        if session.authState == .guest {
            session.pendingSignIn = true
            return false
        }
        return true
    }
}

/// 내비 목적지 하나. 상세·전체보기가 서로를 계속 쌓는다.
struct PickRouteView: View {
    let route: PickRoute

    var body: some View {
        switch route {
        case .detail(let card, let source, let position):
            PickDetailView(card: card, source: source, position: position)
        case .all(let section):
            PickAllView(section: section)
        }
    }
}

/// 메인 로딩 골격. 두 섹션과 같은 치수라 도착해도 레이아웃이 덜 튄다.
private struct PickHomeSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            bar(width: 200, height: 22).padding(.horizontal, 20)
            HStack(spacing: 12) {
                ForEach(0..<2, id: \.self) { _ in bar(width: 185, height: 185) }
            }
            .padding(.horizontal, 16)
            bar(width: 140, height: 22).padding(.horizontal, 20).padding(.top, 32)
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 14) {
                    bar(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 8) {
                        bar(width: 160, height: 14)
                        bar(width: 110, height: 11)
                    }
                }
                .padding(.horizontal, 16)
            }
            Spacer()
        }
        .padding(.top, 16)
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: min(12, height / 2), style: .continuous)
            .fill(.white.opacity(0.08))
            .frame(width: width, height: height)
    }
}

// MARK: - Menu sheet

enum PickMenuAction {
    /// 1뎁스에서 "신고"를 고른 것. 실제 신고가 아니라 **2뎁스를 열라는 뜻**이다.
    case reasons(API.Pick)
    /// 취소 버튼. 닫기만 하면 되지만 케이스로 둬야 `onDismiss`가 분기 없이 한 길로 흐른다.
    case cancel
    /// "기타"를 고른 것. 사유를 직접 받아야 해서 3뎁스(입력 폼)를 연다.
    case detail(API.Pick)
    /// 내 픽의 "제목 수정"을 고른 것. 실제 수정이 아니라 **입력 폼을 열라는 뜻**이다.
    case rename(API.Pick)
    /// 입력 폼에서 저장을 누른 것. 마지막 인자가 nil이면 제목을 지운다(폴백으로 돌아간다).
    case renamed(API.Pick, String?)
    /// 마지막 인자는 유저가 직접 쓴 사유. `OTHER`에서만 채워진다.
    case report(API.Pick, String, String?)
    case block(API.Pick)
    case delete(API.Pick)
}

/// `···` 메뉴. **`Menu`(팝오버)가 아니라 시트다** — 팝오버 앵커가 `LazyVStack` 안에서
/// 옛 좌표에 묶여 스크롤한 뒤 엉뚱한 자리에 떴다. 시트는 애초에 앵커가 없다.
///
/// 1뎁스(동작)와 2뎁스(신고 사유)는 **같은 시트를 닫았다 다시 여는** 방식이다.
/// 한 시트 안에서 내용만 갈아끼우면 높이가 툭 바뀌면서 어디서 온 화면인지가 안 읽힌다.
/// 전환 안전성은 `.sheet(onDismiss:)`가 보장한다 — 닫힘이 끝난 뒤에만 다음 것을 연다.
struct PickMenuSheet: View {
    enum Stage { case actions, reasons, detail, rename }

    let pick: API.Pick
    let stage: Stage
    let choose: (PickMenuAction) -> Void
    /// 제목 수정 플레이스홀더. nil이면 옛 카드의 폴백 제목(1.4.0 카드엔 폴백 재료가 없다).
    var placeholder: String? = nil

    /// 3뎁스(기타 사유) 입력. 서버 `detail VARCHAR(200)`과 맞춘 상한.
    @State private var detailText = ""
    /// 제목 수정 입력. 상한은 작성 화면과 같은 `PickTitle.maxLength`(30 grapheme).
    @State private var titleText = ""
    @FocusState private var focused: Bool
    private let maxLength = 200

    private var rowCount: Int {
        switch stage {
        case .reasons: 3
        // 내 픽 = 제목 수정·삭제, 남의 픽 = 신고·차단. 양쪽 다 두 줄이라 분기가 필요 없다.
        case .actions: 2
        case .detail, .rename: 0
        }
    }

    /// **실측하지 않는다.** `GeometryReader`로 재면 시트 높이가 콘텐츠 제안에 다시 영향을 줘서
    /// 값이 안 잡히는 순간 `.large`로 눌러앉는다(실제로 그렇게 떴다). 행이 1~3개뿐이라 셈이 더 싸다.
    /// 상수를 고치면 높이도 같이 맞아야 하므로 `Metrics` 한자리에 모아둔다.
    private var sheetHeight: CGFloat {
        // 입력 폼은 행 구조가 아니다. `ArtistRequestSheet`의 280에서 입력창이 2줄이라
        // 한 줄분(+22)만 더 준다 — 그 시트와 같아 보이게 하는 게 목적이다.
        if stage == .detail { return 302 }
        // 제목은 한 줄이라 입력창이 신고 사유(2줄)보다 낮다. 글자 수 표시 한 줄분(+20)만 더 준다.
        if stage == .rename { return 272 }
        return Metrics.top + CGFloat(rowCount) * Metrics.row
            + Metrics.gap + Metrics.cancel + Metrics.bottom
    }

    private enum Metrics {
        /// 드래그 인디케이터가 쓰는 위쪽 여백.
        static let top: CGFloat = 24
        static let row: CGFloat = 60
        static let gap: CGFloat = 16
        static let cancel: CGFloat = 56
        /// 홈 인디케이터에 취소 버튼이 닿지 않게.
        static let bottom: CGFloat = 24
        /// 라벨은 32, 구분선·취소 버튼은 16. 글이 선보다 안쪽에 들어가야 행으로 읽힌다.
        static let labelInset: CGFloat = 32
        static let edgeInset: CGFloat = 16
    }

    var body: some View {
        Group {
            if stage == .detail {
                // 여백은 `ArtistRequestSheet`와 똑같이 사방 24 한 번으로 준다.
                // 바깥에서 top/bottom을 또 주면 그 시트와 수치가 어긋난다.
                detailForm.padding(24)
            } else if stage == .rename {
                renameForm.padding(24)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    rows
                    Spacer(minLength: Metrics.gap)
                    cancelButton
                }
                .padding(.top, Metrics.top)
                .padding(.bottom, Metrics.bottom)
            }
        }
        // 위로 붙인다. 안 주면 짧은 콘텐츠가 시트 한가운데에 떠서 위아래가 휑해진다.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(sheetHeight)])
        // 입력 폼엔 안 띄운다 — `ArtistRequestSheet`에도 없고, 인디케이터가 차지하는
        // 위 20pt 때문에 제목 시작 높이가 그 시트와 어긋난다.
        .presentationDragIndicator(stage == .detail || stage == .rename ? .hidden : .visible)
        // 지면·카드보다 한 단 밝게. 카드와 같은 색이면 시트가 지면에 눌어붙어 보인다.
        .presentationBackground(DSColor.pickElevated)
        .presentationCornerRadius(28)
        .preferredColorScheme(.dark)
    }

    /// 기타 사유 입력. `ArtistRequestSheet`와 같은 구성(제목 → 설명 → 입력 → 전송)이고
    /// 색만 다크로 바꿨다. 다른 폼을 새로 발명할 이유가 없다.
    private var detailForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What happened?")
                .font(DSTypography.title2)
                .foregroundStyle(.white)
            Text("Tell us what's wrong. We read every report.")
                .font(DSTypography.body)
                .foregroundStyle(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)

            // 아티스트 이름은 한 줄이면 되지만 신고 사유는 서술이라 2줄을 미리 비워둔다.
            // 높이는 `frame`으로 못 박는다 — 줄 수에 따라 폼이 자라면 고정 detent와 어긋난다.
            TextField("", text: $detailText, prompt: detailPrompt, axis: .vertical)
                .font(DSTypography.body)
                .foregroundStyle(.white)
                .focused($focused)
                .lineLimit(2, reservesSpace: true)
                .onChange(of: detailText) { _, new in
                    if new.count > maxLength { detailText = String(new.prefix(maxLength)) }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(height: 68, alignment: .top)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            Button {
                let trimmed = detailText.trimmingCharacters(in: .whitespacesAndNewlines)
                choose(.report(pick, "OTHER", trimmed.isEmpty ? nil : trimmed))
            } label: {
                Text("Send")
                    .font(DSTypography.bodyMedium)
                    // 밝은 보라 위엔 흰 글씨가 안 읽힌다. 지면색을 글자로 되돌려 쓴다.
                    .foregroundStyle(DSColor.pickBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(DSColor.pickAccent.opacity(canSend ? 1 : 0.35),
                                in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(!canSend)
        }
        // 여백은 호출부의 `.padding(24)` 하나뿐이다. 여기서 또 주면 좌우만 48이 된다.
        .onAppear { focused = true }
    }

    /// 제목 수정. **곡 구성은 안 건드린다** — 삭제 후 재게시는 `pick_id`가 바뀌어 반응이 통째로 날아간다.
    /// 폼 구성은 `detailForm`과 같고, 입력이 한 줄이라 글자 수 표시가 붙는다(작성 화면과 같은 규칙).
    private var renameForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Edit title")
                    .font(DSTypography.title2)
                    .foregroundStyle(.white)
                Spacer()
                Text(verbatim: "\(titleText.count) / \(PickTitle.maxLength)")
                    .font(.system(size: 12))
                    .foregroundStyle(titleText.count >= PickTitle.maxLength
                                     ? DSColor.destructive : .white.opacity(0.35))
                    .monospacedDigit()
            }

            // 플레이스홀더 = 비웠을 때 실제로 나올 제목. 작성 화면과 같은 규칙이라
            // "비우면 이렇게 된다"를 따로 설명할 필요가 없다.
            TextField("", text: $titleText, prompt: renamePrompt)
                .font(DSTypography.body)
                .foregroundStyle(.white)
                .tint(DSColor.pickAccent)
                .focused($focused)
                .onChange(of: titleText) { _, new in
                    // Swift는 grapheme, Postgres varchar는 code point로 센다 — 길이 합의는
                    // 포기하고 클라가 30에서 자르고 서버는 컬럼 상한만 지킨다.
                    if new.count > PickTitle.maxLength {
                        titleText = String(new.prefix(PickTitle.maxLength))
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            Button {
                choose(.renamed(pick, PickTitle.normalized(titleText)))
            } label: {
                Text("Save")
                    .font(DSTypography.bodyMedium)
                    .foregroundStyle(DSColor.pickBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(DSColor.pickAccent, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        // 비워서 저장할 수 있다 — 그건 실수가 아니라 "제목을 지우고 폴백으로 돌린다"는 뜻이다.
        .onAppear {
            titleText = pick.title ?? ""
            focused = true
        }
    }

    private var renamePrompt: Text {
        Text(placeholder ?? PickTitle.fallback(for: pick)).foregroundColor(.white.opacity(0.35))
    }

    /// 플레이스홀더는 흰색이 아니라 옅게. `prompt:`로 넘겨야 색을 줄 수 있다.
    private var detailPrompt: Text {
        Text("Tell us what's wrong").foregroundColor(.white.opacity(0.35))
    }

    /// **비워서 보낼 수 없다.** 기타는 사유가 본문에만 있어서, 빈 채로 오면 운영자가 볼 게 없다.
    private var canSend: Bool {
        !detailText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var rows: some View {
        switch stage {
        case .reasons:
            row("Inappropriate nickname") { choose(.report(pick, "NICKNAME", nil)) }
            divider
            row("Inappropriate content") { choose(.report(pick, "CONTENT", nil)) }
            divider
            // 사유를 직접 받는다 — 이것만 한 단계 더 간다.
            row("Something else") { choose(.detail(pick)) }
        case .actions:
            if pick.isMine {
                // 곡 구성은 없다 — 제목만 고칠 수 있다(§3). 곡을 바꾸는 건 삭제 후 재게시고,
                // 그러면 `pick_id`가 바뀌어 붙어 있던 반응이 통째로 날아간다.
                row("Edit title") { choose(.rename(pick)) }
                divider
                row("Delete", destructive: true) { choose(.delete(pick)) }
            } else {
                row("Report") { choose(.reasons(pick)) }
                divider
                // 닉네임이 20자까지 온다. 끝을 자르면 ko에서 "차단"이, 앞을 자르면 en에서
                // "Block"이 통째로 날아간다 — 가운데를 잘라야 동사가 양쪽 다 살아남는다.
                row("Block @\(pick.nickname)", destructive: true, truncation: .middle) {
                    choose(.block(pick))
                }
            }
        case .detail, .rename:
            // 입력 폼은 `detailForm`/`renameForm`이 그린다. 여기까지 오지 않는다.
            EmptyView()
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(.white.opacity(0.08))
            .frame(height: 1)
            .padding(.horizontal, Metrics.edgeInset)
    }

    /// 아무것도 안 고르고 닫기. 아래로 쓸어도 닫히지만, **파괴적 항목만 있는 시트에서
    /// 빠져나갈 길이 제스처뿐이면 유저가 갇힌 것처럼 느낀다.**
    private var cancelButton: some View {
        Button { choose(.cancel) } label: {
            Text("Cancel")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: Metrics.cancel)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Metrics.edgeInset)
    }

    /// 라벨은 `LocalizedStringKey`로 받는다 — `String`이면 현지화가 조용히 죽는다.
    private func row(_ text: LocalizedStringKey,
                     destructive: Bool = false,
                     truncation: Text.TruncationMode = .tail,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(destructive ? DSColor.destructive : .white)
                .lineLimit(1)
                .truncationMode(truncation)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Metrics.labelInset)
                .frame(height: Metrics.row)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Card

/// 뉴스 피드형 카드: **헤더(누가·언제·`···`) → 제목 → 미디어 → 버블 행.**
/// 라운드 24pt 카드로 돌아왔지만 이전 상자와는 다르다 — 안쪽 요소가 카드 폭을 꽉 쓰고,
/// 반응은 억지로 낀 아이콘이 아니라 **버블(알약 칩)** 안에 들어가 배경을 갖는다.
/// 인터랙션은 **구조로 가른다**: 미디어만 탭 제스처를 갖고, 버블·`···`는 형제 노드다.
struct PickCard: View {
    let pick: API.Pick
    let zoomNamespace: Namespace.ID
    let onPlay: () -> Void
    /// nil이면 반응 버블이 **표시 전용**이 된다(프로필의 내 픽 섹션 — 할 수 있는 건 조회와 삭제뿐).
    let onReact: ((String) -> Void)?
    let onMenu: () -> Void

    @Environment(AppSession.self) private var session
    /// 렌더가 끝난 공유 카드. 시트는 카드마다 하나씩 붙지만 뜨는 건 누른 카드 하나뿐이다
    /// (화면 루트에 몰면 이 파일의 `.sheet` 세 개와 서로 잡아먹는다).
    @State private var shareImage: ShareImage?
    @State private var isPreparingShare = false

    private var title: String { pick.title ?? PickTitle.fallback(for: pick) }

    /// 곡 목록은 목록 응답에 없어서 재생용 상세를 한 번 더 부른다. 실패하면 곡 줄 없이
    /// 커버·제목만으로 렌더한다 — 공유가 통째로 막히는 것보다 낫다.
    private func prepareShare() async {
        guard !isPreparingShare else { return }
        isPreparingShare = true
        defer { isPreparingShare = false }
        // 시트를 연 순간만 잡는다. 실제로 어디에 올렸는지는 시스템이 안 알려준다.
        PostHogSDK.shared.capture("pick_shared")
        let detail = try? await session.api.send(.pickDetail(id: pick.pickId), as: API.PickDetail.self)
        guard let image = await PickShareCard.render(pick: pick, tracks: detail?.items ?? []) else { return }
        shareImage = ShareImage(image: image)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            // 제목이 미디어 **위**에 온다 — 커버를 보기 전에 무슨 묶음인지 읽힌다.
            // 줄 수 제한 없음: 입력이 30 grapheme으로 잘리고 폴백 제목도 길어야 두어 줄이라
            // 카드 높이가 들쭉날쭉해질 여지가 작다. 말줄임보다 다 보여주는 쪽이 낫다.
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            media
            bubbleRow
        }
        .padding(14)
        .background(DSColor.pickSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 16)
        .sheet(item: $shareImage) { ShareSheet(items: [ImageShareSource(image: $0.image)]) }
    }

    /// 작성자가 맨 위 한 줄. `···`는 원형 버튼으로 오른쪽 끝 — 아트워크 위에 얹지 않는다.
    private var header: some View {
        HStack(spacing: 6) {
            // 아바타(닉네임 첫 글자 원)는 뺐다. 대부분이 `digger_` 프리픽스 자동 닉네임이라
            // 모든 카드에 같은 `D`가 찍혀 **구분이 아니라 반복**만 만들어냈다.
            // 원을 없앤 자리는 두 줄을 한 줄로 합쳐 메운다 — 두 줄짜리 텍스트 블록은
            // 애초에 42pt 원의 높이를 맞추려고 있던 것이라, 원이 빠지면 같이 빠져야 한다.
            Text(verbatim: "@\(pick.nickname)")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
            // 운영자 표시. 닉네임을 못 밀어내게 `layoutPriority`는 안 준다 — 닉네임이 길면
            // 닉네임이 잘리고 씰은 남는다(씰은 폭이 고정이라 잘릴 수가 없다).
            if pick.isOfficial == true {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(DSColor.pickAccent)
                    .accessibilityLabel("Official")
            }
            Text(verbatim: "·")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.3))
            Text(pick.createdAt.formatted(.relative(presentation: .named)))
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
                // 닉네임이 20자까지 오므로, 줄이 넘치면 짧고 사실인 쪽(시간)을 지킨다.
                .layoutPriority(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            overflowMenu
        }
    }

    /// 카드 폭을 꽉 채우는 220pt 미디어. 배경은 1번 곡 커버를 크게 흐린 것 —
    /// 픽마다 색이 달라 그 픽의 것으로 읽히고, 단색 블록처럼 비어 보이지 않는다.
    private var media: some View {
        ZStack {
            // 옵셔널 체이닝이면 `URL??`가 돼 AsyncImage에 안 들어간다.
            AsyncImage(url: pick.thumbnails.first.flatMap { $0.itunesArtworkURL(size: 400) }) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                DSColor.pickBackground
            }
            .blur(radius: 28)
            // 흐린 커버가 밝으면 위에 얹은 커버 스택과 대비가 죽는다.
            .overlay(Color.black.opacity(0.45))
            PickThumbnailStack(urls: pick.thumbnails, trackCount: pick.trackCount)
                .pickZoomSource(id: pick.pickId, in: zoomNamespace)
        }
        // 높이는 비율이 아니라 고정값이다. `aspectRatio(.fit)`는 세로 제안이 없는 ScrollView
        // 안에서 자식 이상 크기를 물고 폭이 줄어들 수 있다.
        // `maxWidth`와 `height`는 한 호출에 못 섞으므로 min/max를 같은 값으로 묶는다.
        .frame(maxWidth: .infinity, minHeight: 220, maxHeight: 220)
        // blur는 프레임 밖으로 번진다 — 자르는 김에 모서리도 여기서 깎는다.
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
    }

    /// 버블 행 — 반응·곡 수는 왼쪽, 공유는 오른쪽 끝.
    /// 반응만 버튼이고 곡 수는 표시다. 버블이 배경을 갖는 덕에 이모지가 지면에 겉돌지 않는다.
    private var bubbleRow: some View {
        let count = pick.reactions[PickReaction.primary] ?? 0
        let mine = pick.myReaction == PickReaction.primary
        return HStack(spacing: 8) {
            Group {
                if let onReact {
                    Button { onReact(PickReaction.primary) } label: {
                        reactionBubble(count: count, mine: mine)
                    }
                    .buttonStyle(.plain)
                } else {
                    reactionBubble(count: count, mine: mine)
                }
            }
            .animation(.easeOut(duration: 0.15), value: mine)
            .accessibilityLabel(PickReaction.label)
            .accessibilityValue(Text(verbatim: "\(count)"))
            .accessibilityAddTraits(mine ? .isSelected : [])

            // 곡 수는 표시 전용이라 **알약을 안 씌운다.** 같은 버블을 두르면 누르면 뭔가
            // 일어날 것처럼 보인다 — 이 행에서 배경 있는 것만 버튼이라는 규칙을 만든다.
            HStack(spacing: 5) {
                Image(systemName: "music.note").font(.system(size: 12, weight: .semibold))
                // 단위까지 붙여야 숫자가 뭘 세는지가 아이콘 해석에 안 기댄다.
                Text("\(pick.trackCount) tracks")
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.45))
            .padding(.leading, 4)

            playCountLabel

            Spacer(minLength: 0)

            // 9:16 이미지 카드로 내보낸다. 텍스트만 보내면 받는 쪽엔 곡이 하나도 안 보이고,
            // 픽을 열어줄 웹 페이지가 없어서 링크로도 못 만든다(`PickShareCardView`).
            Button { Task { await prepareShare() } } label: {
                bubble {
                    if isPreparingShare {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            // 심볼 무게중심이 아래로 처져 보여서 1pt 올린다.
                            .offset(y: -1)
                    }
                }
                .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .disabled(isPreparingShare)
            .accessibilityLabel("Share")
        }
    }

    /// 이 아래면 아예 안 그린다. **"3번 재생됨"은 0보다 나쁜 신호다** — 창작자에게
    /// 도달을 보여주려고 넣은 자리가 안 읽혔다는 통보가 된다.
    private static let playCountFloor = 5

    /// 곡 수와 같은 규칙: 표시 전용이라 알약을 안 씌운다(배경 있는 것만 버튼).
    @ViewBuilder
    private var playCountLabel: some View {
        if let plays = pick.playCount, plays >= Self.playCountFloor {
            HStack(spacing: 5) {
                Image(systemName: "play.fill").font(.system(size: 11, weight: .semibold))
                Text("\(plays) plays")
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.45))
            .padding(.leading, 10)
        }
    }

    private func reactionBubble(count: Int, mine: Bool) -> some View {
        bubble(tinted: mine) {
            Text(verbatim: PickReaction.primary).font(.system(size: 15))
            // 카운트 0이면 숫자를 안 그린다 — "0"은 비어 있다는 사실을 굳이 읽어주는 숫자다.
            if count > 0 {
                Text(verbatim: "\(count)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(mine ? DSColor.brand : .white.opacity(0.8))
                    .lineLimit(1)
            }
        }
    }

    /// 버블 하나. 알약 배경이 있으니 이모지도 "얹힌 스티커"가 아니라 칩 내용물로 읽힌다.
    private func bubble<Content: View>(tinted: Bool = false,
                                       @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6, content: content)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(tinted ? DSColor.brand.opacity(0.18) : .white.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
    }

    /// `Menu`가 아니라 그냥 버튼이다. **`Menu`의 팝업은 스크롤한 뒤 엉뚱한 자리에 떴다** —
    /// `LazyVStack` 안에서 앵커가 옛 좌표에 묶인다. 항목을 목록 밖(화면 아래 고정)에서
    /// 띄우면 앵커라는 개념 자체가 없어져 문제가 사라진다.
    private var overflowMenu: some View {
        Button(action: onMenu) {
            // 원형 배경을 없앴다. 36pt 원이 헤더 행 높이를 혼자 결정해서 닉네임 위아래로
            // 빈 9pt씩이 생겼고, 그게 아바타를 뺀 뒤 "허전한" 간격의 정체였다.
            // ponytail: 28pt는 44pt 권장보다 작다. 빈도 낮은 보조 메뉴라 감수 — 오탭이 보고되면 32로.
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 34, height: 28, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }
}

/// 겹친 스택 썸네일. 1번 곡이 맨 앞·정위치고, 뒤 장은 오른쪽 아래로 밀리며 조금씩 눕는다.
/// 4곡 이상이면 앞 3장 + 맨 앞 장 위에 `+N`.
struct PickThumbnailStack: View {
    let urls: [String]
    let trackCount: Int

    /// 세로 카드에선 아트워크가 주인공이라 크게 잡고, 대신 겹침을 줄여 옆으로 넓게 편다.
    /// 3장이면 폭 230 — 카드 좌우에 여백이 남아 가운데 정렬이 눈에 보인다.
    private let side: CGFloat = 150
    private let shiftX: CGFloat = 40
    private let shiftY: CGFloat = 0
    /// 판이 커진 만큼 각도는 줄인다. 큰 커버가 많이 기울면 촌스럽다.
    private let tilt: Double = 4

    var body: some View {
        let shown = Array(urls.prefix(3))
        let extra = trackCount - shown.count
        ZStack(alignment: .topLeading) {
            // 뒤 장부터 그려야 1번 곡이 맨 위에 온다.
            ForEach(Array(shown.enumerated()).reversed(), id: \.offset) { index, url in
                // 진행도 0…1. 장이 2장이면 뒤 한 장이 끝까지 눕고, 3장이면 절반씩 나눠 눕는다.
                let t = shown.count > 1 ? CGFloat(index) / CGFloat(shown.count - 1) : 0
                // 아트워크 원본이 100×100이라 100pt@3x(300px)에선 뭉갠다 → 400으로 올려 받는다.
                AsyncImage(url: url.itunesArtworkURL(size: 400)) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    // 이 스택은 다크(목록)와 라이트(만들기 시트) 양쪽에 쓰인다.
                    // 중립 회색이라야 어느 배경에서도 자리를 잡아준다.
                    Color.gray.opacity(0.25)
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.large, style: .continuous))
                .overlay {
                    // 남은 곡 수는 맨 앞 장 한가운데. 스택 전체가 "몇 곡짜리 묶음"이라는
                    // 하나의 오브젝트로 읽힌다.
                    if index == 0, extra > 0 {
                        ZStack {
                            Color.black.opacity(0.5)
                            Text(verbatim: "+\(extra)")
                                .font(.system(size: 26, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: DSRadius.large, style: .continuous))
                    }
                }
                // 그림자가 깊이를 만든다 — 앞 장이 더 떠 보인다.
                .shadow(color: .black.opacity(index == 0 ? 0.18 : 0.09),
                        radius: index == 0 ? 9 : 4, y: index == 0 ? 6 : 2)
                .rotationEffect(.degrees(t * tilt))
                .offset(x: t * shiftX, y: t * shiftY)
            }
        }
        .frame(width: side + shiftX * CGFloat(max(0, shown.count - 1)),
               height: side + 10,
               alignment: .leading)
    }
}

// MARK: - Zoom transition (iOS 18+)

/// 카드 아트워크가 커지면서 재생 화면으로 이어지는 전환. 재생 화면은 검은 풀스크린이라
/// "확대 + 뒤가 어두워짐"이 전환 하나로 만들어진다. 17에선 기본 전환으로 조용히 폴백한다.
extension View {
    @ViewBuilder
    func pickZoomSource(id: Int, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func pickZoomTransition(id: Int, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}
