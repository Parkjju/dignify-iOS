//
//  Endpoints.swift
//  dignify
//
//  Created by 박경준 on 7/2/26.
//

import Foundation

// 요청 바디 (이 파일에서만 사용).
private nonisolated struct IdentityTokenBody: Encodable { let identityToken: String }
private nonisolated struct RefreshTokenBody: Encodable { let refreshToken: String }
private nonisolated struct LogoutBody: Encodable { let refreshToken: String; let deviceToken: String? }
private nonisolated struct NicknameBody: Encodable { let nickname: String }
private nonisolated struct ArtistRequestBody: Encodable { let artistName: String }
private nonisolated struct DeviceTokenBody: Encodable { let token: String; let environment: String; let timeZone: String }
/// `description`·`coverPhotoId`는 1.4.0부터. nil이면 키를 안 보낸다(인코더 기본) — 앨범 커버 = 첫 곡.
private nonisolated struct PickBody: Encodable {
    let title: String?; let trackIds: [Int]; var description: String? = nil; var coverPhotoId: Int? = nil
    var coverTrackId: Int? = nil; var keepCover: Bool? = nil
}
private nonisolated struct DiggingModeBody: Encodable { let enabled: Bool }
private nonisolated struct SeedTracksBody: Encodable { let trackIds: [Int] }
private nonisolated struct ReactionBody: Encodable { let emoji: String }
private nonisolated struct AdPushConsentBody: Encodable { let adPush: Bool }
private nonisolated struct AdPushNightConsentBody: Encodable { let nightPush: Bool }
/// `detail`은 `OTHER`일 때만 채워진다(유저가 직접 쓴 사유). 빈 문자열은 넘기지 않는다 —
/// 빈 값과 null이 둘 다 "안 씀"이면 서버에서 판정이 두 갈래로 갈린다.
private nonisolated struct ReportBody: Encodable {
    let pickId: Int
    let reason: String
    let detail: String?
}

/// openapi.yaml 14개 엔드포인트 팩토리. 호출부: `client.send(.feed(cursor: c), as: API.FeedResponse.self)`
nonisolated extension Endpoint {

    // MARK: Auth

    static func appleSignIn(identityToken: String) -> Endpoint {
        Endpoint(method: .post, path: "/auth/apple",
                 body: IdentityTokenBody(identityToken: identityToken), needsAuth: false)
    }

    static func refresh(refreshToken: String) -> Endpoint {
        Endpoint(method: .post, path: "/auth/refresh",
                 body: RefreshTokenBody(refreshToken: refreshToken), needsAuth: false)
    }

    /// deviceToken: 이 기기의 APNs 토큰. 서버가 이 토큰을 로그아웃 상태로 표시해 발송에서 뺀다.
    /// 권한을 안 받아 토큰이 없으면 nil(키 생략) — 그 기기는 애초에 등록된 행이 없다.
    static func logout(refreshToken: String, deviceToken: String?) -> Endpoint {
        Endpoint(method: .post, path: "/auth/logout",
                 body: LogoutBody(refreshToken: refreshToken, deviceToken: deviceToken))
    }

    static func withdraw(refreshToken: String) -> Endpoint {
        Endpoint(method: .post, path: "/auth/withdraw",
                 body: RefreshTokenBody(refreshToken: refreshToken))
    }

    // MARK: Feed

    static func feed(cursor: String? = nil) -> Endpoint {
        Endpoint(method: .get, path: "/feed", query: cursor.queryItems(name: "cursor"))
    }

    /// 이번 주 큐레이션 세트. 전 유저 동일 내용이라 개인화 파라미터도 커서도 없다.
    static var curation: Endpoint { Endpoint(method: .get, path: "/feed/curation") }

    /// 좋아요한 아티스트의 최근 7일 신곡(안 들은 것). 게스트는 빈 목록. 한 페이지로 끝난다.
    static var newReleases: Endpoint { Endpoint(method: .get, path: "/feed/new-releases") }

    /// 이 곡들과 무드가 가까운 곡. 평소 피드의 진행 위치(feedState)는 안 바뀐다.
    static func related(seeds: [Int]) -> Endpoint {
        Endpoint(method: .get, path: "/feed/related",
                 query: [URLQueryItem(name: "seeds", value: seeds.map(String.init).joined(separator: ","))])
    }

    /// 알림에 실려 온 곡을 그 순서대로. 신곡·주간 추천 알림 탭이 쓴다.
    static func tracks(ids: [Int]) -> Endpoint {
        Endpoint(method: .get, path: "/feed/tracks",
                 query: [URLQueryItem(name: "ids", value: ids.map(String.init).joined(separator: ","))])
    }

    static func search(query: String, cursor: String? = nil) -> Endpoint {
        var items = [URLQueryItem(name: "q", value: query)]
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        return Endpoint(method: .get, path: "/feed/search", query: items)
    }

    // MARK: Tracks

    static func trackDetail(id: Int) -> Endpoint {
        Endpoint(method: .get, path: "/tracks/\(id)")
    }

    static func hype(trackId: Int) -> Endpoint {
        Endpoint(method: .post, path: "/tracks/\(trackId)/hype")
    }

    static func unhype(trackId: Int) -> Endpoint {
        Endpoint(method: .delete, path: "/tracks/\(trackId)/hype")
    }

    static func listen(trackId: Int) -> Endpoint {
        Endpoint(method: .post, path: "/tracks/\(trackId)/listen")
    }

    static func requestArtist(artistName: String) -> Endpoint {
        Endpoint(method: .post, path: "/artist-requests", body: ArtistRequestBody(artistName: artistName))
    }

    static var artistRequests: Endpoint { Endpoint(method: .get, path: "/artist-requests") }

    static func deleteArtistRequest(id: Int) -> Endpoint {
        Endpoint(method: .delete, path: "/artist-requests/\(id)")
    }

    // MARK: Picks

    /// `mine`은 생략 가능하고 기본값이 false다 — 픽 탭은 아예 안 보낸다.
    /// **커서 요청에도 같이 실어야 한다.** 서버는 요청마다 이 값을 다시 보고 커서(`F_`/`T_`)엔
    /// mine이 안 들어 있어서, 2페이지부터 빠뜨리면 남의 픽이 조용히 섞여 들어온다.
    static func picks(cursor: String? = nil, mine: Bool = false) -> Endpoint {
        Endpoint(method: .get, path: "/picks",
                 query: cursor.queryItems(name: "cursor")
                     + (mine ? [URLQueryItem(name: "mine", value: "true")] : []))
    }

    /// 커버는 셋 중 하나: `coverPhotoId`(내 사진) · `coverTrackId`(고른 곡의 앨범) · 둘 다 없음(첫 곡을 따라감).
    /// title은 trim 후 빈 값이면 nil로 넘긴다 — 빈 문자열과 null이 둘 다 "제목 없음"이면
    /// 폴백 판정이 두 갈래로 갈린다.
    static func createPick(title: String?, trackIds: [Int],
                           description: String? = nil, coverPhotoId: Int? = nil,
                           coverTrackId: Int? = nil) -> Endpoint {
        Endpoint(method: .post, path: "/picks",
                 body: PickBody(title: title, trackIds: trackIds,
                                description: description, coverPhotoId: coverPhotoId,
                                coverTrackId: coverTrackId))
    }

    // MARK: Picks 1.4.0 (메인 두 섹션·전체보기·상세 — `dignify-backend/TODO.md` P1-d)
    // 카드 id는 kind마다 따로 매긴다. 상세·다른 픽은 kind가 경로에 들어간다.

    static var pickHome: Endpoint { Endpoint(method: .get, path: "/picks/home") }

    static func pickMatch(cursor: String?) -> Endpoint {
        Endpoint(method: .get, path: "/picks/match", query: cursor.queryItems(name: "cursor"))
    }

    static func pickLatest(cursor: String?) -> Endpoint {
        Endpoint(method: .get, path: "/picks/latest", query: cursor.queryItems(name: "cursor"))
    }

    /// 재생 수를 안 센다. 유저 픽 재생 수는 재생 때 `pickDetail(id:)`가 센다.
    static func pickBoardDetail(kind: String, id: Int) -> Endpoint {
        Endpoint(method: .get, path: "/picks/\(kind)/\(id)")
    }

    static func pickOthers(kind: String, id: Int, cursor: String?) -> Endpoint {
        Endpoint(method: .get, path: "/picks/\(kind)/\(id)/others", query: cursor.queryItems(name: "cursor"))
    }

    static var pickCoverPhotos: Endpoint { Endpoint(method: .get, path: "/picks/cover-photos") }

    /// 정사각 1080px JPEG 한 장을 multipart `file`로. 검수는 여기서 안 하고 픽을 올릴 때 한다.
    static func uploadPickCoverPhoto(jpeg: Data) -> Endpoint {
        let boundary = "dignify-\(UUID().uuidString)"
        var data = Data()
        data.append(Data("--\(boundary)\r\n".utf8))
        data.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"cover.jpg\"\r\n".utf8))
        data.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        data.append(jpeg)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return Endpoint(method: .post, path: "/picks/cover-photos",
                        rawBody: (data, "multipart/form-data; boundary=\(boundary)"),
                        timeout: 10)
    }

    static func pickDetail(id: Int) -> Endpoint {
        Endpoint(method: .get, path: "/picks/\(id)")
    }

    /// 제목·소개·커버·곡 순서를 통째로 바꾼다(204). 곡을 더하거나 빼지는 못한다 — 반응이 무엇에 달린 것인지가 무너진다.
    /// `keepCover`: 올려 둔 사진을 안 바꿨다. 앱은 그 사진의 id를 몰라서 「그대로」라고만 말한다.
    static func updatePick(id: Int, title: String?, trackIds: [Int], description: String?,
                           coverPhotoId: Int?, coverTrackId: Int?, keepCover: Bool) -> Endpoint {
        Endpoint(method: .put, path: "/picks/\(id)",
                 body: PickBody(title: title, trackIds: trackIds, description: description,
                                coverPhotoId: coverPhotoId, coverTrackId: coverTrackId,
                                keepCover: keepCover ? true : nil))
    }

    static func deletePick(id: Int) -> Endpoint {
        Endpoint(method: .delete, path: "/picks/\(id)")
    }

    static func reactPick(id: Int, emoji: String) -> Endpoint {
        Endpoint(method: .put, path: "/picks/\(id)/reaction", body: ReactionBody(emoji: emoji))
    }

    static func unreactPick(id: Int) -> Endpoint {
        Endpoint(method: .delete, path: "/picks/\(id)/reaction")
    }

    static func reportPick(id: Int, reason: String, detail: String? = nil) -> Endpoint {
        Endpoint(method: .post, path: "/reports",
                 body: ReportBody(pickId: id, reason: reason, detail: detail),
                 timeout: 20)
    }

    // MARK: Onboarding

    /// 소리 2지선다 후보. 라운드 수·곡 선정은 전부 서버가 정한다 — 곡 id를 앱에 박으면
    /// 그 곡이 비활성화되는 순간 온보딩이 통째로 깨진다.
    /// 온보딩에서 직접 고를 인기곡 풀. 정적이라 페이지네이션이 없다 — 한 응답에 다 온다.
    static var onboardingSeedPool: Endpoint {
        Endpoint(method: .get, path: "/onboarding/seed-pool")
    }

    // MARK: Users

    static var myProfile: Endpoint { Endpoint(method: .get, path: "/users/me") }

    static func deviceToken(token: String, environment: String, timeZone: String) -> Endpoint {
        Endpoint(method: .post, path: "/users/me/device-token",
                 body: DeviceTokenBody(token: token, environment: environment, timeZone: timeZone))
    }

    /// 광고성 알림 수신 동의·거부. 응답의 처리 시각으로 결과를 통지한다(정보통신망법 제50조 7항).
    static func setAdPushConsent(_ adPush: Bool) -> Endpoint {
        Endpoint(method: .put, path: "/users/me/push-consent", body: AdPushConsentBody(adPush: adPush))
    }

    /// 야간(21~08시) 광고성 동의. 광고성 동의가 있어야 켤 수 있다.
    static func setAdPushNightConsent(_ nightPush: Bool) -> Endpoint {
        Endpoint(method: .put, path: "/users/me/push-consent/night", body: AdPushNightConsentBody(nightPush: nightPush))
    }

    static func updateNickname(_ nickname: String) -> Endpoint {
        Endpoint(method: .patch, path: "/users/me/nickname", body: NicknameBody(nickname: nickname))
    }

    static var completeOnboarding: Endpoint {
        Endpoint(method: .post, path: "/users/me/onboarding/complete")
    }

    /// `genreId`는 `myHypeGenres`의 id. nil이면 전체.
    static func myHypes(cursor: Int? = nil, genreId: Int? = nil) -> Endpoint {
        Endpoint(method: .get, path: "/users/me/hypes",
                 query: cursor.map(String.init).queryItems(name: "cursor")
                     + genreId.map(String.init).queryItems(name: "genreId"))
    }

    /// 하입한 곡의 장르별 수(많은 순) + 전체 수. 필터를 바꿔도 다시 부를 필요 없다.
    static var myHypeGenres: Endpoint {
        Endpoint(method: .get, path: "/users/me/hypes/genres")
    }

    static func setDiggingMode(_ enabled: Bool) -> Endpoint {
        Endpoint(method: .patch, path: "/users/me/digging-mode", body: DiggingModeBody(enabled: enabled))
    }

    /// 추천 기준 곡 고정. **빈 배열이 곧 해제**라 별도 삭제 요청이 없다.
    /// 서버가 다섯 곡까지만 받으므로 화면에서도 같은 수로 선택을 막는다.
    static func setSeedTracks(_ trackIds: [Int]) -> Endpoint {
        Endpoint(method: .put, path: "/users/me/seeds", body: SeedTracksBody(trackIds: trackIds))
    }

    /// range: "all"(전체) | "week"(최근 7일). 그 외 값은 서버가 전체로 처리.
    static func myStats(range: String) -> Endpoint {
        Endpoint(method: .get, path: "/users/me/stats",
                 query: [URLQueryItem(name: "range", value: range)])
    }
}

// 호출부(Endpoint 팩토리)가 전부 nonisolated라 이쪽도 격리 밖이어야 한다
// — 이 모듈은 "Main Actor by default"라 안 붙이면 MainActor로 딸려 들어간다.
private nonisolated extension Optional where Wrapped == String {
    /// nil이면 빈 배열, 값이 있으면 단일 쿼리 아이템. 커서 옵셔널 처리 중복 제거.
    func queryItems(name: String) -> [URLQueryItem] {
        map { [URLQueryItem(name: name, value: $0)] } ?? []
    }
}
