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
}
