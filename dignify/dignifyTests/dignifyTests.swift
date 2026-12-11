//
//  dignifyTests.swift
//  dignifyTests
//
//  Created by 박경준 on 5/14/26.
//

import Foundation   // Locale — import는 전이되지 않아서 @testable import만으론 안 온다.
import Testing
@testable import dignify

struct dignifyTests {

    @Test func fadeVolumeRamps() async throws {
        let f = FeedAudioController.fadeVolume
        // fade in: 0→1 over first second
        #expect(f(0, 30, 1, 2) == 0)
        #expect(f(0.5, 30, 1, 2) == 0.5)
        // 중간 구간은 풀 볼륨
        #expect(f(15, 30, 1, 2) == 1)
        // fade out: 종료 2초 전부터 1→0
        #expect(f(29, 30, 1, 2) == 0.5)
        #expect(abs(f(30, 30, 1, 2)) < 0.0001)
    }

    @MainActor
    @Test func listenFiresOnceAfterThreshold() {
        let audio = FeedAudioController()
        var fired: [Int] = []
        audio.onListen = { fired.append($0) }

        // 훑고 지나간 스와이프는 청취가 아니다.
        audio.recordListenIfNeeded(trackId: 1, playedFor: 4.9)
        #expect(fired.isEmpty)

        audio.recordListenIfNeeded(trackId: 1, playedFor: 5)
        #expect(fired == [1])

        // 루프로 위치가 0으로 돌아가 임계값을 다시 넘어도 재발사하지 않는다.
        audio.recordListenIfNeeded(trackId: 1, playedFor: 0.1)
        audio.recordListenIfNeeded(trackId: 1, playedFor: 12)
        #expect(fired == [1])

        audio.recordListenIfNeeded(trackId: 2, playedFor: 7)
        #expect(fired == [1, 2])
    }

    @MainActor
    @Test func playbackStartFiresOnceWhenAudioActuallyMoves() {
        let audio = FeedAudioController()
        var fired: [Int] = []
        audio.onPlaybackStart = { trackId, _ in fired.append(trackId) }

        // 시작을 열지 않았으면 위치가 흘러도 발사하지 않는다(마이페이지 미리듣기 등).
        audio.reportPlaybackStartIfNeeded(trackId: 1, position: 0.5)
        #expect(fired.isEmpty)

        // play()를 불렀어도 위치가 0이면 아직 무음 — 버퍼링 중이다.
        audio.markPlayRequested()
        audio.reportPlaybackStartIfNeeded(trackId: 1, position: 0)
        #expect(fired.isEmpty)

        audio.reportPlaybackStartIfNeeded(trackId: 1, position: 0.05)
        #expect(fired == [1])

        // 같은 트랙이 계속 흘러도, 루프로 0에 돌아왔다 다시 흘러도 재발사하지 않는다.
        audio.reportPlaybackStartIfNeeded(trackId: 1, position: 1.2)
        audio.reportPlaybackStartIfNeeded(trackId: 1, position: 0.1)
        #expect(fired == [1])

        // 다음 트랙은 setCurrent가 다시 열어줘야 발사된다.
        audio.reportPlaybackStartIfNeeded(trackId: 2, position: 0.4)
        #expect(fired == [1])
        audio.markPlayRequested()
        audio.reportPlaybackStartIfNeeded(trackId: 2, position: 0.4)
        #expect(fired == [1, 2])
    }

    @MainActor
    @Test func dwellAccumulatesAcrossLoops() {
        let audio = FeedAudioController()
        var fired: [(Int, Double)] = []
        audio.onDwell = { fired.append(($0, $1)) }

        // currentTrackId가 없으면(피드 밖) 발사하지 않는다.
        audio.advanceDwell(to: 3)
        audio.flushDwell()
        #expect(fired.isEmpty)

        audio.togglePreview(trackId: 7, url: URL(string: "https://example.com/a.m4a")!)
        audio.advanceDwell(to: 4)
        audio.advanceDwell(to: 29)
        audio.advanceDwell(to: 0.2)     // 루프 — 직전 위치가 누적으로 넘어간다.
        audio.advanceDwell(to: 6)
        audio.flushDwell()
        #expect(fired.count == 1)
        #expect(abs(fired[0].1 - 35) < 0.0001)
        #expect(fired[0].0 == 7)

        // flush 후엔 카운터가 비어 재발사되지 않는다.
        audio.flushDwell()
        #expect(fired.count == 1)
    }

    @Test func whatsNewShowsOnlyOnUpdate() {
        let current = Changelog.releases.first!.version
        func show(_ lastSeen: String, returning: Bool = false) -> Bool {
            Changelog.shouldShowWhatsNew(lastSeen: lastSeen, current: current, isReturningUser: returning)
        }
        // 이전 버전에서 올라오면 뜬다.
        #expect(show("1.0.3") == true)
        // 같은 버전 재실행엔 안 뜬다.
        #expect(show(current) == false)
        // 첫 버전추적 실행(lastSeen 빈 값): 신규 온보딩 유저는 제외, 기존 유저만 표시.
        #expect(show("", returning: false) == false)
        #expect(show("", returning: true) == true)
        // 노트 없는 버전으로 올라가면 안 뜬다(returning이어도).
        #expect(Changelog.shouldShowWhatsNew(lastSeen: "1.0.3", current: "9.9.9", isReturningUser: true) == false)
    }

    /// 픽 폴백 제목은 서버에 저장하지 않고 매번 클라가 조립하므로, 분기가 어긋나면
    /// 목록 전체의 제목이 한 번에 틀어진다. 3분기를 못박아 둔다.
    ///
    /// 기대값을 영어로 박아두면 시뮬레이터 언어가 한국어일 때 깨진다 —
    /// `String(localized:locale:)`의 `locale`은 언어 테이블을 고르지 않는다(번들이 고른다).
    /// 그래서 실행 중인 언어의 포맷 문자열을 번들에서 꺼내 기대값을 만든다.
    @Test func pickFallbackTitleBranches() {
        func title(tracks: Int, artists: Int) -> String {
            PickTitle.fallback(firstTrack: "Ivy", firstArtist: "Frank Ocean",
                               trackCount: tracks, distinctArtistCount: artists)
        }
        // 키가 테이블에 없으면 키 자체가 돌아오고, 그게 곧 en 원문이다.
        func expected(_ key: String, _ args: CVarArg...) -> String {
            String(format: Bundle.main.localizedString(forKey: key, value: nil, table: nil),
                   arguments: args)
        }
        #expect(title(tracks: 1, artists: 1) == expected("%@ by %@", "Ivy", "Frank Ocean"))
        #expect(title(tracks: 7, artists: 1)
                == expected("%@ by %@ and %lld more", "Ivy", "Frank Ocean", 6))
        // 아티스트가 여럿이면 곡 수가 아니라 아티스트 수로 센다.
        #expect(title(tracks: 7, artists: 4) == expected("%@ and %lld others", "Frank Ocean", 3))

        // 공백만 남은 제목은 nil로 보낸다 — 빈 문자열과 null이 둘 다 "제목 없음"이면 판정이 갈린다.
        #expect(PickTitle.normalized("   ") == nil)
        #expect(PickTitle.normalized("   여름밤 ") == "여름밤")
    }

    /// ko 어순이 en과 반대라 xcstrings에 위치 인자(`%2$@`)가 들어가 있다. 순서가 어긋나면
    /// "Ivy의 Frank Ocean" 같은 문장이 나오는데, 크래시가 없어 눈으로만 잡힌다.
    ///
    /// `String(localized:locale:)`으로는 검증할 수 없다 — `locale`은 숫자·날짜 표시 형식만
    /// 바꾸고, 어느 언어 테이블을 읽을지는 번들이 정한다(테스트 프로세스는 en으로 뜬다).
    /// 그래서 ko.lproj를 직접 열어 컴파일된 문자열을 꺼내 포맷한다.
    @Test func koreanTitleArgumentsStayInOrder() throws {
        let ko = try #require(Bundle.main.path(forResource: "ko", ofType: "lproj").flatMap(Bundle.init(path:)),
                              "앱 번들에 ko.lproj가 없다 — 한국어가 빌드에 안 실렸다")
        // 키가 없으면 키 자체가 돌아오므로 아래 비교에서 그대로 드러난다.
        func format(_ key: String, _ args: CVarArg...) -> String {
            String(format: ko.localizedString(forKey: key, value: nil, table: nil), arguments: args)
        }
        #expect(format("%@ by %@", "Ivy", "Frank Ocean") == "Frank Ocean의 Ivy")
        #expect(format("%@ by %@ and %lld more", "Ivy", "Frank Ocean", 6) == "Frank Ocean의 Ivy 외 6곡")
        #expect(format("%@ and %lld others", "Frank Ocean", 3) == "Frank Ocean 외 3명")
    }

    /// 두 축이 어떻게 나오든 유형이 하나로 정해진다. 유형은 이제 행동으로만 확정된다
    /// — 온보딩 퀴즈(예상 유형)는 소리 2지선다로 대체되면서 사라졌다.
    @Test func diggingTypeMapping() {
        #expect(DiggingType(selective: true, concentrated: true) == .purist)
        #expect(DiggingType(selective: true, concentrated: false) == .restlessCurator)
        #expect(DiggingType(selective: false, concentrated: true) == .loyalist)
        #expect(DiggingType(selective: false, concentrated: false) == .omnivore)
    }

    /// 하입 직후 재구성 — 이미 지나간 곡이 새 페이지 상위로 올라와도 다시 안 보여야 한다.
    /// 정렬 기준(시드)이 바뀌는 게 이 기능의 전부라, 서버가 같은 곡을 다시 주는 건 정상이고
    /// 걸러내는 건 클라 몫이다.
    @Test func upcomingDropsAlreadySeenTracks() {
        func feed(_ id: Int) -> Feed {
            Feed(trackId: id, trackName: "t\(id)", artistName: "a", artworkUrl: "",
                 previewUrl: "", trackViewUrl: "", isHyped: false,
                 genreName: nil, genreNameEn: nil)
        }
        let kept = [feed(1), feed(2), feed(3)]

        // 겹치는 1·3은 빠지고 순서는 서버가 준 그대로 유지된다.
        let tail = FeedView.upcoming(after: kept, from: [feed(3), feed(9), feed(1), feed(7)])
        #expect(tail.map(\.trackId) == [9, 7])

        // 전부 겹치면 빈 배열 — 호출부가 이걸 보고 기존 꼬리를 그대로 둔다.
        #expect(FeedView.upcoming(after: kept, from: [feed(2), feed(1)]).isEmpty)

        // 첫 진입처럼 지나간 곡이 없으면 받은 그대로.
        #expect(FeedView.upcoming(after: [], from: [feed(5), feed(6)]).map(\.trackId) == [5, 6])
    }

    /// 동의 팝업 「나중에」·시트 「일주일 동안 안 보기」 뒤 7일. 띄운 적 없으면(0) 바로 통과.
    @MainActor @Test func consentOfferWaitsSevenDays() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day = 24.0 * 60 * 60
        #expect(FeedView.isPastCooldown(0, now: now))
        #expect(!FeedView.isPastCooldown(now.timeIntervalSince1970 - 6 * day, now: now))
        #expect(FeedView.isPastCooldown(now.timeIntervalSince1970 - 7 * day, now: now))
    }

    /// 결과 통지 날짜는 서버 처리 시각(UTC)을 기기 시간대로 바꾼 날이다. 한국 새벽 처리분이 전날로 찍히면 안 된다.
    @Test func consentNoticeUsesLocalDate() {
        let utcEvening = "2026-10-29T20:30:00.123456Z"   // 한국 10-30 05:30
        let text = AppSession.consentNoticeText(adPush: true, processedAt: utcEvening)
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyy-MM-dd"
        #expect(text.contains(local.string(from: Date(timeIntervalSince1970: 1_793_305_800))))
        // 파싱이 안 되는 값이면 앞 10자로 물러선다.
        #expect(AppSession.consentNoticeText(adPush: false, processedAt: "2026-10-30 junk").contains("2026-10-30"))
        #expect(AppSession.consentNoticeText(adPush: true, night: true, processedAt: utcEvening) != text)
    }

    /// 백그라운드 재생분이 섞인 체류는 발사 시점이 포그라운드여도 그렇게 표시돼야 한다.
    /// 발사 시점만 보면 "주머니에서 10분 듣고 복귀해 스와이프"가 포그라운드 체류로 기록되고,
    /// 중앙값 2.0초짜리 분포에 600초 표본이 섞인다.
    @MainActor
    @Test func backgroundDwellStaysMarkedUntilFlush() {
        func feed(_ id: Int) -> Feed {
            Feed(trackId: id, trackName: "t\(id)", artistName: "a", artworkUrl: "",
                 previewUrl: "https://example.com/\(id).m4a", trackViewUrl: "", isHyped: false,
                 genreName: nil, genreNameEn: nil)
        }
        let audio = FeedAudioController()
        var marks: [Bool] = []
        audio.onDwell = { _, _ in marks.append(audio.dwellHadBackground) }

        audio.updateWindow(feeds: [feed(1), feed(2)], current: 0)
        audio.enterBackground()      // 주머니에서 계속 재생
        audio.advanceDwell(to: 30)
        audio.enterForeground()      // 복귀해서 스와이프 — 발사는 포그라운드에서 일어난다
        audio.flushDwell()
        #expect(marks == [true])

        // flush가 표시를 내려서 다음 트랙 체류는 깨끗하다.
        audio.advanceDwell(to: 4)
        audio.flushDwell()
        #expect(marks == [true, false])
    }

    /// 네트워크 팝업은 연결 실패에만. 서버가 답한 실패와 탭 이동으로 취소된 요청에 뜨면 안 된다.
    @Test func connectionPopupOnlyForTransportFailures() {
        #expect(APIError.isConnectionFailure(APIError.transport(URLError(.notConnectedToInternet))))
        #expect(APIError.isConnectionFailure(APIError.transport(URLError(.timedOut))))
        #expect(!APIError.isConnectionFailure(APIError.transport(URLError(.cancelled))))
        #expect(!APIError.isConnectionFailure(APIError.transport(CancellationError())))
        #expect(!APIError.isConnectionFailure(APIError.server(code: "X", message: "", status: 400)))
    }

    /// 백그라운드에서 앱이 종료돼도 나가기 전 체류는 이미 나가 있어야 하고,
    /// 이어진 재생분에 그 시간이 두 번 들어가면 안 된다.
    @MainActor
    @Test func enteringBackgroundSendsForegroundDwellOnce() {
        func feed(_ id: Int) -> Feed {
            Feed(trackId: id, trackName: "t\(id)", artistName: "a", artworkUrl: "",
                 previewUrl: "https://example.com/\(id).m4a", trackViewUrl: "", isHyped: false,
                 genreName: nil, genreNameEn: nil)
        }
        let audio = FeedAudioController()
        var seconds: [Double] = []
        var marks: [Bool] = []
        audio.onDwell = { seconds.append($1); marks.append(audio.dwellHadBackground) }

        audio.updateWindow(feeds: [feed(1), feed(2)], current: 0)
        audio.advanceDwell(to: 5)
        audio.enterBackground()
        #expect(seconds == [5])

        audio.advanceDwell(to: 12)
        audio.advanceDwell(to: 3)        // 한 바퀴 돌았다
        audio.enterForeground()
        audio.flushDwell()
        #expect(seconds == [5, 10])      // (12 - 5) + 3
        #expect(marks == [false, true])

        // 나간 뒤 재생이 이어지지 않았으면 두 번째 건은 없다.
        audio.advanceDwell(to: 4)
        audio.enterBackground()
        audio.flushDwell()
        #expect(seconds == [5, 10, 4])
    }

    /// `track_card_dwell`은 `track_viewed` 한 번에 꼭 한 번. 소리가 안 났어도 온다.
    @MainActor
    @Test func cardDwellFiresOncePerViewWithoutPlayback() {
        func feed(_ id: Int) -> Feed {
            Feed(trackId: id, trackName: "t\(id)", artistName: "a", artworkUrl: "",
                 previewUrl: "https://example.com/\(id).m4a", trackViewUrl: "", isHyped: false,
                 genreName: nil, genreNameEn: nil)
        }
        let feeds = [feed(1), feed(2), feed(3)]
        let audio = FeedAudioController()
        var ended: [Int] = []
        var marks: [Bool] = []
        audio.onCardDwell = { ended.append($0.trackId); marks.append($0.background) }

        audio.updateWindow(feeds: feeds, current: 0)
        audio.beginCard(trackId: 1, source: "feed")
        audio.updateWindow(feeds: feeds, current: 0)     // 같은 곡이면 끝난 게 아니다
        #expect(ended.isEmpty)

        audio.updateWindow(feeds: feeds, current: 1)     // 소리 나기 전에 넘김
        audio.beginCard(trackId: 2, source: "feed")
        #expect(ended == [1])

        audio.enterBackground()                          // 나가는 순간 보내고
        audio.enterForeground()
        audio.updateWindow(feeds: feeds, current: 2)     // 돌아와 넘겨도 다시 안 보낸다
        #expect(ended == [1, 2])

        audio.beginCard(trackId: 3, source: "feed")
        audio.stop()
        audio.stop()
        #expect(ended == [1, 2, 3])
        #expect(marks == [false, false, false])
    }

    /// 화면에서는 루프(스와이프가 있다), 백그라운드에서는 다음 곡(스와이프가 없다).
    @MainActor
    @Test func trackEndAdvancesOnlyInBackground() {
        func feed(_ id: Int) -> Feed {
            Feed(trackId: id, trackName: "t\(id)", artistName: "a", artworkUrl: "",
                 previewUrl: "https://example.com/\(id).m4a", trackViewUrl: "", isHyped: false,
                 genreName: nil, genreNameEn: nil)
        }
        let audio = FeedAudioController()
        var seeks: [Int] = []
        audio.onRemoteSeek = { seeks.append($0) }
        audio.updateWindow(feeds: [feed(1), feed(2)], current: 0)

        #expect(audio.handleTrackEnd(id: 1) == false)
        #expect(seeks.isEmpty)

        audio.enterBackground()
        #expect(audio.handleTrackEnd(id: 1) == true)
        #expect(seeks == [1])

        // 현재 트랙이 아닌 플레이어가 끝나면 무시한다.
        #expect(audio.handleTrackEnd(id: 2) == false)
        #expect(seeks == [1])
    }

}
