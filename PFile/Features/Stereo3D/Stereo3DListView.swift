import SwiftUI

struct Stereo3DListView: View {
    let list: Stereo3DList
    let eyeShift: Double

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if list.gesture.mode == .listMenu {
                HeadGestureMenuView(menu: list.gesture, eyeShift: eyeShift) { nil }
            } else {
                StereoEyeOverlay(eyeShift: eyeShift) { width in
                    eye(width: width)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func eye(width: CGFloat) -> some View {
        let scale = width / 2
        let items = list.pageItems
        let presentation = list.gesture.presentation
        return ZStack(alignment: .topLeading) {
            ForEach(list.gesture.visibleItems) { slot in
                let cellWidth = slot.bounds.width * scale
                let cellHeight = slot.bounds.height * scale
                let highlighted = presentation?.highlightedAction == slot.action
                tileContent(slot.action, items: items, width: cellWidth, height: cellHeight)
                    .frame(width: cellWidth, height: cellHeight)
                    .background(alignment: .leading) {
                        if highlighted {
                            Rectangle()
                                .fill(.white.opacity(0.24))
                                .frame(width: cellWidth * (presentation?.dwellProgress ?? 0))
                        }
                    }
                    .background(.white.opacity(slot.action == .currentTab ? 0 : highlighted ? 0.17 : 0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        if highlighted {
                            RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.8))
                        }
                    }
                    .opacity(slot.action != .currentTab && list.gesture.disabledActions.contains(slot.action) ? 0.35 : 1)
                    .opacity(isEmpty(slot.action, items: items) ? 0 : 1)
                    .position(x: (1 + slot.bounds.midX) * scale, y: (1 - slot.bounds.midY) * scale)
            }
            guidance(items: items)
                .font(.system(size: min(12, scale * 0.095), weight: .medium))
                .multilineTextAlignment(.center)
                .frame(width: scale * 0.69)
                .position(x: scale, y: scale)

            if let name = highlightedTitle(presentation?.highlightedAction, items: items) {
                Text(name)
                    .font(.system(size: min(12, scale * 0.095), weight: .medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: width)
                    .offset(y: scale * 1.75)
            }

            if let presentation {
                Circle()
                    .fill(.white)
                    .frame(width: 7, height: 7)
                    .shadow(color: .black, radius: 2)
                    .position(
                        x: (1 + presentation.cursor.x) * scale,
                        y: (1 - presentation.cursor.y) * scale
                    )
            }
        }
        .frame(width: width, height: width)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func tileContent(
        _ action: HeadGestureMenu.Action, items: [DirectoryItem], width: CGFloat, height: CGFloat
    ) -> some View {
        switch action {
        case .item(let index) where items.indices.contains(index):
            itemTile(items[index], width: width, height: height)
        case .previousPage:
            pageTile("前のページ", icon: "chevron.left", width: width)
        case .nextPage:
            pageTile("次のページ", icon: "chevron.right", width: width)
        case .previousTab:
            pageTile(list.tabTitle(offset: -1), icon: "chevron.left", width: width)
        case .nextTab:
            pageTile(list.tabTitle(offset: 1), icon: "chevron.right", width: width)
        case .currentTab:
            Text(list.tabTitle() ?? "")
                .font(.system(size: min(11, width * 0.17), weight: .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.65)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 3)
        default: EmptyView()
        }
    }

    private func itemTile(_ item: DirectoryItem, width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 3) {
            ZStack {
                Color.white.opacity(0.08)
                if let image = list.thumbnail(for: item) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: item.isDirectory ? "folder.fill" : "film")
                        .font(.system(size: height * 0.29, weight: .medium))
                        .foregroundStyle(item.isDirectory ? Color.yellow : .secondary)
                }
            }
            .frame(width: width * 0.78, height: height * 0.58)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            Text(item.name)
                .font(.system(size: min(11, width * 0.17), weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(width: width)
        }
        .overlay(alignment: .topTrailing) {
            if list.isMarked(item) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: min(12, width * 0.2)))
                    .foregroundStyle(.black, .yellow)
                    .accessibilityLabel("再生した動画")
            }
        }
    }

    private func pageTile(_ title: String?, icon: String, width: CGFloat) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: min(16, width * 0.24), weight: .semibold))
            if let title {
                Text(title)
                    .font(.system(size: min(11, width * 0.17)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.horizontal, 3)
            }
        }
    }

    @ViewBuilder
    private func guidance(items: [DirectoryItem]) -> some View {
        VStack(spacing: 3) {
            if list.isLoading {
                Text("読み込み中")
            } else if list.loadFailed {
                Text("\(list.contentKind)を読み込めませんでした")
                Text("メニューを閉じるともう一度読み込みます")
            } else if list.tabLoadFailed {
                Text("リストのタブを読み込めませんでした")
                Text("メニューを閉じるともう一度読み込みます")
            } else if items.isEmpty {
                Text(list.tabID == .browse ? "フォルダや動画がありません" : "動画がありません")
            } else {
                if list.tabID == .browse { Text(list.contentName).lineLimit(1) }
                Text("\(list.page + 1) / \(list.pageCount)").monospacedDigit()
            }
            if list.waitsForMenuAfterBackground {
                Text("2回うなずくと操作できます")
                    .font(.system(size: 9))
            } else if !list.isLoading, !list.loadFailed, !list.tabLoadFailed, !items.isEmpty {
                Text("2回うなずくとメニュー")
                    .font(.system(size: 9))
            }
        }
    }

    private func highlightedTitle(_ action: HeadGestureMenu.Action?, items: [DirectoryItem]) -> String? {
        switch action {
        case .item(let index) where items.indices.contains(index): items[index].name
        case .previousTab: list.tabTitle(offset: -1)
        case .nextTab: list.tabTitle(offset: 1)
        default: nil
        }
    }

    private func isEmpty(_ action: HeadGestureMenu.Action, items: [DirectoryItem]) -> Bool {
        if case .item(let index) = action { return !items.indices.contains(index) }
        return false
    }
}
