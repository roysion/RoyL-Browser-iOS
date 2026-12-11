import SwiftUI

/// 升级浮窗：检测到新版本时悬浮在列表底部，下载完成自动弹系统共享菜单
struct UpdatePromptCard: View {
    @ObservedObject var updates: UpdateCenter
    let release: AppRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.orange)

                VStack(alignment: .leading, spacing: 3) {
                    Text("发现新版本 v\(release.version)")
                        .font(.footnote.weight(.semibold))
                    Text("下载完成后会自动弹出安装菜单")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Button {
                    updates.dismissPrompt()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }

            switch updates.downloadState {
            case let .downloading(progress):
                HStack(spacing: 8) {
                    ProgressView(value: max(0.02, progress))
                        .progressViewStyle(.linear)
                        .tint(.orange)
                    Text("\(Int(progress * 100))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            case .ready:
                Text("已下载，正在打开安装菜单…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case let .failed(message):
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                HStack(spacing: 10) {
                    Button("重新下载") {
                        updates.resetDownload()
                        Task { await updates.downloadUpdate(release) }
                    }
                    .font(.footnote.weight(.semibold))
                    Button("稍后") { updates.dismissPrompt() }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .idle:
                HStack(spacing: 10) {
                    Button {
                        Task { await updates.downloadUpdate(release) }
                    } label: {
                        Text("立即下载安装")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.orange, in: Capsule())
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)

                    Button("稍后") { updates.dismissPrompt() }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
    }
}
