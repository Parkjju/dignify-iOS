import SwiftUI
import PhotosUI
import PostHog

/// 픽의 커버. 앨범은 `trackId`가 없으면 지금 첫 곡을 따라가고, 직접 고르면 순서를 바꿔도 그 곡에 남는다.
/// 사진은 「내 사진」 한 장(id로 보낸다).
enum ComposeCover: Equatable {
    case album(trackId: Int?)
    case photo(API.CoverPhoto)
    /// 수정할 때만: 이미 걸려 있는 사진. 서버가 사진 id를 안 내려 줘서 「그대로」라고만 보낸다.
    case current(url: String)

    /// 수정 화면에 들어올 때의 커버. 곡의 앨범이면 그 곡, 아니면 올려 둔 사진이다.
    static func existing(url: String, tracks: [PickTrack]) -> ComposeCover {
        guard let index = tracks.firstIndex(where: { $0.artworkUrl == url }) else { return .current(url: url) }
        return .album(trackId: index == 0 ? nil : tracks[index].trackId)
    }

    /// 커버가 되는 곡. 고른 곡이 픽에서 빠졌으면 첫 곡. 사진이면 nil.
    func albumTrack(in tracks: [PickTrack]) -> PickTrack? {
        guard case .album(let id) = self else { return nil }
        return tracks.first { $0.trackId == id } ?? tracks.first
    }

    func url(in tracks: [PickTrack]) -> String? {
        switch self {
        case .album: albumTrack(in: tracks)?.artworkUrl
        case .photo(let photo): photo.url
        case .current(let url): url
        }
    }

    /// 서버에 보낼 곡 id. 첫 곡을 따라가는 중이거나 고른 곡이 빠졌으면 nil.
    func trackId(in tracks: [PickTrack]) -> Int? {
        guard case .album(let id?) = self, tracks.contains(where: { $0.trackId == id }) else { return nil }
        return id
    }
}

/// 한 줄 소개 규칙: 최대 100자·줄바꿈 3개. 서버(`PICK_DESCRIPTION_INVALID`)와 같은 값.
enum PickDescription {
    static let maxLength = 100
    static let maxNewlines = 3

    static func limited(_ text: String) -> String {
        var result = text
        while result.filter({ $0 == "\n" }).count > maxNewlines, let index = result.lastIndex(of: "\n") {
            result.remove(at: index)
        }
        if result.count > maxLength { result = String(result.prefix(maxLength)) }
        return result
    }
}

/// TextField `outline`: 흰 바탕 + 1pt `border`, 입력 중엔 brand 1.5pt.
struct OutlineField: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .background(DSColor.background, in: RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous)
                    .strokeBorder(focused ? DSColor.brand : DSColor.border, lineWidth: focused ? 1.5 : 1)
            }
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// 커버 고르기(app-changes 8번). 큰 미리보기 240 · 고른 곡의 앨범 커버 · 내 사진(맨 앞은 늘 + 칸).
/// 지금 커버인 칸에 brand 2pt 테두리(들어올 때도, QA CV-12), 칸 탭 = 미리보기 변경, 확인 = 적용하고 돌아감, 뒤로 = 안 바뀜.
/// 사진 검수는 여기가 아니라 새 픽 설정 「올리기」 때 서버가 한다.
struct PickCoverPicker: View {
    let tracks: [PickTrack]
    let current: ComposeCover
    let onConfirm: (ComposeCover) -> Void

    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var photos: [API.CoverPhoto] = []
    /// 여기서 고른 칸. nil = 아직 안 고름(들어올 때 커버를 보여 준다).
    @State private var picked: ComposeCover?
    @State private var pickerItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var isUploading = false
    @State private var uploadTask: Task<Void, Never>?
    @State private var toast: DSToastItem?
    @State private var showConnectionLost = false

    private var shown: ComposeCover { picked ?? current }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    RemoteImage(url: shown.url(in: tracks)?.itunesArtworkURL(size: 600), missingIcon: "music.note") { DSColor.surface }
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 240, height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: DSRadius.large, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 14, y: 10)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)

                    header("Album cover of your picks")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(tracks) { track in
                                option(.album(trackId: track.trackId), url: track.artworkUrl) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.trackName)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(DSColor.textPrimary)
                                        Text(track.artistName)
                                            .font(.system(size: 11))
                                            .foregroundStyle(DSColor.textTertiary)
                                    }
                                    .lineLimit(1)
                                    .frame(width: 72, alignment: .leading)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                    }

                    header("My photos", action: photos.isEmpty ? nil : { showPhotoPicker = true })
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            addCell
                            ForEach(photos) { photo in
                                option(.photo(photo), url: photo.url) { EmptyView() }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                    }
                }
                .padding(.bottom, 24)
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    DSToast(item: toast, onDone: { if self.toast?.id == toast.id { self.toast = nil } },
                            bottomInset: 8)
                }
            }
            HStack(spacing: 14) {
                Text(shown.albumTrack(in: tracks) != nil ? LocalizedStringKey("Use album as cover") : "Use photo as cover")
                    .font(DSTypography.body)
                    .foregroundStyle(DSColor.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    onConfirm(shown)
                    dismiss()
                } label: {
                    Text("OK")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(height: 40)
                        .background(DSColor.brand, in: RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(DSColor.background)
            .overlay(alignment: .top) { Divider().opacity(0.6) }
        }
        .background(DSColor.background)
        .navigationTitle("Choose cover")
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            uploadTask = Task { await upload(item) }
        }
        // 업로드 중 연결이 끊기면 요청이 시간 초과(10초)될 때까지 기다리지 않고 바로 알린다(QA 129행).
        .task(id: isUploading) {
            guard isUploading, await Connectivity.waitUntilLost(), isUploading else { return }
            uploadTask?.cancel()
            isUploading = false
            fail(reason: "network", connectionLost: true)
        }
        .task { await loadPhotos() }
        .connectionLostPopup(isPresented: $showConnectionLost, screen: "pick_cover")
    }

    private func header(_ title: LocalizedStringKey, action: (() -> Void)? = nil) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(DSColor.textSecondary)
            Spacer()
            if let action {
                Button("Add", action: action)
                    .font(DSTypography.callout)
                    .foregroundStyle(DSColor.brand)
                    .disabled(isUploading)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
    }

    private func option<Caption: View>(_ cover: ComposeCover, url: String,
                                       @ViewBuilder caption: () -> Caption) -> some View {
        Button { picked = cover } label: {
            VStack(alignment: .leading, spacing: 6) {
                RemoteImage(url: url.itunesArtworkURL(size: 200), missingIcon: "music.note") { DSColor.surface }
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
                    .overlay {
                        if isSelected(cover) {
                            RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous)
                                .strokeBorder(DSColor.brand, lineWidth: 2)
                        }
                    }
                caption()
            }
        }
        .buttonStyle(PickPressStyle(scale: 0.96))
    }

    private func isSelected(_ option: ComposeCover) -> Bool {
        switch (shown, option) {
        case (.album, .album): shown.albumTrack(in: tracks) == option.albumTrack(in: tracks)
        case (.current(let url), .photo(let photo)): photo.url == url
        default: shown == option
        }
    }

    /// 맨 앞 + 칸. 사진이 있어도 늘 남는다.
    private var addCell: some View {
        Button { showPhotoPicker = true } label: {
            Group {
                if isUploading {
                    ProgressView()
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 22))
                        .foregroundStyle(DSColor.textSecondary)
                }
            }
            .frame(width: 72, height: 72)
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.medium, style: .continuous))
        }
        .buttonStyle(PickPressStyle(scale: 0.96))
        .disabled(isUploading)
        .accessibilityLabel("Add photo")
    }

    private func loadPhotos() async {
        photos = (try? await session.api.send(.pickCoverPhotos, as: [API.CoverPhoto].self)) ?? photos
    }

    /// 시스템 사진 선택 → 가운데 정사각 크롭·1080px JPEG → 업로드 → 「내 사진」 맨 앞에 붙고 바로 골라진다.
    private func upload(_ item: PhotosPickerItem) async {
        isUploading = true
        // 취소됐으면 위 `.task`가 이미 정리하고 알렸다. 그 뒤에 새로 시작한 업로드를 건드리지 않는다.
        defer { if !Task.isCancelled { isUploading = false } }
        let loaded = try? await item.loadTransferable(type: Data.self)
        guard !Task.isCancelled else { return }
        guard let data = loaded,
              let image = UIImage(data: data),
              let jpeg = CoverImage.squareJPEG(image, side: 1080)
        else {
            fail(reason: "read")
            return
        }
        do {
            let photo = try await session.api.send(.uploadPickCoverPhoto(jpeg: jpeg), as: API.CoverPhoto.self)
            guard !Task.isCancelled else { return }
            PostHogSDK.shared.capture("pick_cover_photo_uploaded", properties: ["ok": true])
            photos.removeAll { $0.id == photo.id }
            photos.insert(photo, at: 0)
            picked = .photo(photo)
        } catch {
            guard !Task.isCancelled else { return }
            var reason = "network"
            if let api = error as? APIError, case .server(let code, _, _) = api { reason = code }
            fail(reason: reason, connectionLost: APIError.isConnectionFailure(error))
        }
    }

    private func fail(reason: String, connectionLost: Bool = false) {
        PostHogSDK.shared.capture("pick_cover_photo_uploaded", properties: ["ok": false, "reason": reason])
        if connectionLost {
            withAnimation { showConnectionLost = true }
            return
        }
        // 하루 한도·형식·서버 실패 모두 같은 문구(서버 계약: 일반 실패 토스트).
        toast = DSToastItem(title: String(localized: "Couldn't upload the photo. Please try again."))
    }
}

enum CoverImage {
    /// 가운데 정사각으로 잘라 `side`px로 줄인 JPEG. 서버 한도 5MB — 1080² 0.85면 넉넉히 들어간다.
    static func squareJPEG(_ image: UIImage, side: CGFloat) -> Data? {
        let short = min(image.size.width, image.size.height)
        guard short > 0 else { return nil }
        let target = min(side, short * image.scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: target, height: target), format: format)
        let scaled = renderer.image { _ in
            let ratio = target / short
            let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            // draw(in:)가 방향(orientation)까지 반영한다.
            image.draw(in: CGRect(x: (target - size.width) / 2, y: (target - size.height) / 2,
                                  width: size.width, height: size.height))
        }
        return scaled.jpegData(compressionQuality: 0.85)
    }
}
