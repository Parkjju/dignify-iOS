import SwiftUI
import PostHog

/// 픽 만들기 — 하입한 곡을 **날짜별 리스트**로 훑으며 고른다. 행 탭은 프리뷰 재생이고
/// 선택은 오른쪽 배지다(`PickTrackRow`). 배지는 체크가 아니라 **번호**(선택순 = 재생순).
///
/// 아트워크 그리드에서 리스트로 바꾼 이유: 그리드는 *이미 아는 곡*을 찾을 때 빠른데
/// 하입 목록은 대부분 기억나지 않는 곡이다. 날짜가 "그날 뭘 파고 있었는지"라는 맥락을 주고,
/// 재생이 회상을 마무리한다. 작성화면을 열고 85%가 아무것도 못 내고 나가던 구간이 여기다.
///
/// 소스는 탭/세그먼트가 아니라 **검색창 상태**로 갈린다: 비어 있으면 하입 목록,
/// 검색을 확정하면 결과 목록. 선택은 소스가 바뀌어도 유지된다.
struct PickComposeView: View {
    /// 수정할 내 픽. nil = 새 픽. 수정은 곡 고르기 없이 설정 화면만 쓴다.
    let editingId: Int?
    /// 게시 성공 후 목록을 다시 받게 한다.
    let onCreated: () async -> Void

    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var crate: [PickTrack] = []
    @State private var crateCursor: Int?
    @State private var crateLoaded = false
    @State private var isPagingCrate = false

    @State private var searchText = ""
    /// 확정된 검색어. 비어 있으면 하입 목록을 본다.
    @State private var activeQuery = ""
    @State private var results: [PickTrack] = []
    /// 검색 결과도 하입 목록과 똑같이 페이지가 있다(10개씩). nil이면 더 없음.
    @State private var searchCursor: String?
    @State private var isSearching = false
    @State private var isPagingSearch = false
    @State private var showRequestSheet = false

    /// 선택 순서가 곧 재생 순서라 Set이 아니라 배열.
    @State private var selected: [PickTrack] = []
    @State private var showTitleStep = false
    @State private var titleText = ""
    @State private var isPosting = false
    @State private var errorMessage: String?
    /// 「올리기」 실패. 시트는 그대로 두고(입력 유지) 토스트만 — 다시 누르면 재시도.
    /// 시트가 `MainTabView` 토스트를 덮으므로 이 화면이 직접 그린다.
    @State private var postFailToast: DSToastItem?
    /// 한 줄 소개(선택). 최대 100자·줄바꿈 3개 — 서버도 같은 규칙으로 막는다.
    @State private var descText = ""
    /// 고른 곡의 앨범(안 고르면 첫 곡) 또는 「내 사진」 한 장.
    @State private var cover: ComposeCover = .album(trackId: nil)
    @State private var editLoadFailed = false
    /// 수정 화면에 들어올 때의 값. 무엇을 바꿨는지 `pick_edited`에 싣는다.
    @State private var original: (title: String, desc: String, cover: ComposeCover)?
    /// 새 픽 설정에서 ≡로 순서를 바꿨나(PostHog `reordered`).
    @State private var reordered = false
    @State private var showCoverPicker = false
    /// 「올리기」 때 서버가 사진을 검수로 막았다(422 `PICK_COVER_BLOCKED`).
    @State private var showCoverBlocked = false
    @State private var showConnectionLost = false
    @FocusState private var focusedField: SettingsField?
    /// 한 번에 한 곡만 무는 단발 미리듣기. `onListen`을 안 붙였으므로 청취 집계에 안 들어간다 —
    /// 여긴 곡을 고르는 자리지 듣는 자리가 아니라서 피드 청취율을 오염시키면 안 된다.
    @State private var audio = FeedAudioController()

    private let maxTracks = 30

    init(editing pickId: Int? = nil, onCreated: @escaping () async -> Void = {}) {
        editingId = pickId
        self.onCreated = onCreated
    }

#if DEBUG
    /// 프리뷰 시드. crateLoaded를 세워두면 `.task`의 loadCrate()가 즉시 반환한다.
    init(previewCrate: [PickTrack]) {
        editingId = nil
        onCreated = {}
        _crate = State(initialValue: previewCrate)
        _crateLoaded = State(initialValue: true)
    }
#endif

    /// 목록 한 덩어리. 날짜 그룹이면 제목이 있고, 검색 결과면 없다.
    private struct ListSection: Identifiable {
        let id: String
        let title: String?
        let tracks: [PickTrack]
    }

    /// 검색에서 고른 비하입 곡은 `hypedAt`이 없어서 날짜 그룹에 낄 자리가 없다.
    /// 맨 위에 따로 세워두지 않으면 검색어를 지우는 순간 목록에서 사라져 어디로 갔는지 알 수 없다.
    private var sections: [ListSection] {
        guard activeQuery.isEmpty else {
            return [ListSection(id: "results", title: nil, tracks: results)]
        }
        let crateIds = Set(crate.map(\.trackId))
        let added = selected.filter { !crateIds.contains($0.trackId) }
        let days = HypeGrouping.byDay(crate, date: { $0.hypedAt ?? .distantPast }).map {
            ListSection(id: "\($0.day.timeIntervalSince1970)",
                        title: $0.day.formatted(date: .long, time: .omitted),
                        tracks: $0.items)
        }
        guard !added.isEmpty else { return days }
        return [ListSection(id: "added",
                            title: String(localized: "Added from search"),
                            tracks: added)] + days
    }

    /// 페이지네이션 트리거가 물 마지막 행. 섹션이 아니라 **행** 기준이어야 한다 —
    /// 날짜 그룹 id는 startOfDay라 새 페이지가 전부 같은 날이면 값이 그대로다(1.0.9 버그와 같은 함정).
    private var listItems: [PickTrack] { sections.flatMap(\.tracks) }

    var body: some View {
        if editingId != nil { editor } else { composer }
    }

    private var editor: some View {
        NavigationStack {
            ZStack {
                if !selected.isEmpty {
                    titleStep
                } else if editLoadFailed {
                    Button { Task { await loadEditing() } } label: {
                        Label("Try again", systemImage: "arrow.clockwise")
                    }
                    .tint(DSColor.textSecondary)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DSColor.background)
            .navigationTitle("Edit pick")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.tint(DSColor.textSecondary)
                }
            }
        }
        .interactiveDismissDisabled(isPosting)
        .task { await loadEditing() }
    }

    private var composer: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DSSearchBar(text: $searchText,
                            placeholder: "Search artists, tracks",
                            onSubmit: { runSearch() })
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                sourceHeader
                list
                bottomBar
            }
            .background(DSColor.background)
            .navigationTitle("New pick")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.tint(DSColor.textSecondary)
                }
            }
            .navigationDestination(isPresented: $showTitleStep) { titleStep }
            .sheet(isPresented: $showRequestSheet) { ArtistRequestSheet(prefill: activeQuery) }
            // 검색어를 지우면 확정 상태도 풀려 하입 목록으로 돌아온다.
            .onChange(of: searchText) { _, text in
                if text.trimmingCharacters(in: .whitespaces).isEmpty { activeQuery = "" }
            }
            .onDisappear { audio.stop() }
        }
        // 만들기를 **연** 횟수. `pick_created`와 짝지어야 "만들다 말았다"가 보인다 —
        // 콜드스타트에서 유저 픽이 안 늘 때 곡 고르기에서 막히는지 게시에서 막히는지가 갈린다.
        // 스택 **바깥**에 단다 — 안쪽 첫 화면에 달면 새 픽 설정에서 뒤로 올 때마다 다시 찍힌다.
        .task {
            PostHogSDK.shared.capture("pick_compose_opened")
            await loadCrate()
        }
    }

    /// 지금 보고 있는 소스가 무엇인지 + 하입 목록으로 돌아가는 명시적 문. 검색창을 비우는 게
    /// 유일한 복귀 경로면 고른 곡들이 어디 갔는지 알 수 없다.
    private var sourceHeader: some View {
        HStack(spacing: 8) {
            Text(activeQuery.isEmpty ? "Your likes" : "Results for \"\(activeQuery)\"")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DSColor.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if !activeQuery.isEmpty {
                Button {
                    searchText = ""      // onChange가 activeQuery까지 비운다.
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                        Text("Your likes").font(.system(size: 13, weight: .semibold))
                        if !selected.isEmpty {
                            Text("\(selected.count) selected")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DSColor.brand)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DSColor.brandLight, in: Capsule())
                        }
                    }
                    .foregroundStyle(DSColor.brand)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    // MARK: - List

    @ViewBuilder
    private var list: some View {
        if isSearching || (!crateLoaded && activeQuery.isEmpty) {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if listItems.isEmpty {
            emptyList
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(sections) { section in
                        if let title = section.title {
                            Text(title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DSColor.textTertiary)
                                .padding(.top, 10)
                        }
                        ForEach(section.tracks) { row($0) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
    }

    private func row(_ track: PickTrack) -> some View {
        PickTrackRow(track: track,
                     number: selected.firstIndex(of: track).map { $0 + 1 },
                     isPlaying: audio.activeTrackId == track.trackId && !audio.isPaused,
                     onPlay: { play(track) },
                     onToggle: { toggle(track) })
            // 마지막 행이 보이면 다음 페이지. 두 소스가 같은 목록을 쓰므로
            // 어느 쪽을 이어받을지는 `loadMore`가 검색어 상태로 가른다.
            .onAppear {
                guard track.trackId == listItems.last?.trackId else { return }
                Task { await loadMore() }
            }
    }

    private var emptyList: some View {
        VStack(spacing: 12) {
            if activeQuery.isEmpty {
                Text("No liked tracks yet — search for tracks to add.")
            } else {
                Text("No results for \"\(activeQuery)\"")
                Button("Request \"\(activeQuery)\"") { showRequestSheet = true }
                    .foregroundStyle(DSColor.brand)
            }
        }
        .font(DSTypography.body)
        .foregroundStyle(DSColor.textSecondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorMessage, !showTitleStep {
                Text(errorMessage)
                    .font(DSTypography.caption)
                    .foregroundStyle(DSColor.destructive)
            }
            HStack(spacing: 14) {
                // 0곡일 땐 개수가 아니라 무엇을 하라는 말이 필요하다.
                Text(selected.isEmpty ? "Select tracks to continue" : "\(selected.count) selected")
                    .font(.system(size: 14))
                    .foregroundStyle(selected.isEmpty ? DSColor.textTertiary : DSColor.textPrimary)
                Spacer(minLength: 0)
                Button("Next") { goToTitleStep() }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected.isEmpty ? DSColor.textTertiary : .white)
                    .padding(.horizontal, 20)
                    .frame(height: 40)
                    .background(selected.isEmpty ? DSColor.borderLight : DSColor.brand,
                                in: RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
                    .disabled(selected.isEmpty)
                    .animation(.easeOut(duration: 0.15), value: selected.isEmpty)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(DSColor.background)
        .overlay(alignment: .top) { Divider().opacity(0.6) }
    }

    // MARK: - 새 픽 설정 (제목 단계 대체 — app-changes 「Picks 화면 개선 1.0」 7번)

    private enum SettingsField: Hashable { case title, desc }

    /// 커버 · 제목 · 한 줄 소개 · N곡(≡ 순서 변경) · 올리기. 곡 순서 바꾸기가 `List`의 `onMove`라 화면 전체가 `List`다.
    private var titleStep: some View {
        VStack(spacing: 0) {
            List {
                Group {
                    VStack(alignment: .leading, spacing: 0) {
                        fieldLabel("Cover")
                        coverButton
                        fieldLabel("Title").padding(.top, 24)
                        titleField
                        fieldLabel("One-line intro (optional)").padding(.top, 24)
                        descField
                        fieldLabel("\(selected.count) tracks").padding(.top, 24)
                    }
                    .listRowInsets(EdgeInsets(top: 20, leading: 20, bottom: 4, trailing: 20))
                    ForEach(selected) { track in
                        settingsTrackRow(track)
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 12))
                    }
                    .onMove(perform: moveTracks)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(DSColor.background)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            // ≡ 손잡이만 보이게 늘 편집 상태(삭제 버튼은 `onDelete`가 없어 안 나온다).
            .environment(\.editMode, .constant(.active))
            .overlay(alignment: .bottom) {
                if let toast = postFailToast {
                    DSToast(item: toast, onDone: {
                        if postFailToast?.id == toast.id { postFailToast = nil }
                    }, bottomInset: 8)
                }
            }
            Button { post() } label: {
                Text(postLabel)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(DSColor.brand, in: RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isPosting)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(DSColor.background)
        }
        .background(DSColor.background)
        .navigationTitle(editingId == nil ? LocalizedStringKey("New pick settings") : "Edit pick")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showCoverPicker) {
            PickCoverPicker(tracks: selected, current: cover) { cover = $0 }
        }
        .connectionLostPopup(isPresented: $showConnectionLost, screen: "pick_settings")
        // 검수 차단 — 버튼 한 칸, 딤 탭으로 안 닫힌다. 확인 = 커버 고르기.
        .overlay {
            if showCoverBlocked {
                DSConsentPopup(title: String(localized: "Please upload a different photo"),
                               message: "This photo can't be used as a cover because it doesn't follow our community guidelines.",
                               declineLabel: nil,
                               acceptLabel: "OK",
                               onAccept: {
                                   showCoverBlocked = false
                                   openCoverPicker()
                               },
                               onDecline: {})
            }
        }
    }

    private func fieldLabel(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DSColor.textSecondary)
            .padding(.bottom, 8)
    }

    /// 커버 96 + 오른쪽 아래 ✎ 배지 → 커버 고르기.
    private var coverButton: some View {
        Button(action: openCoverPicker) {
            RemoteImage(url: cover.url(in: selected)?.itunesArtworkURL(size: 300), missingIcon: "music.note") { DSColor.surface }
                .aspectRatio(contentMode: .fill)
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DSColor.textPrimary)
                        .frame(width: 28, height: 28)
                        .background(.ultraThinMaterial, in: Circle())
                        .background(Color.white.opacity(0.82), in: Circle())
                        .padding(6)
                }
        }
        .buttonStyle(PickPressStyle(scale: 0.96))
        .accessibilityLabel("Change cover")
    }

    private var titleField: some View {
        // 플레이스홀더 = 비웠을 때 실제로 저장될 제목(새 첫 곡 기준).
        TextField("", text: $titleText, prompt: Text(placeholderTitle).foregroundStyle(DSColor.textTertiary))
            .font(.system(size: 15))
            .foregroundStyle(DSColor.textPrimary)
            .tint(DSColor.brand)
            .focused($focusedField, equals: .title)
            .submitLabel(.done)
            .onChange(of: titleText) { _, text in
                // Swift는 grapheme, Postgres varchar는 code point로 세므로 클라가 자르고 서버는 컬럼 상한만 지킨다.
                if text.count > PickTitle.maxLength {
                    titleText = String(text.prefix(PickTitle.maxLength))
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .modifier(OutlineField(focused: focusedField == .title))
    }

    private var descField: some View {
        TextField("", text: $descText,
                  prompt: Text("e.g. Songs for a rainy commute home").foregroundStyle(DSColor.textTertiary),
                  axis: .vertical)
            .font(.system(size: 15))
            .foregroundStyle(DSColor.textPrimary)
            .tint(DSColor.brand)
            .focused($focusedField, equals: .desc)
            .onChange(of: descText) { _, text in
                let limited = PickDescription.limited(text)
                if limited != text { descText = limited }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(minHeight: 48)
            .modifier(OutlineField(focused: focusedField == .desc))
    }

    private func settingsTrackRow(_ track: PickTrack) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: track.artworkUrl.itunesArtworkURL(size: 200)) { DSColor.surface }
                .aspectRatio(contentMode: .fill)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(track.trackName)
                    .font(DSTypography.bodyMedium)
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(1)
                Text(track.artistName)
                    .font(.system(size: 13))
                    .foregroundStyle(DSColor.textTertiary)
                    .lineLimit(1)
            }
        }
    }

    /// 선택한 곡들로 조립한 폴백 제목. 제목을 비우면 이 값을 그대로 저장한다.
    private var placeholderTitle: String {
        guard let first = selected.first else { return "" }
        return PickTitle.fallback(firstTrack: first.trackName,
                                  firstArtist: first.artistName,
                                  trackCount: selected.count,
                                  distinctArtistCount: Set(selected.map(\.artistName)).count)
    }

    /// 커버를 안 골랐으면 새 첫 곡의 앨범을 따라간다. 직접 고른 앨범·사진은 그대로.
    private func moveTracks(from source: IndexSet, to destination: Int) {
        selected.move(fromOffsets: source, toOffset: destination)
        reordered = true
    }

    private func openCoverPicker() {
        focusedField = nil
        PostHogSDK.shared.capture("pick_cover_picker_opened")
        showCoverPicker = true
    }

    // MARK: - Actions

    /// 프리뷰는 한 번에 한 곡. 같은 곡을 다시 누르면 일시정지라 이벤트는 **새 곡이 시작될 때만** 찍는다 —
    /// 재생/정지를 반복해도 수치가 부풀지 않아야 "재생이 회상을 돕나"를 판정할 수 있다.
    private func play(_ track: PickTrack) {
        guard let url = URL(string: track.previewUrl) else { return }
        if audio.activeTrackId != track.trackId {
            PostHogSDK.shared.capture("pick_track_previewed",
                                      properties: ["from": activeQuery.isEmpty ? "crate" : "search"])
        }
        audio.togglePreview(trackId: track.trackId, url: url)
    }

    private func toggle(_ track: PickTrack) {
        if let index = selected.firstIndex(of: track) {
            selected.remove(at: index)   // 뒤 번호는 자동으로 당겨진다(재정렬 기능 없음).
        } else if selected.count < maxTracks {
            selected.append(track)
            // 작성화면 안이 통째로 무계측이라 85% 이탈이 곡 선택인지 제목 단계인지 못 갈랐다.
            // 이 이벤트가 "한 곡이라도 골랐다"의 하한선이다.
            PostHogSDK.shared.capture("pick_track_selected", properties: [
                "from": activeQuery.isEmpty ? "crate" : "search",
                "selected_count": selected.count,
            ])
        } else {
            errorMessage = String(localized: "Up to \(maxTracks) tracks.")
        }
    }

    /// 제목 단계로 넘어간 지점. `pick_track_selected`와 `pick_created` 사이의 마지막 관문이라
    /// 여기까지 온 사람이 몇인지가 이탈 구간을 가른다.
    private func goToTitleStep() {
        errorMessage = nil
        audio.stop()        // 다음 화면에서 소리만 남으면 어디서 나는지 알 수 없다.
        PostHogSDK.shared.capture("pick_title_step", properties: ["track_count": selected.count])
        showTitleStep = true
    }

    private func loadCrate(more: Bool = false) async {
        if more {
            guard let cursor = crateCursor, !isPagingCrate else { return }
            isPagingCrate = true
            defer { isPagingCrate = false }
            guard let res = try? await session.api.send(.myHypes(cursor: cursor), as: API.HypeListResponse.self)
            else { return }
            crate.append(contentsOf: res.items.map(PickTrack.init))
            crateCursor = res.nextCursor
            return
        }
        guard !crateLoaded else { return }
        let res = try? await session.api.send(.myHypes(), as: API.HypeListResponse.self)
        crate = res?.items.map(PickTrack.init) ?? []
        crateCursor = res?.nextCursor
        crateLoaded = true
    }

    private func runSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        activeQuery = query
        isSearching = true
        Task {
            let res = try? await session.api.send(.search(query: query), as: API.FeedResponse.self)
            // 그 사이 다른 검색어가 확정됐으면 이건 지난 결과다 — 늦게 도착한 쪽이 새 결과를
            // 덮어쓰면 검색창과 목록이 어긋난다. 다음 페이지 쪽과 같은 판정.
            guard query == activeQuery else { return }
            results = res?.items.map(PickTrack.init) ?? []
            searchCursor = res?.hasMore == true ? res?.nextCursor : nil
            isSearching = false
        }
    }

    /// 목록이 하입/검색 두 소스를 갈아끼우므로 다음 페이지 요청도 같이 갈린다.
    private func loadMore() async {
        if activeQuery.isEmpty {
            await loadCrate(more: true)
        } else {
            await loadMoreSearch()
        }
    }

    /// ponytail: 실패는 조용히 넘긴다 — 다음 스크롤에 다시 불린다(`loadCrate`와 같은 규칙).
    private func loadMoreSearch() async {
        guard let cursor = searchCursor, !isPagingSearch else { return }
        let query = activeQuery
        isPagingSearch = true
        defer { isPagingSearch = false }
        guard let res = try? await session.api.send(.search(query: query, cursor: cursor),
                                                   as: API.FeedResponse.self)
        else { return }
        // 페이지가 도는 사이 검색어가 바뀌었으면 이건 남의 결과다. 이어붙이면 다른 검색 결과가 섞인다.
        guard query == activeQuery else { return }
        results.append(contentsOf: res.items.map(PickTrack.init))
        searchCursor = res.hasMore ? res.nextCursor : nil
    }

    private func post() {
        guard !selected.isEmpty, !isPosting else { return }
        isPosting = true
        postFailToast = nil
        // 비우면 플레이스홀더(폴백 제목)를 그대로 저장한다 — 1.4.0 카드엔 폴백을 다시 만들 재료가 없다.
        let title = PickTitle.normalized(titleText) ?? PickTitle.normalized(placeholderTitle)
        let description = PickTitle.normalized(descText)
        let coverPhotoId: Int? = if case .photo(let photo) = cover { photo.id } else { nil }
        let coverTrackId = cover.trackId(in: selected)
        let trackIds = selected.map(\.trackId)
        func endpoint(title: String?) -> Endpoint {
            guard let editingId else {
                return .createPick(title: title, trackIds: trackIds, description: description,
                                   coverPhotoId: coverPhotoId, coverTrackId: coverTrackId)
            }
            return .updatePick(id: editingId, title: title, trackIds: trackIds, description: description,
                               coverPhotoId: coverPhotoId, coverTrackId: coverTrackId,
                               keepCover: isKeepingPhoto)
        }
        // 하입 목록에 없는 곡 = 검색으로 찾아 넣은 곡. 이 값이 0에 수렴하면 통합 목록의
        // 검색 소스는 죽은 코드고, 높으면 검색 품질이 시급해진다.
        let crateIds = Set(crate.map(\.trackId))
        let fromSearch = selected.filter { !crateIds.contains($0.trackId) }.count
        Task {
            do {
                var savedTitle = title
                do {
                    try await session.api.send(endpoint(title: title))
                } catch APIError.server(let code, _, _)
                            where code == "PICK_TITLE_BLOCKED" && PickTitle.normalized(titleText) == nil {
                    // 유저가 쓴 제목이 아니라 자동 제목(곡명·가수명)이 금칙어에 걸렸다. 고칠 제목이 없으니 제목 없이 올린다.
                    // 소개가 걸린 것이면 같은 에러가 다시 와서 아래 토스트로 간다.
                    try await session.api.send(endpoint(title: nil))
                    savedTitle = nil
                }
                if let editingId {
                    finishEditing(editingId, title: savedTitle)
                    return
                }
                PostHogSDK.shared.capture("pick_created", properties: [
                    "track_count": selected.count,
                    "has_title": PickTitle.normalized(titleText) != nil,
                    "from_search_count": fromSearch,
                    "has_desc": description != nil,
                    "cover_type": coverPhotoId == nil ? "album" : "photo",
                    // 앨범을 직접 골랐나. false면 첫 곡을 따라간 기본값(또는 사진)이다.
                    "cover_chosen": coverTrackId != nil,
                    "reordered": reordered,
                ])
                await onCreated()
                dismiss()
            } catch APIError.server(let code, _, _) where code == "PICK_COVER_BLOCKED" {
                // 차단된 사진은 서버가 「내 사진」에서 뺐다. 커버를 앨범으로 돌리고 팝업 → 커버 고르기.
                cover = .album(trackId: nil)
                showCoverBlocked = true
                capturePostFailure("blocked")
            } catch APIError.server(_, let message, _) {
                // 금칙어 필터 등 서버 판정 문구가 있으면 그것을, 없으면 일반 실패 문구.
                postFailToast = DSToastItem(title: message.isEmpty ? failureText : message)
                // 마지막 단계까지 와서 못 낸 사람은 이탈로만 보이고 이유가 안 남는다.
                capturePostFailure("server")
            } catch {
                if APIError.isConnectionFailure(error) {
                    focusedField = nil   // 키보드가 팝업을 가리지 않게.
                    withAnimation { showConnectionLost = true }
                } else {
                    postFailToast = DSToastItem(title: failureText)
                }
                capturePostFailure("network")
            }
            isPosting = false
        }
    }

    private var postLabel: LocalizedStringKey {
        if editingId != nil { return isPosting ? "Saving…" : "Save" }
        return isPosting ? "Posting…" : "Post"
    }

    private var failureText: String {
        editingId == nil ? String(localized: "Couldn't post. Try again.") : String(localized: "Couldn't save. Try again.")
    }

    private var isKeepingPhoto: Bool {
        if case .current = cover { true } else { false }
    }

    // MARK: - 수정

    private func loadEditing() async {
        guard let editingId, selected.isEmpty else { return }
        editLoadFailed = false
        guard let detail = try? await session.api.send(.pickBoardDetail(kind: "user", id: editingId),
                                                       as: API.PickBoardDetail.self),
              !detail.tracks.isEmpty
        else {
            editLoadFailed = true
            return
        }
        selected = detail.tracks.map(PickTrack.init)
        descText = detail.pick.description ?? ""
        cover = .existing(url: detail.pick.coverUrl, tracks: selected)
        // 자동 제목으로 올린 픽은 빈칸으로 연다 — 자동 제목은 30자를 넘을 수 있어 입력칸에 넣으면 잘린 채 저장된다.
        let title = detail.pick.title ?? ""
        titleText = title == placeholderTitle ? "" : title
        original = (titleText, descText, cover)
        PostHogSDK.shared.capture("pick_edit_opened", properties: ["pick_id": editingId])
    }

    /// 목록 카드들은 여기 값으로 바로 바뀌고, 상세·메인·프로필은 `pickEditToken`을 보고 다시 받는다.
    private func finishEditing(_ id: Int, title: String?) {
        PostHogSDK.shared.capture("pick_edited", properties: [
            "pick_id": id, "reordered": reordered, "has_desc": PickTitle.normalized(descText) != nil,
            "title_changed": titleText != original?.title,
            "desc_changed": descText != original?.desc,
            "cover_changed": cover != original?.cover,
            "cover_type": cover.albumTrack(in: selected) != nil ? "album" : "photo",
        ])
        session.pickTitles[id] = .some(title)
        session.pickCovers[id] = cover.url(in: selected)
        session.pickEditToken += 1
        session.toast = DSToastItem(title: String(localized: "Pick updated"))
        dismiss()
    }

    private func capturePostFailure(_ reason: String) {
        // 만들기 퍼널에 수정 실패가 섞이지 않게 이름을 가른다.
        if let editingId {
            PostHogSDK.shared.capture("pick_edit_failed", properties: ["pick_id": editingId, "reason": reason])
            return
        }
        PostHogSDK.shared.capture("pick_submit_failed", properties: [
            "reason": reason,
            "track_count": selected.count,
        ])
    }
}

#if DEBUG
#Preview("Compose") {
    PickComposeView(previewCrate: PickPreview.tracks)
        .environment(AppSession())
}
#endif
