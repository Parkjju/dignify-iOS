import SwiftUI

/// 한 줄에 안 들어가는 글자만 흐른다(Components › Marquee, 픽 상세 곡 행).
/// 1.5초 멈춤 → 끝까지 → 1.5초 멈춤 → 처음으로(같은 속도로 돌아온다), 반복. 넘치는 줄만 오른쪽 끝 12pt가 흐리다.
/// 동작 줄이기면 말줄임. `.task`라 화면에서 사라진 행(Lazy 스택 밖)은 멈춘다.
struct MarqueeText: View {
    let text: String
    /// 시작 지연(초). 여러 줄이 한꺼번에 출발하지 않게 행마다 다르게 준다.
    var delay: Double = 0
    var speed: Double = 30
    var pause: Double = 1.5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var boxWidth: CGFloat = 0
    @State private var fullWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var overflow: CGFloat { max(0, fullWidth - boxWidth) }
    private var moving: Bool { overflow > 0.5 && !reduceMotion }

    var body: some View {
        // 칸 크기는 말줄임 Text가 정한다(글꼴·색은 바깥 모디파이어를 그대로 물려받는다).
        Text(text)
            .lineLimit(1)
            .opacity(moving ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .background(alignment: .leading) {
                Text(text).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if moving {
                    Text(text).fixedSize().offset(x: offset)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    if moving {
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 12)
                    }
                }
            }
            .task(id: moving ? overflow : 0) { await run() }
    }

    private func run() async {
        offset = 0
        guard moving else { return }
        let distance = overflow
        let move = Double(distance / speed)
        do {
            try await Task.sleep(for: .seconds(delay))
            while true {
                try await Task.sleep(for: .seconds(pause))
                withAnimation(.linear(duration: move)) { offset = -distance }
                try await Task.sleep(for: .seconds(move + pause))
                withAnimation(.linear(duration: move)) { offset = 0 }
                try await Task.sleep(for: .seconds(move))
            }
        } catch {
            offset = 0   // 취소(행이 사라짐·글자 바뀜)
        }
    }
}

#if DEBUG
#Preview("Marquee") {
    VStack(alignment: .leading, spacing: 4) {
        MarqueeText(text: "Farewell to Arms! + Hymn for the Cradle (Live at the Royal Albert Hall)")
            .font(DSTypography.bodyMedium)
        MarqueeText(text: "Short title").font(DSTypography.bodyMedium)
        MarqueeText(text: "The Very Long Artist Name Featuring Someone Else", delay: 0.8)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
    }
    .frame(width: 220)
    .padding()
}
#endif
