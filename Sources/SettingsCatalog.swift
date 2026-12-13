import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "外观与启动", input = "快捷键与触控板", accounts = "账号与资料", privacy = "隐私与历史"
    case recommendations = "首页与搜索", posts = "关注动态", replies = "评论与表情", messages = "私信与通知"
    case playback = "播放与连播", streams = "画质与声音", network = "线路与缓冲", subtitles = "字幕与笔记"
    case barrage = "视频弹幕", live = "直播", skipping = "片段跳过"
    case bookmarks = "书签与稍后再看", downloads = "离线下载", backups = "备份与恢复", about = "版本与更新"

    static let groups: [(String, [Self])] = [
        ("通用", [.general, .input, .accounts, .privacy]),
        ("浏览与互动", [.recommendations, .posts, .replies, .messages]),
        ("播放器", [.playback, .streams, .network, .subtitles, .barrage, .live, .skipping]),
        ("资料库与维护", [.bookmarks, .downloads, .backups, .about])
    ]
    var id: Self { self }
    var details: (String, Color, String) {
        switch self {
        case .general: ("macwindow", .blue, "通用 主题 颜色 深色 浅色 跟随系统 启动页 侧栏 栏目名称 卡片 大小 列数 封面 分辨率 流量 简介 展开 相关推荐 专栏 文章 字号 恢复 播放窗口 队列")
        case .input: ("keyboard", .secondary, "键盘 操作 滑动 手势 灵敏度 提示 自定义 发送 浏览 返回 快退 快进 双击 长按 画面 滚轮 音量 播放 空格 方向键")
        case .accounts: ("person.crop.circle.fill", .indigo, "多账号 登录 退出 切换 头像 编辑 个人资料 昵称 主账号 推荐 播放 取流 云端进度 分配")
        case .privacy: ("hand.raised.fill", .purple, "无痕 播放 搜索 记录 保存 同步 进度 暂停 历史记录 云端 账号隔离 本机 资料库 分开 独立 Spotlight 系统索引 聚焦 书签 下载 笔记")
        case .recommendations: ("house.fill", .pink, "推荐源 桌面 Web App 联想 搜索建议 过滤 本机隐藏 不感兴趣 标题 分区 屏蔽词 关键词 正则表达式 点赞率 播放量 时长 已关注 UP 主 豁免 保留上次 看到位置 相关视频")
        case .posts: ("rectangle.stack.fill", .orange, "动态 分类 默认 互动 争议 警告 带货 转发 关键词 屏蔽 过滤 正则表达式 未读 新动态 检查 刷新")
        case .replies: ("bubble.left.and.bubble.right.fill", .teal, "默认打开评论区 番剧 影视 视频 折叠 行数 带货 过滤 简介 提及 正则表达式 屏蔽 关键词 保存 本机 发布 可见性 图片 截图 置顶 常用表情 @")
        case .messages: ("bell.badge.fill", .red, "消息 系统 推送 macOS 提醒 私信 通知中心 宣传 预览 图片 刷新 屏蔽 关键词 黑名单 回复 提及 赞 粉丝 未关注 账号 免打扰 后台")
        case .playback: ("play.rectangle.fill", .pink, "自动播放 开始 结束 全屏 窗口 最小化 暂停 恢复 控件 显示时长 高能 进度条 拖动预览 下一集 停止 分集 顺序 相关推荐 队列 循环 A–B AB 倍速 临时 本次 长按 自定义 速度 档位 定时 睡眠 迷你播放器 悬浮 置顶 画中画")
        case .streams: ("hifispeaker.fill", .blue, "视频 默认画质 默认清晰度 HDR 8K 4K 1080P 60 720P 480P 360P 杜比视界 编码 解码 HEVC AVC H264 H265 AV1 番剧 Anime4K 超分辨率 音质 音轨 FLAC 无损 杜比全景声 音量 媒体键 控制中心 正在播放")
        case .network: ("network", .indigo, "首选 优先线路 CDN 域名 失败 自动切换 卡顿 测速 备用 播放缓存 大小 上限 时长 视频 直播 恢复前缓存")
        case .subtitles: ("captions.bubble.fill", .cyan, "启用字幕 自动 人工 AI 静音 双语 第二字幕 字体 字号 大小 延时 延迟 位置 底边距 不透明度 背景 总结 摘要 大纲 全文检索 外挂 导入 导出 SRT VTT ASS JSON 时间戳 Markdown 截图")
        case .barrage: ("text.bubble.fill", .orange, "弹幕 显示 颜色 不透明度 大小 字号 穿屏 速度 范围 区域 重复 合并 隐藏 滚动 顶部 底部 逆向 高级 BAS 动画 点击 单击 菜单 鼠标 悬停 白色 权重 屏蔽 关键词 正则表达式 云端规则 发送者 UID 黑名单")
        case .live: ("dot.radiowaves.left.and.right", .red, "默认清晰度 默认画质 直播间 弹幕 过滤 关键词 屏蔽 用户 UID 隐藏 颜色 勋章 表情 醒目留言 SC SuperChat")
        case .skipping: ("forward.end.fill", .green, "自动跳过 片头 片尾 番剧 SponsorBlock 空降助手 赞助 片段 广告 分类")
        case .bookmarks: ("bookmark.fill", .orange, "智能书签 规则 分组 UP 主 作者 UID 标题 时长 过滤 稍后再看 排序 正序 倒序 未看完")
        case .downloads: ("arrow.down.circle.fill", .green, "离线 缓存 下载目录 存储 文件夹 外置盘 空间 大小 迁移 复制 续播 进度 排序 占用 保存 弹幕 字幕 章节")
        case .backups: ("externaldrive.fill", .gray, "备份与恢复 导入 导出 个人数据 历史 书签 笔记 搜索 设置 旧版 原版 JSON 文件 WebDAV 钥匙串 测试连接 上传 下载 手机 平板 桌面")
        case .about: ("info.circle.fill", .blue, "关于 原生版 PiliPlus Native 检查更新 版本号 安装包 发布")
        }
    }

    func anchor(_ query: String) -> String? {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return Self.sections[self]?.first(where: { pair in
            terms.contains { pair.1.localizedCaseInsensitiveContains($0) }
        })?.0
    }
    static let sections: [Self: [(String, String)]] = [
        .general: [("launch","启动 恢复 窗口 队列")],
        .input: [("keys","触控板 手势 自定义 快捷键 提示")],
        .privacy: [("isolation","分开 独立 账号隔离 Spotlight 系统索引 聚焦 资料库")],
        .recommendations: [("scope","豁免 已关注 保留 看到位置 相关推荐"), ("filters","标题 关键词 正则 屏蔽 过滤 时长 播放量 点赞率 分区")],
        .replies: [("comments","折叠 行数 默认 打开 番剧 视频"), ("suppress","带货 过滤 关键词 提及 屏蔽 简介 正则")],
        .playback: [("speed","倍速 速度 档位 长按 仅本次 临时 自定义"), ("window","窗口 迷你 悬浮 置顶 自动全屏 进度条 预览 最小化 控件")],
        .streams: [("audio","音量 最高音质 声音 媒体键 控制中心 无损 FLAC 音轨 音频 杜比全景声")],
        .network: [("liveBuffer","直播"), ("vodBuffer","缓存 上限 视频 时长")],
        .subtitles: [("notes","笔记 时间戳 画面 截图 大纲 总结 摘要 全文"), ("caption","样式 延时 延迟 位置 字号 背景 不透明度")],
        .barrage: [("words","屏蔽关键词"), ("interactions","屏蔽 规则 发送者 动画 高级 悬停 白色 合并 重复 权重")],
        .bookmarks: [("folders","分组 标题 作者 时长 最短 最长 UP 主 UID")],
        .downloads: [("location","下载目录 迁移 复制 外置盘 占用 地址 切换 存储位置")],
        .backups: [("webdav","WebDAV 钥匙串 服务器 旧版 上传 连接 备份目录"),("personal","个人数据 书签 历史 笔记 搜索")]
    ]

    func matches(_ query: String) -> Bool {
        let text = rawValue + " " + details.2 + " " + (Self.sections[self]?.map { $0.1 }.joined(separator: " ") ?? "") + (self == .input ? " " + BrowseKey.allCases.map { $0.spec.0 }.joined(separator: " ") : "")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            text.localizedCaseInsensitiveContains(String(term)) ||
                text.replacingOccurrences(of: " ", with: "").localizedCaseInsensitiveContains(String(term))
        }
    }
}
