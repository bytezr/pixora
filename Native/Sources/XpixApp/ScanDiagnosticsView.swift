import SwiftUI
import PhotoLibrary

struct ScanDiagnosticsView: View {
    let report: ScanReport
    let canRetry: Bool
    let retry: () -> Void
    let rescan: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("扫描失败详情").font(.headline)
            Text("\(report.failed) 项未能读取，已有照片标记已保留。")
                .foregroundStyle(.secondary)
            if report.failed > report.issues.count {
                Text("显示前 \(report.issues.count) 项。其余失败项请通过重新扫描检查。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Table(report.issues) {
                TableColumn("文件或目录") { issue in
                    Text(issue.path).lineLimit(1).truncationMode(.middle).help(issue.path).textSelection(.enabled)
                }
                TableColumn("原因") { issue in
                    Text(issue.reason).lineLimit(2).help(issue.reason).textSelection(.enabled)
                }
            }
            HStack(spacing:8) {
                Button("重试失败文件") { dismiss(); retry() }
                    .disabled(!canRetry || !report.issues.contains(where:{ $0.kind == .file }))
                Button("重新扫描") { dismiss(); rescan() }.disabled(!canRetry)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(minWidth:640,minHeight:400)
    }
}
