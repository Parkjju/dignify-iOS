import Foundation
import UIKit
import Testing
@testable import dignify

/// 픽 1.4.0의 순수 규칙 — 커버 크롭, 한 줄 소개 제한, 카드 정보줄·숨김.
struct PickBoardTests {

    @Test func coverIsCenterSquareCappedAt1080() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 2000), format: format).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
        }
        let data = try #require(CoverImage.squareJPEG(wide, side: 1080))
        let out = try #require(UIImage(data: data))
        #expect(out.size.width * out.scale == 1080)
        #expect(out.size.height * out.scale == 1080)
    }

    @Test func descriptionKeepsThreeNewlinesAnd100Chars() {
        #expect(PickDescription.limited("a\nb\nc\nd\ne") == "a\nb\nc\nde")
        #expect(PickDescription.limited(String(repeating: "가", count: 120)).count == 100)
        #expect(PickDescription.limited("짧은 소개") == "짧은 소개")
    }

    private func card(kind: API.PickCard.Kind, id: Int, nickname: String?, genres: [String]) -> API.PickCard {
        API.PickCard(kind: kind, pickId: id, title: "t", nickname: nickname, isMine: false,
                     publishedAt: .now, trackCount: 7, genres: genres, coverUrl: "", description: nil,
                     fireCount: 0, myFire: false, reason: nil, round: nil)
    }

    @Test func infoLineUsesDignifyForOfficialPicks() {
        let editor = card(kind: .editor, id: 1, nickname: nil, genres: ["록", "인디"])
        #expect(PickBoard.infoLine(editor).hasPrefix("Dignify · 록, 인디 · "))
        let user = card(kind: .user, id: 1, nickname: "kj", genres: [])
        #expect(PickBoard.infoLine(user).hasPrefix("@kj · "))
    }

    @Test func moderationOnlyHidesUserPicks() {
        // 에디터 1번과 유저 1번은 id가 같아도 다른 픽이다 — 유저 픽 신고가 에디터 픽을 가리면 안 된다.
        let cards = [card(kind: .editor, id: 1, nickname: nil, genres: []),
                     card(kind: .user, id: 1, nickname: "kj", genres: []),
                     card(kind: .user, id: 2, nickname: "blocked", genres: [])]
        let shown = PickBoard.visible(cards, blocked: LocalModeration.adding("blocked", to: ""),
                                      hidden: LocalModeration.adding("1", to: ""), deleted: [])
        #expect(shown.map(\.kind) == [.editor])
    }

    /// 순서를 바꾸면: 안 고른 커버는 새 첫 곡을 따르고, 직접 고른 커버는 그 곡에 남는다. 고른 곡이 빠지면 첫 곡.
    @Test func coverFollowsFirstTrackUnlessChosen() {
        let a = PickTrack(trackId: 1, trackName: "a", artistName: "", artworkUrl: "A")
        let b = PickTrack(trackId: 2, trackName: "b", artistName: "", artworkUrl: "B")
        let auto = ComposeCover.album(trackId: nil), chosen = ComposeCover.album(trackId: 1)
        #expect(auto.url(in: [a, b]) == "A" && auto.url(in: [b, a]) == "B")
        #expect(chosen.url(in: [b, a]) == "A" && chosen.trackId(in: [b, a]) == 1)
        #expect(chosen.url(in: [b]) == "B" && chosen.trackId(in: [b]) == nil)
        #expect(ComposeCover.existing(url: "A", tracks: [a, b]) == .album(trackId: nil))
        #expect(ComposeCover.existing(url: "B", tracks: [a, b]) == .album(trackId: 2))
        #expect(ComposeCover.existing(url: "photo", tracks: [a, b]) == .current(url: "photo"))
    }

    /// 문자·메일·카카오톡에만 링크가 같이 가고 인스타그램 등에는 이미지만 간다. 주간 추천은 링크가 없다.
    @Test func shareSendsLinkOnlyToMessengers() {
        #expect(LinkShareSource.sendsLink(.message) && LinkShareSource.sendsLink(.mail))
        #expect(LinkShareSource.sendsLink(.init("com.iwilab.KakaoTalk.Share")))
        #expect(!LinkShareSource.sendsLink(.init("com.burbn.instagram.shareextension")))
        #expect(!LinkShareSource.sendsLink(.saveToCameraRoll) && !LinkShareSource.sendsLink(nil))
        #expect(LinkShareSource.items(image: UIImage(), link: nil).count == 1)
    }

    @Test func pickLinkRoundTripsAndRejectsOthers() throws {
        let link = try #require(PickLink.url(kind: .user, id: 123))
        #expect(PickLink.card(from: link)?.pickId == 123)
        #expect(PickLink.url(kind: .weekly, id: 1) == nil)
        #expect(PickLink.card(from: URL(string: "dignify://pick/editor/7")!)?.kind == .editor)
        for bad in ["dignify://now-playing", "https://evil.com/pick/user/1", "https://dignify.web.app/pick/user/x",
                    "https://dignify.web.app/pick/weekly/1", "https://dignify.web.app/"] {
            #expect(PickLink.card(from: URL(string: bad)!) == nil)
        }
    }
}
