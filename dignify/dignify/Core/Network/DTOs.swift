//
//  DTOs.swift
//  dignify
//
//  Created by 박경준 on 7/2/26.
//

import Foundation

/// 서버 wire 타입 모음 (openapi.yaml 스키마 그대로).
/// 도메인 모델(`Feed`)과 이름/구조가 달라 분리 — 도메인 매핑은 서비스/뷰모델 계층 책임.
/// ponytail: 응답 전용이라 대부분 Decodable만. 요청 바디는 Endpoints.swift에 fileprivate.
nonisolated enum API {

    // MARK: Auth
    // /auth/apple, /auth/refresh 응답(AuthTokenResponse)은 AuthTokens(TokenStore.swift) 재사용.

    // MARK: Feed

    struct FeedItem: Decodable {
        let trackId: Int
        let trackName: String
        let artistName: String
        let artworkUrl: String
        let previewUrl: String
        let trackViewUrl: String
        let isHyped: Bool
        /// 이 트랙이 왜 떴는지 보여주는 장르 라벨(서버가 Accept-Language로 현지화).
        /// optional인 이유는 배포 순서 — 백엔드보다 앱이 먼저 나가도 피드가 죽지 않게.
        /// 양쪽 배포가 안정되면 non-optional로 조여도 된다.
        let genreName: String?
        /// 같은 장르가 로케일별로 다른 값이 되면 분석에서 집계가 쪼개진다(Rock/록).
        /// 화면엔 안 쓰고 이벤트 프로퍼티로만 나간다. optional인 이유는 genreName과 동일.
        let genreNameEn: String?
        /// 이 곡이 왜 떴는지 — 내가 하입한 곡 중 무드가 가장 가까운 것.
        /// 무드 정렬로 나온 곡에만 있고 콜드스타트·무작위·검색·큐레이션은 nil이다.
        let similarTo: SimilarTrack?

        struct SimilarTrack: Decodable {
            let trackId: Int
            let trackName: String
            let artistName: String
        }
    }

    /// 이번 주 큐레이션 세트. setKey는 세트가 교체될 때만 바뀌는 식별자로,
    /// 같은 세트를 이미 다 본 유저에게 다시 앞세우지 않기 위해 로컬에 저장한다.
    struct CurationResponse: Decodable {
        let setKey: String
        let items: [FeedItem]
    }

    /// 피드/검색 공통 응답. nextCursor 없으면 hasMore=false (피드 소진).
    struct FeedResponse: Decodable {
        let items: [FeedItem]
        let nextCursor: String?
        let hasMore: Bool
        /// 이 페이지가 유저 장르 풀을 소진하고 장르 무관 트랙으로 채워졌는지. 검색 응답엔 없어 optional.
        let genreExhausted: Bool?
    }

    /// 온보딩에서 직접 고를 인기곡 풀. 수동 큐레이션이라 정적이고 페이지네이션이 없다.
    /// 곡 정보는 피드와 같은 모양이라 `FeedItem`을 그대로 쓴다 — 서버도 같은 매퍼를 재사용한다.
    struct SeedPoolResponse: Decodable {
        let items: [FeedItem]
    }

    // MARK: Tracks

    struct TrackDetail: Decodable {
        let trackId: Int
        let trackName: String
        let artistName: String
        let collectionName: String
        let artworkUrl: String
        let trackViewUrl: String
        let releaseDate: String   // date-only("yyyy-MM-dd") — iso8601 파싱 안 되므로 String 유지
        let genreName: String
        let firstHypers: [UserSummary]   // 가장 먼저 하입한 순 최대 5명
    }

    struct UserSummary: Decodable {
        let userId: Int
        let nickname: String
        /// 하입한 시각. 백엔드 배포 전엔 필드가 없어 nil(옵셔널이라 디코딩 안 깨짐).
        let hypedAt: Date?
    }

    // MARK: Users

    /// `PUT /users/me/push-consent`·`POST /push/{id}/opt-out` 공통 응답.
    /// `processedAt`은 ISO-8601 문자열(Instant)이다 — 결과 통지 문구의 날짜가 된다.
    struct AdPushConsent: Decodable {
        let adPush: Bool
        let processedAt: String
    }

    /// `PUT /users/me/push-consent/night` 응답. 광고성 동의가 false면 켜기는 409 `AD_PUSH_CONSENT_REQUIRED`.
    struct AdPushNightConsent: Decodable {
        let nightPush: Bool
        let processedAt: String
    }

    struct UserProfile: Decodable {
        let nickname: String
        let isOnboardingComplete: Bool
        /// 디깅 성향. 켜져 있으면 하입한 곡과 비슷한 순으로, 꺼져 있으면 제약 없는 무작위로 온다.
        /// 옛 서버가 안 내려주는 경우를 대비해 옵셔널로 두고 읽는 쪽에서 켜짐으로 본다.
        let diggingMode: Bool?
        /// 광고성 알림 수신 동의(서버 `2866463`부터). 옛 서버엔 없어서 옵셔널 — 그땐 기기에 둔 마지막 응답값을 쓴다.
        let adPushConsent: Bool?
        /// 광고성 동의에 답한 시각(ISO-8601). null = 미응답(서버 `1bce18b`부터).
        let adPushConsentAt: String?
        /// 야간 광고성 동의. null = 미응답.
        let adPushNightConsent: Bool?
        // 서버는 genres도 같이 내려주지만 앱이 읽을 데가 없어졌다(장르 설정 화면 삭제).
    }

    struct NicknameResponse: Decodable {
        let nickname: String
    }

    struct HypeItem: Decodable {
        let userHypeTrackId: Int
        let trackId: Int
        let trackName: String
        let artistName: String
        let artworkUrl: String
        let previewUrl: String
        let hypedAt: Date   // date-time(ISO8601) — 클라 날짜 섹션 그룹핑용
        /// 추천 기준으로 고정한 곡인지. 시드 선택 화면이 현재 선택을 그리는 데 쓴다.
        let isSeed: Bool?
        /// Accept-Language 로케일(ko/en). 2026-10-20 서버(`8423757`)부터.
        let genreId: Int?
        let genreName: String?
    }

    /// 추천 기준 곡 장르 칩. `total` = `genres` count 합 = 하입한 곡 전체 수.
    struct HypeGenresResponse: Decodable {
        let total: Int
        let genres: [Genre]

        struct Genre: Decodable, Identifiable {
            let genreId: Int
            let genreName: String
            let count: Int
            var id: Int { genreId }
        }
    }

    /// 마이페이지 하입 목록. 커서는 마지막 userHypeTrackId(Int).
    struct HypeListResponse: Decodable {
        let items: [HypeItem]
        let nextCursor: Int?
    }

    /// 디깅 프로필 통계. 개수는 전부 재생 횟수가 아니라 **곡 종류 수**(COUNT DISTINCT).
    /// 유형·격차 헤드라인·잠금 판정은 서버가 모르고 클라(`DiggingStats`)가 이 숫자로 계산한다.
    /// 응답의 `range`는 요청값 그대로라 쓰지 않는다.
    struct UserStats: Decodable {
        let distinctListenedCount: Int
        let hypeCount: Int
        /// 전체 장르, count 내림차순.
        let listenedByGenre: [GenreCount]
        let hypedByGenre: [GenreCount]
        /// 상위 5개만 — 합계 용도로 쓰면 안 됨.
        let listenedByArtist: [ArtistCount]
        let hypedByArtist: [ArtistCount]

        struct GenreCount: Decodable {
            let genreName: String   // Accept-Language 로케일(ko/en)
            let count: Int
        }

        struct ArtistCount: Decodable {
            let artistName: String
            let count: Int
        }
    }

    // MARK: Picks

    /// 픽 목록 카드 1장. `title`이 nil이면 클라가 폴백 제목을 조립한다(`PickTitle`) —
    /// 서버에 저장하면 게시 시점 로케일로 굳어 영어 유저가 한국어를 본다.
    /// `reactions`는 카운트 0인 이모지 키가 아예 없다.
    struct Pick: Decodable, Identifiable {
        let pickId: Int
        /// 제목 수정(`PUT /picks/{id}/title`)이 낙관적으로 갈아끼운다. nil = 제목 없음(폴백).
        var title: String?
        let nickname: String
        let isMine: Bool
        /// 시딩(운영자) 픽. 렌더에도 쓰지만 존재 이유의 절반은 계측이다 —
        /// 이게 없으면 `pick_opened`에 시드/유저 구분이 안 붙어 시딩이 먹혔는지를 못 본다.
        /// 서버가 아직 안 내려주던 시절 응답도 디코드돼야 하므로 optional.
        var isOfficial: Bool? = nil
        let createdAt: Date
        let trackCount: Int
        let distinctArtistCount: Int
        let firstArtistName: String
        let firstTrackName: String
        /// position 오름차순 최대 3장. 100x100 원본이라 표시 전 `itunesArtworkURL(size:)`로 키운다.
        let thumbnails: [String]
        /// 낙관적 업데이트로 화면에서 바로 고친다.
        var reactions: [String: Int]
        var myReaction: String?
        /// 픽 상세를 연 횟수(= 재생 진입). 서버가 `GET /picks/{id}`에서 올린다.
        /// 카드는 **적은 값을 숨긴다** — `PickCard.playCountFloor` 참고.
        /// optional인 이유는 `isOfficial`과 같다: 서버가 안 내려주던 시절 응답도 디코드돼야 한다.
        var playCount: Int? = nil

        var id: Int { pickId }
    }

    struct PickListResponse: Decodable {
        let items: [Pick]
        let nextCursor: String?
        let hasMore: Bool
    }

    /// Picks 1.4.0 카드 한 장(메인·전체보기·다른 픽 공통). 유저 픽·에디터 픽·주간 추천이 같은 모양.
    /// **id는 kind마다 따로** — 목록 id는 `kind + id`(+ 1번 전체보기는 `round`).
    struct PickCard: Decodable, Identifiable, Hashable {
        enum Kind: String, Decodable { case user, editor, weekly }
        let kind: Kind
        let pickId: Int
        /// 주간은 늘 nil(앱이 `publishedAt`으로 만든다). 옛 유저 픽도 제목 없이 올린 건 nil.
        let title: String?
        /// 에디터·주간은 nil(= Dignify).
        let nickname: String?
        let isMine: Bool
        let publishedAt: Date
        let trackCount: Int
        /// 최대 2개, 서버 순서 그대로.
        let genres: [String]
        let coverUrl: String
        let description: String?
        let fireCount: Int
        let myFire: Bool
        /// 1번 섹션·1번 전체보기만. PostHog 속성용, 화면엔 안 보인다.
        let reason: String?
        /// 1번 전체보기만. 같은 순서를 몇 바퀴째 반복하는지(0부터).
        let round: Int?

        enum CodingKeys: String, CodingKey {
            case kind, pickId = "id", title, nickname, isMine, publishedAt, trackCount, genres,
                 coverUrl, description, fireCount, myFire, reason, round
        }

        var id: String { "\(kind.rawValue)-\(pickId)-\(round ?? 0)" }
        var isOfficial: Bool { kind != .user }
    }

    struct PickCardPage: Decodable {
        let items: [PickCard]
        /// nil = 끝. 해석하지 말고 그대로 다음 요청에 넘긴다.
        let nextCursor: String?
    }

    struct PickHome: Decodable {
        let match: [PickCard]
        let latest: [PickCard]
    }

    /// 픽 상세(`GET /picks/{kind}/{id}`). 진입해도 재생 수를 안 센다.
    struct PickBoardDetail: Decodable {
        let pick: PickCard
        /// 장르 전부.
        let genres: [String]
        /// 재생 순서.
        let tracks: [FeedItem]
        /// 아래 「다른 픽」 줄의 전체 개수.
        let otherCount: Int
    }

    /// 「내 사진」 한 칸. 픽을 올릴 때 `coverPhotoId`로 id를 보낸다.
    struct CoverPhoto: Decodable, Identifiable, Hashable {
        let id: Int
        let url: String
    }

    /// 재생용 상세. items가 피드와 같은 스키마라 `feedList`에 그대로 꽂는다(매핑 0).
    /// 30곡 상한이 있어 커서가 없다.
    struct PickDetail: Decodable {
        let items: [FeedItem]
    }

    /// 아티스트 요청 처리 상태. 서버가 새 값을 추가해도 깨지지 않게 미지 값은 pending으로 폴백.
    enum RequestStatus: String, Decodable {
        case pending = "PENDING", added = "ADDED", canceled = "CANCELED"
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = RequestStatus(rawValue: raw) ?? .pending
        }
    }

    struct ArtistRequest: Decodable, Identifiable {
        let id: Int
        let artistName: String
        let status: RequestStatus
        let cancelReason: String?   // status == .canceled 일 때만 채워짐
        let createdAt: Date         // date-time(ISO8601)
    }

    /// 내 요청 히스토리(최신순). 현실적으로 소량이라 페이지네이션 없이 전체를 준다.
    struct ArtistRequestListResponse: Decodable {
        let items: [ArtistRequest]
    }
}
