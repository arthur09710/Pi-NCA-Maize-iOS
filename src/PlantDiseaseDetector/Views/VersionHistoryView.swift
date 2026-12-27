import SwiftUI

// MARK: - 版本信息数据

struct VersionRecord: Identifiable {
    let version: String
    let date: String
    let changes: [String]
    var id: String { version }
}

enum AppVersionInfo {

    /// 当前版本字符串：CFBundleShortVersionString
    static var current: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    /// 当前构建号：CFBundleVersion
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    /// 历史版本（按时间倒序，最新在前）。新版本发布时在这里加一条。
    static let history: [VersionRecord] = [
        VersionRecord(version: "1.11.2", date: "2026-06-16", changes: [
            "拍多张照片不再 OOM：图片自动落盘 + 内存中最多保留 3 张完整图",
            "队列闪退 / 强杀重启后自动恢复未完成任务",
            "相册支持多选；队列支持调整处理顺序、单条/批量取消、全部清空",
            "推理处理方式可在设置中选择：每次询问 / 询问一次 / 不再询问 + 默认前台或后台",
            "设置新增「存储管理」：查看占用并清理",
            "推理完成后立即释放结果图内存（按需从磁盘重建）",
        ]),
        VersionRecord(version: "1.11.1", date: "2026-06-16", changes: [
            "设置项「灰斑病低占比过滤」「白斑病低占比过滤」独立开关，默认开启：占比 < 0.5% 时不显示",
            "修复关闭大斑过滤会同时失效灰/白过滤的 bug",
        ]),
        VersionRecord(version: "1.11.0", date: "2026-06-16", changes: [
            "结果页 / 历史详情新增「备注」编辑：上传时自动写入 capture.json + CSV note 列",
            "结果页 / 历史详情新增「导出」按钮：把识别图 + 原图 + capture.json + CSV 打包不加密 ZIP，通过系统分享面板保存",
            "导出与上传共用同一份目录结构，便于线下分发",
        ]),
        VersionRecord(version: "1.10.0", date: "2026-06-14", changes: [
            "新增设置项「过滤大斑病低占比/低评级」，默认开启：占比 < 1% 或评级 < 10 时不显示，避免低置信度误报污染结果页",
            "Android 端正式上线（与 iOS 流水线对齐，ncnn 推理引擎，NCA 单段 ~1.5 秒）",
            "新增统一下载页 https://example.invalid/downloads App Store 或下载 APK",
        ]),
        VersionRecord(version: "1.9", date: "2026-06-10", changes: [
            "新增「NCA 调试」页面（设置 → 调试 → NCA 调试），可独立调整大斑/灰斑/白斑三类的演化步数",
            "三类步数共用一次推理循环（捕获中间检查点），相比独立跑节省 25% 时间",
        ]),
        VersionRecord(version: "1.8", date: "2026-06-10", changes: [
            "大斑病采用更长的 NCA 演化步数（48 步）以匹配病斑延展形态，灰斑/白斑保持原 16 步",
            "新增设置页「版本历史」页面，便于查看更新记录",
        ]),
        VersionRecord(version: "1.7", date: "2026-06-10", changes: [
            "修复白斑被误判为灰斑的关键问题（YOLO 输出概率被重复 sigmoid 处理）",
            "改进 YOLO 图像预处理：保持原宽高比 letterbox 替换强制拉伸，避免细长叶片白斑被误识为灰斑",
            "YOLO 推理改走 CPU，规避硬件加速器在阈值边缘的精度抖动",
        ]),
        VersionRecord(version: "1.3", date: "2026-06-07", changes: [
            "修复 YOLO 检测框坐标系错位（之前所有强先验种子被错误地集中到画面右下角同一像素）",
            "新增白斑专用 HSV 过滤逻辑，提升白斑识别准确度",
            "App Store 隐私政策上线",
        ]),
        VersionRecord(version: "1.2", date: "2026-05-23", changes: [
            "集成 0507 严重度评级（大斑百分制 1-100，灰斑/白斑十分制 1-10）",
            "修复评级映射：纠正大斑/白斑模型对应关系（曾经标反）",
            "白斑标注色由淡蓝白改为深紫，与浅色叶片对比更清晰",
            "评级显示统一为 X/100 与 X/10 形式",
        ]),
        VersionRecord(version: "1.1", date: "2026-04-08", changes: [
            "界面修复与多机型适配",
            "推理稳定性改进",
        ]),
        VersionRecord(version: "1.0", date: "2026-03-31", changes: [
            "完整病害检测流水线上线",
            "支持玉米大斑病、灰斑病、白斑病三类检测",
            "SAM 叶片分割 + 物理结构张量 + YOLO 检测 + NCA 病斑生长",
        ]),
    ]
}

// MARK: - 版本历史页面

struct VersionHistoryView: View {
    var body: some View {
        List {
            ForEach(AppVersionInfo.history) { record in
                Section {
                    ForEach(record.changes, id: \.self) { change in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .font(.caption)
                                .padding(.top, 4)
                            Text(change)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("v\(record.version)")
                            .font(.headline.monospacedDigit())
                            .foregroundColor(.primary)
                        if record.version == AppVersionInfo.current {
                            Text("当前")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.2))
                                .foregroundColor(.green)
                                .clipShape(Capsule())
                        }
                        Spacer()
                        Text(record.date)
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    .textCase(nil)
                }
            }
        }
        .navigationTitle("版本历史")
        .navigationBarTitleDisplayMode(.inline)
    }
}
