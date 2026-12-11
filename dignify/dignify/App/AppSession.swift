import Foundation
import Observation
import PostHog
import UIKit
// UNUserNotificationCenter 콜백이 non-Sendable 타입을 넘겨줘 Swift 6 검사에 걸린다.
// 우리 쪽에서 고칠 수 있는 게 아니라(프레임워크가 아직 Sendable 표기가 없다) 경고만 끈다.
@preconcurrency import UserNotifications

@MainActor
@Observable
final class AppSession {
    /// AppDelegate가 APNs 토큰을 넘길 수 있게 살아있는 단일 인스턴스를 노출한다.
    /// 앱 수명 동안 AppRootView가 하나만 소유하므로 weak static으로 충분.
    static weak var current: AppSession?

    var authState: AuthState = .unknown

    /// 게스트가 계정 기능(하입·마이페이지 등)을 시도할 때 로그인 시트를 띄우는 트리거.
    /// 게이트 지점들이 true로 올리고, MainTabView가 시트로 관찰한다.
    var pendingSignIn = false

    /// 게스트가 막힌 자리에서 부른다. `source` = 하려던 일(`like`·`track_detail`·`pick_create`…).
    /// 뒤이은 `signed_in`과 이으면 무엇이 로그인으로 이어지는지 보인다.
    func requestSignIn(source: String) {
        PostHogSDK.shared.capture("sign_in_prompted", properties: ["source": source])
        pendingSignIn = true
    }

    /// 하입 상태 변경 브로드캐스트(trackId → 최신 하입 여부). 하입을 토글하는 화면이
    /// 기록하고, 같은 트랙을 들고 있는 다른 화면(피드↔마이페이지)이 관찰해 UI를 맞춘다.
    var hypeState: [Int: Bool] = [:]

    /// 소리를 내는 커버(소리 2지선다)가 떠 있는 동안 참. 피드는 탭 전환으로만 멈추는데
    /// 커버는 탭을 안 바꾸므로, 이 값이 없으면 아래 피드가 계속 울려 오디오가 겹친다.
    var modalAudioActive = false

    /// 디깅 성향. 마이페이지 스위치와 피드 안 버튼이 같은 값을 본다 — 두 곳에 각자 상태를 두면
    /// 한쪽에서 끄고 다른 쪽에 가면 켜진 것으로 보인다. 앱 시작 때 /users/me로 채운다.
    var diggingMode = true

    /// 하입이 **서버에 반영된 뒤에** 오른다. 하입 수에서 파생된 화면(디깅 프로필 통계)이
    /// 이걸 관찰해 숫자를 다시 받는다. 낙관적 갱신 시점에 올리면 삭제가 도착하기 전에
    /// 통계를 다시 받아 옛 숫자가 그대로 돌아온다.
    var hypeChangeToken = 0

    /// 피드를 처음부터 다시 받아야 할 때 올린다. 지금 쓰는 곳은 소리 2지선다 하나뿐 —
    /// 라운드에서 고른 곡이 시드가 되므로 정렬 기준 자체가 바뀐다(부분 교체로는 부족하다).
    var feedReloadToken = 0

    /// 삭제가 확정된 픽 id. 픽 목록과 프로필의 내 픽이 각자 자기 배열을 들고 있어서,
    /// 한쪽에서 지우면 다른 쪽엔 남아 있는다 — 하입이 `hypeState`로 푸는 것과 같은 문제다.
    /// 목록을 다시 받는 대신 걸러내기만 한다(스크롤·페이지가 안 날아간다).
    /// **서버 삭제가 성공한 뒤에만 넣는다.** 세션 한정이라 영속화하지 않는다.
    var deletedPickIds: Set<Int> = []

    /// 픽 🔥·제목 수정의 낙관적 값(유저 픽 id 기준). 같은 픽이 메인·전체보기·상세에 각자 카드로 들고 있어서
    /// 한 곳에서 바꾼 게 다른 곳에도 보이게 여기 한 벌만 둔다. 세션 한정 — 다시 받으면 서버 값과 같아진다.
    var pickFires: [Int: PickFire] = [:]
    var pickTitles: [Int: String?] = [:]
    var pickCovers: [Int: String] = [:]
    /// 픽 수정이 저장될 때마다 오른다. 상세·메인·프로필이 보고 다시 받는다.
    var pickEditToken = 0

    /// 공유 링크로 연 픽. `PickListView`가 상세로 밀어 넣고 비운다. 로그인 전이면 들어온 뒤에 열린다.
    var pendingPickLink: API.PickCard?

    /// 현재 선택된 탭. MainTabView가 소유·바인딩하고, 피드가 "지금 피드 탭인가"를
    /// 결정적으로 판단해 다른 탭에 있을 때 오디오를 켜지 않도록 쓴다.
    /// (onAppear/onDisappear는 TabView에서 신뢰할 수 없어 이 값으로 대체.)
    var selectedTab: AppTab = .feed

    /// 이번 실행에서 넘긴 트랙 카드 수. 리뷰 요청 시점 판단에만 쓴다.
    /// 청취(5초 이상)가 아니라 노출로 세는 이유는 도달 규모다 — 실측 세션당 청취
    /// 중앙값이 4곡이라, 청취를 임계로 삼으면 프롬프트가 거의 안 뜬다.
    /// 뷰가 아니라 여기 두는 이유: 픽 재생은 별도 FeedView 인스턴스라(fullScreenCover)
    /// 뷰에 두면 같은 세션의 디깅이 두 통으로 갈린다.
    var sessionTrackViews = 0

    /// 알림을 눌러 들어왔음을 피드에 알리는 대기 항목. 피드가 읽고 즉시 비운다.
    /// **탭할 때마다 덮어쓴다** — 신곡·주간 추천을 차례로 누르면 나중 것이 앞에 와야 한다.
    /// 큐레이션은 곡 id 없이 오고(세트를 서버에서 받는다), 이미 완주한 세트라도 이때는 다시 앞세운다.
    var pendingPushOpen: PushOpen?

    /// 이번 실행에 알림 권한·광고성 동의 팝업을 이미 띄웠는가. 메모리라 실행마다 꺼진다.
    /// 피드·픽·아티스트 요청이 같은 값을 본다 — 한 실행에 팝업이 두 번 뜨지 않게.
    /// **노출 기록(`didOfferAdConsent` 등)과 섞지 말 것.** 그건 팝업마다 따로라야 한쪽을 본 유저에게
    /// 다른 쪽이 영영 안 뜨는 일이 없다.
    var didShowPermissionPopup = false

    /// 처리 결과 토스트(동의·거부 결과 통지 제50조 7항, 저장 실패 등). MainTabView 한 곳에서 그린다.
    var toast: DSToastItem?

    /// 야간 광고성 동의. nil = 미응답(야간 동의 팝업 조건). 마이 › 알림 토글도 이 값을 본다.
    var adPushNight: Bool?
    /// 이번 실행에 광고성 동의를 받았는가. 받은 실행엔 야간 동의를 묻지 않는다(다음 실행부터).
    var acceptedAdPushThisLaunch = false
    /// 업데이트 소식 시트가 떠 있는가. 첫 실행 동의 팝업은 이게 닫힌 직후에 뜬다(기존 유저).
    var showingWhatsNew = false
    /// 광고성 동의는 받았는데 기기 알림이 거부 상태 — 「설정 열기」 안내 팝업(MainTabView).
    /// 시스템 권한 팝업은 거부 뒤엔 다시 안 뜨니 설정 앱으로 보낸다. 자동으로 열지 않고 유저가 누를 때만.
    /// 값 = 계측 source.
    var pushSettingsGuideSource: String?

    /// 픽 반응 푸시로 진입했음. 마이페이지가 읽고 디깅 프로필(= 내 픽 목록)로 밀어 올린다.
    /// **여기까지가 지금 페이로드로 갈 수 있는 최선이다** — 어느 픽인지가 안 실려 온다.
    /// 서버가 `pickId`를 실으면 그 픽 상세로 바로 보낼 수 있다(`TODO.md` P6).
    var pendingMyPicksOpen = false

    /// 게스트 → 로그인으로 들어왔는가. 신규 유저 온보딩이 곡 후보를 받는 동안의 로딩에
    /// 원형 인디케이터를 붙일지만 가른다(바로 로그인은 로고만).
    var signedInFromGuest = false

    /// 온보딩 「피드 구성 중」 화면이 미리 받아 둔 첫 피드. 피드가 첫 페치 대신 한 번 꺼내 쓰고 비운다 —
    /// 대기 화면이 응답을 기다렸는데 피드가 같은 요청을 또 보내면 기다린 의미가 없다.
    var prefetchedFeed: API.FeedResponse?

    /// 게스트가 코치마크에서 더블탭한 곡. 로그인하면 서버에 하입으로 올리고 지운다(feed_coachmark 1.0 #8).
    /// 곡 고르기에 미리 골라 두지 않는다 — 하입 기록으로만 남는다.
    static let guestHypeKey = "guestHypeTrackId"

    let api: APIClient

    // ponytail: 상수 하나에 #if DEBUG 분기. 환경이 셋 이상 되면 그때 config로.
    // 기본 인자는 nonisolated 문맥에서 평가되므로 이 상수도 격리 밖에 둔다.
    //
    // "localhost"가 아니라 IP 리터럴로 쓰는 이유는 ATS다 — 비정규 도메인은 막히고(예외 키를 넣으려면
    // Info.plist를 만들어야 하는데 이 타깃은 GENERATE_INFOPLIST_FILE=YES다) IP는 ATS가 적용되지 않는다.
    //
    // 127.0.0.1이 아니라 맥의 LAN IP다 — 실기기에서 127.0.0.1은 폰 자신이라 요청이 서버까지 못 간다
    // (로그인 실패가 인증 문제로 보이지만 실은 연결이 안 된 것). 시뮬레이터도 이 주소로 닿는다.
    // 네트워크가 바뀌면 갱신할 것: `ipconfig getifaddr en0`
    #if DEBUG
    nonisolated static let baseURL = URL(string: "http://192.168.0.166:8080")!
    #else
    nonisolated static let baseURL = URL(string: "https://dignify-backend-460750160818.us-central1.run.app")!
    #endif

    init(api: APIClient = APIClient(baseURL: AppSession.baseURL)) {
        self.api = api
        AppSession.current = self
    }

    // MARK: - Push notifications

    /// 시스템 팝업은 설치당 한 번뿐이라, 자체 안내 화면(PushOptInView)을 띄울지
    /// 판단할 때 쓴다. 이미 허용/거부된 상태면 안내를 보여줄 이유가 없다.
    /// async notificationSettings()를 그대로 await 하면 non-Sendable인 UNNotificationSettings가
    /// MainActor 경계를 넘는다. 콜백 안에서 Bool로 접어 넘기면 건너오는 값이 Sendable뿐이다.
    func pushAuthorizationUndecided() async -> Bool {
        await pushAuthorizationStatus() == .notDetermined
    }

    func pushAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    // MARK: - 광고성 알림 수신 동의

    /// 서버가 마지막으로 알려 준 동의 값. 설정 화면 토글이 `@AppStorage`로 같은 키를 본다.
    /// 실행마다 `/users/me`의 `adPushConsent`로 덮어쓴다(`refreshAuthState`) — 다른 기기·어드민에서 바뀐 것도 따라온다.
    static let adPushConsentKey = "adPushConsent"

    /// 동의·거부를 서버에 올리고 결과를 토스트로 통지한다. 실패하면 실패 토스트 + false(처리되지 않았으니 결과 통지는 없다).
    @discardableResult
    func setAdPushConsent(_ adPush: Bool) async -> Bool {
        guard let res = try? await api.send(.setAdPushConsent(adPush), as: API.AdPushConsent.self) else {
            showSaveFailedToast()
            return false
        }
        applyAdPushConsent(res)
        showConsentToast(adPush: res.adPush, processedAt: res.processedAt)
        return true
    }

    private func applyAdPushConsent(_ res: API.AdPushConsent) {
        UserDefaults.standard.set(res.adPush, forKey: Self.adPushConsentKey)
        // 서버가 광고성을 끄면 야간도 같이 끈다(야간이 true였을 때만 — null은 그대로).
        if !res.adPush, adPushNight == true { adPushNight = false }
        if res.adPush { acceptedAdPushThisLaunch = true }
    }

    /// 「알림 받기」(첫 실행 팝업·좋아요 시트·설정 토글). 순서: 동의 저장 → 기기 권한이 「설정 전」이면 OS 팝업 → 결과 토스트.
    /// OS 권한은 광고 수신 동의가 아니라서(KISA Q&A 02-03) 둘을 따로 처리한다.
    /// 거부 상태여도 설정 앱을 열지 않는다 — 꺼져 있으면 마이 › 알림 「기기 알림 권한」에서 켠다.
    /// 이미 동의한 유저(권한만 설정 전)는 다시 저장하지 않는다 — 동의일을 덮어쓰고 통지가 또 뜬다.
    @discardableResult
    func acceptAdPush(source: String) async -> Bool {
        var saved: API.AdPushConsent?
        if !UserDefaults.standard.bool(forKey: Self.adPushConsentKey) {
            guard let res = try? await api.send(.setAdPushConsent(true), as: API.AdPushConsent.self) else {
                showSaveFailedToast()
                return false
            }
            applyAdPushConsent(res)
            saved = res
        }
        let status = await pushAuthorizationStatus()
        if status == .notDetermined {
            _ = await promptPushAuthorization(source: source)
        } else if status == .denied {
            // 기획 0-5: OS 거부 + 동의 → 「설정에서 알림 켜기」 안내. 결과 토스트는 아래에서 같이 뜬다.
            pushSettingsGuideSource = source
            PostHogSDK.shared.capture("push_settings_guide_shown", properties: ["source": source])
        } else {
            requestPushAuthorization(source: source, promptIfUndecided: false)
        }
        if let saved { showConsentToast(adPush: saved.adPush, processedAt: saved.processedAt) }
        return true
    }

    /// 시스템 알림 권한 팝업. 「설정 전」일 때만 부를 것(정한 뒤엔 팝업 없이 지금 값이 온다). 허용이면 APNs 등록까지.
    func promptPushAuthorization(source: String) async -> Bool {
        let granted = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        PostHogSDK.shared.capture("push_permission_result", properties: ["granted": granted, "source": source])
        if granted { UIApplication.shared.registerForRemoteNotifications() }
        return granted
    }

    enum NightConsentResult { case saved, failed, needsAdConsent }

    /// 야간 광고성 동의. 광고성 동의 없이 켜면 서버가 409 `AD_PUSH_CONSENT_REQUIRED`.
    /// 결과·실패 토스트는 여기서 띄우고, 「먼저 동의」 안내는 부르는 쪽이 정한다.
    func setAdPushNightConsent(_ on: Bool) async -> NightConsentResult {
        do {
            let res = try await api.send(.setAdPushNightConsent(on), as: API.AdPushNightConsent.self)
            adPushNight = res.nightPush
            showConsentToast(adPush: res.nightPush, night: true, processedAt: res.processedAt)
            return .saved
        } catch APIError.server(let code, _, _) where code == "AD_PUSH_CONSENT_REQUIRED" {
            return .needsAdConsent
        } catch {
            showSaveFailedToast()
            return .failed
        }
    }

    /// `/users/me` 응답의 동의 상태를 반영한다(실행마다 + 마이 진입). 옛 서버엔 필드가 없어 그때는 손대지 않는다.
    func applyConsent(from profile: API.UserProfile) {
        if let adPush = profile.adPushConsent {
            UserDefaults.standard.set(adPush, forKey: Self.adPushConsentKey)
            adPushNight = profile.adPushNightConsent
        }
    }

    func showConsentToast(adPush: Bool, night: Bool = false, processedAt: String) {
        toast = DSToastItem(title: String(localized: "Notification settings saved"),
                            message: Self.consentNoticeText(adPush: adPush, night: night, processedAt: processedAt))
    }

    func showSaveFailedToast() {
        toast = DSToastItem(title: String(localized: "Couldn't save. Please try again."))
    }

    /// 「Dignify의 (야간) 광고성 정보를 YYYY-MM-DD에 동의했어요 / 거부했어요」(마침표 없음, 2026-11-17 확정).
    /// 날짜는 서버 처리 시각을 기기 시간대로 — 한국 0~9시 처리분이 UTC 날짜로 하루 밀리지 않게.
    /// 파싱이 안 되면 앞 10자(UTC 날짜)로 물러선다.
    nonisolated static func consentNoticeText(adPush: Bool, night: Bool = false, processedAt: String) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = iso.date(from: processedAt)
            ?? { iso.formatOptions = [.withInternetDateTime]; return iso.date(from: processedAt) }()
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_US_POSIX")
        out.dateFormat = "yyyy-MM-dd"
        let day = date.map(out.string(from:)) ?? String(processedAt.prefix(10))
        switch (night, adPush) {
        case (false, true): return String(localized: "You opted in to Dignify ad notifications on \(day)")
        case (false, false): return String(localized: "You opted out of Dignify ad notifications on \(day)")
        case (true, true): return String(localized: "You opted in to Dignify night-time ad notifications on \(day)")
        case (true, false): return String(localized: "You opted out of Dignify night-time ad notifications on \(day)")
        }
    }

    /// 아티스트 요청 직후, 그리고 PushOptInView에서 "알림 받기"를 누를 때 호출.
    /// 아직 안 물어봤으면 권한을 요청하고, 이미 허용됐으면 토큰만 갱신한다.
    /// 거부 상태면 조용히 무시(재알림 안 함).
    ///
    /// `source`는 시스템 팝업을 어느 맥락에서 태웠는지 구분한다. 요청 지점별 수락률을
    /// 비교하려는 것이므로 호출부를 추가하면 여기도 같이 늘려야 한다.
    ///
    /// `promptIfUndecided=false`는 시스템 팝업 없이 토큰만 다시 올리는 모드다. 실행마다 부르는
    /// 쪽에서 쓴다 — 여기서 팝업이 뜨면 소프트 프롬프트 설계(거절을 안 만들어 .notDetermined를
    /// 살려두는 것)가 통째로 무너진다.
    func requestPushAuthorization(source: String, promptIfUndecided: Bool = true) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                guard promptIfUndecided else { return }
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                    PostHogSDK.shared.capture("push_permission_result",
                                              properties: ["granted": granted, "source": source])
                    guard granted else { return }
                    Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
                }
            case .authorized, .provisional, .ephemeral:
                Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
            default:
                break   // denied 등 → 무시
            }
        }
    }

    /// AppDelegate가 APNs 토큰을 받으면 호출. 로그인 유저의 토큰만 서버에 등록한다.
    /// environment는 빌드 종류로 결정 — 디버그=sandbox, 릴리스(TestFlight/출시)=production.
    func registerDeviceToken(_ hex: String) {
        guard authState == .signedIn else {
            print("[Push] 토큰 수신했지만 미로그인 상태 → 등록 스킵")
            return
        }
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        // 타임존을 같이 올려야 서버가 기기 로컬 시각으로 발송할 수 있다. 유저가
        // Asia/Seoul과 America/*로 갈려 있어 UTC 고정 발송은 한쪽이 반드시 새벽이 된다.
        let timeZone = TimeZone.current.identifier
        Task {
            do {
                try await api.send(.deviceToken(token: hex, environment: environment, timeZone: timeZone))
                print("[Push] 디바이스 토큰 등록 성공 (\(environment))")
            } catch {
                print("[Push] 디바이스 토큰 등록 실패: \(error)")
            }
        }
    }

    /// 앱 시작 시 저장된 토큰으로 초기 진입 상태를 결정한다.
    /// 토큰 없음 → signedOut. 토큰 있음 → /users/me로 온보딩 완료 여부 확인.
    func resolveInitialState() async {
        // refresh까지 실패하면(토큰 만료·무효) 로그아웃 상태로 되돌린다.
        // 단 게스트는 잃을 세션이 없으므로 signedOut으로 끌어내리지 않는다
        // (게스트가 인증 엔드포인트를 건드려 401이 나도 게스트 브라우징을 유지).
        // 안쪽 Task도 자기 캡처 목록을 갖는다 — 바깥 weak self를 그대로 참조하면
        // 동시 실행 클로저가 캡처된 var를 읽는 게 돼 Swift 6에선 에러다.
        await api.setOnAuthFailure { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.authState != .guest else { return }
                self.authState = .signedOut
            }
        }

        guard await api.isAuthenticated else {
            authState = .signedOut
            return
        }

        do {
            try await refreshAuthState()
        } catch {
            // onAuthFailure가 이미 처리했을 수 있으나 방어적으로 명시.
            authState = .signedOut
        }
    }

    /// 로그인 없이 피드 등 계정 무관 기능만 둘러보는 게스트 모드로 진입한다.
    func enterGuest() {
        authState = .guest
    }

    /// Apple identity token으로 로그인/가입 후 온보딩 여부에 따라 진입 상태를 결정한다.
    /// 실패 시 throw — 호출부(로그인 화면)가 에러를 표시한다.
    func signInWithApple(identityToken: String) async throws {
        signedInFromGuest = authState == .guest
        let tokens = try await api.send(.appleSignIn(identityToken: identityToken), as: AuthTokens.self)
        await api.setTokens(tokens)
        try await refreshAuthState()
        // 게스트→로그인 전환. distinct_id는 익명 그대로 이어져 전환 퍼널이 한 사람으로 연결된다.
        // ponytail: 백엔드가 안정적 userId를 안 내려줘 identify는 생략 — 익명 id로 리텐션·전환 다 나옴.
        PostHogSDK.shared.capture("signed_in", properties: ["is_new": authState == .onboardingRequired])
        pendingSignIn = false   // 게스트 게이트 시트에서 로그인한 경우 시트를 닫는다.
    }

    /// 로그아웃 — 서버에 refresh token revoke 요청(best-effort) 후 로컬 토큰을 폐기한다.
    func logout() async {
        if let token = await api.currentRefreshToken {
            // 기기 토큰을 같이 보내야 로그아웃한 기기에 광고성 알림이 안 간다(동의가 계정 기준이라).
            // 키는 AppDelegate.deviceTokenKey와 같다. 다시 로그인하면 토큰 등록이 표시를 푼다.
            let deviceToken = UserDefaults.standard.string(forKey: "apnsDeviceToken")
            try? await api.send(.logout(refreshToken: token, deviceToken: deviceToken))   // 실패해도 로컬은 정리.
        }
        await api.setTokens(nil)
        clearAccountLocalState()
        authState = .signedOut
    }

    /// 회원 탈퇴 — 서버 계정 삭제 후 로컬 토큰 폐기. 실패 시 throw(호출부가 표시).
    func withdraw() async throws {
        guard let token = await api.currentRefreshToken else {
            authState = .signedOut
            return
        }
        try await api.send(.withdraw(refreshToken: token))
        await api.setTokens(nil)
        clearAccountLocalState()
        authState = .signedOut
    }

    /// 계정에 묶인 로컬 상태를 지운다. 토큰만 폐기하면 같은 기기에서 다른 계정으로
    /// 로그인했을 때 이전 사람의 값이 그대로 보인다(피드 위치·최근 검색어).
    /// `lastSeenVersion`은 기기 단위 기록(What's New 표시 이력)이라 남긴다.
    private func clearAccountLocalState() {
        for key in ["feedCursor", "recentSearches", Self.adPushConsentKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        adPushNight = nil
    }

    /// 디깅 성향을 바꾸고 피드를 처음부터 다시 받게 한다. 정렬 기준 자체가 바뀌어서
    /// 들고 있던 커서를 이어 쓸 수 없다 — 부분 교체가 아니라 새 세션이어야 한다.
    ///
    /// **낙관적으로 먼저 바꾸고 실패하면 되돌린다.** 스위치나 버튼이 손가락을 안 따라오면
    /// 유저는 앱이 멈춘 줄 안다. 성공 여부를 돌려주니 호출부가 실패 문구를 띄울 수 있다.
    @discardableResult
    func setDiggingMode(_ enabled: Bool, source: String) async -> Bool {
        let previous = diggingMode
        diggingMode = enabled
        do {
            try await api.send(.setDiggingMode(enabled))
            feedReloadToken += 1
            // 서버에 반영된 뒤에만 센다. 낙관적 갱신 시점에 쏘면 실패해 되돌아간 토글까지
            // 켠 것으로 잡혀 "끈 사람 수"가 부풀려진다.
            PostHogSDK.shared.capture("digging_mode_changed",
                                      properties: ["enabled": enabled, "source": source])
            return true
        } catch {
            diggingMode = previous
            return false
        }
    }

    /// 저장된 토큰 기준으로 /users/me를 조회해 signedIn / onboardingRequired를 분기한다.
    private func refreshAuthState() async throws {
        // authState를 세우기 전에 올린다 — 세우는 순간 피드가 다시 받는데, 그 응답에 이 하입이 있어야 한다.
        await flushGuestHype()
        let profile = try await api.send(.myProfile, as: API.UserProfile.self)
        authState = profile.isOnboardingComplete ? .signedIn : .onboardingRequired
        // 옛 서버는 이 필드를 안 내려준다. 그때는 지금 동작(켜짐)을 유지한다.
        diggingMode = profile.diggingMode ?? true
        applyConsent(from: profile)

        // 실행마다 토큰을 다시 올린다. 서버의 app_build/time_zone은 이 등록 요청의 부산물이라,
        // 여기서 안 올리면 하입이나 아티스트 요청을 하기 전까지 옛날 빌드·옛날 타임존으로 남고
        // 발송 필터에 조용히 걸려 최신 버전 유저가 푸시를 못 받는다.
        // authState를 세운 뒤에 불러야 registerDeviceToken의 signedIn 가드를 통과한다.
        if authState == .signedIn { requestPushAuthorization(source: "launch", promptIfUndecided: false) }
    }
}

extension AppSession {
    /// 게스트 하입을 서버에 올린다. 이미 하입된 곡(`HYPE_ALREADY_REGISTERED`)도 성공으로 보고 지운다.
    /// 그 밖의 실패는 남겨 두고 다음 실행(`refreshAuthState`)에서 다시 시도한다.
    private func flushGuestHype() async {
        guard let trackId = UserDefaults.standard.object(forKey: Self.guestHypeKey) as? Int else { return }
        do {
            try await api.send(.hype(trackId: trackId))
        } catch APIError.server(let code, _, _) where code == "HYPE_ALREADY_REGISTERED" {
            // 목표 상태와 같다 — 지운다.
        } catch {
            return
        }
        UserDefaults.standard.removeObject(forKey: Self.guestHypeKey)
        hypeState[trackId] = true
    }
}

/// 알림 탭으로 피드 앞에 붙일 것. `type`은 페이로드 그대로(`curation`·`new_release`·`weekly_pick`).
struct PushOpen: Equatable {
    let type: String
    let trackIds: [Int]
}

enum AuthState {
    case unknown
    case signedOut
    case guest
    case onboardingRequired
    case signedIn
}
