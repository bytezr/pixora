import SwiftUI

/// Every key the app answers to, in one place. Menu items show their own
/// equivalents, but the single-key ones — P, X, U, the digits, Space — work only
/// in the grid and the viewer and cannot sit in a menu without stealing typing,
/// so without this list they would be discoverable only by accident.
struct ShortcutsView: View {
    struct Shortcut: Identifiable { let keys: String; let action: String; var id: String { action } }
    static let groups: [(String,[Shortcut])] = [
        ("浏览",[
            Shortcut(keys:"方向键",action:"移动到相邻照片，文件名高亮"),
            Shortcut(keys:"⇧ + 方向键",action:"扩展或缩小连续选择"),
            Shortcut(keys:"空格 / ↩",action:"查看所选照片"),
            Shortcut(keys:"双击照片",action:"编辑这张照片（网格、胶片条与画廊大图）"),
            Shortcut(keys:"⌘F",action:"查找照片与拍摄条件"),
            Shortcut(keys:"⌘↑",action:"返回上一级"),
            Shortcut(keys:"⌥⌘← / ⌥⌘→",action:"上一页 / 下一页"),
            Shortcut(keys:"⌘+ / ⌘-",action:"放大 / 缩小缩略图"),
            Shortcut(keys:"⌥⌘I",action:"展开 / 折叠拍摄信息"),
            Shortcut(keys:"⌘R",action:"重新扫描"),
            Shortcut(keys:"⌘A",action:"全选当前页（网格获得焦点时）"),
            Shortcut(keys:"⇧⌘A",action:"全选当前搜索与筛选范围的照片"),
            Shortcut(keys:"⌘ / ⇧ 点按",action:"追加选择，保留其他页的选择"),
        ]),
        ("标记与筛选",[
            Shortcut(keys:"0–5 或 ⌘0–⌘5",action:"评分（0 为清除）"),
            Shortcut(keys:"P / X / U",action:"保留 / 拒绝 / 清除旗标"),
            Shortcut(keys:"⌥⌘1–⌥⌘5",action:"只看 N 星及以上"),
            Shortcut(keys:"⌥⌘A",action:"清除筛选"),
            Shortcut(keys:"⌘⌫",action:"移到废纸篓"),
        ]),
        ("查看器",[
            Shortcut(keys:"← / →",action:"上一张 / 下一张（对比时切换焦点）"),
            Shortcut(keys:"0–5、P / X / U",action:"标记当前照片"),
            Shortcut(keys:"滚轮 / 捏合",action:"缩放"),
            Shortcut(keys:"双击",action:"编辑这张照片"),
            Shortcut(keys:"Esc / 空格",action:"关闭"),
        ]),
        ("画廊",[
            Shortcut(keys:"滚轮 / 触控板",action:"在大图上切换上一张 / 下一张"),
            Shortcut(keys:"双击大图",action:"编辑这张照片"),
        ]),
        ("编辑与导出",[
            Shortcut(keys:"⌘E",action:"编辑所选照片"),
            Shortcut(keys:"滚轮 / 捏合",action:"缩放编辑中的照片，拖动平移"),
            Shortcut(keys:"双击照片",action:"适应窗口 / 100%"),
            Shortcut(keys:"⇧⌘E",action:"导出所选照片"),
            Shortcut(keys:"Esc",action:"返回照片浏览"),
        ]),
        ("帮助",[
            Shortcut(keys:"⌘/",action:"键盘快捷键"),
        ]),
    ]
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                ForEach(Self.groups,id:\.0) { title,shortcuts in
                    VStack(alignment:.leading,spacing:6) {
                        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:5) {
                            ForEach(shortcuts) { shortcut in
                                GridRow {
                                    Text(shortcut.keys).font(.body.monospaced())
                                        .frame(width:150,alignment:.trailing)
                                    Text(shortcut.action)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .frame(width:440,height:560)
    }
}
