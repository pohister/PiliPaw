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
        case .general: ("macwindow", .blue, "通用 主题 深色 浅色 跟随系统 启动页 列数 流量 简介 展开 相关推荐 文章 恢复 播放窗口 队列 高清 节省流量 颜色模式 侧栏显示栏目名称 在菜单栏显示图标 状态栏 视频封面分辨率 窗口与外观 专栏字号 视频卡片大小")
        case .input: ("keyboard", .secondary, "滑动 手势 灵敏度 提示 自定义 发送 浏览 返回 长按 播放操作 播放器操作 用键盘控制播放 用空格和方向键控制播放 快进与快退 双击画面左右两侧快退与快进 双击快进 在画面上滚动调节音量 在画面上滚动调节播放器音量 滚轮音量")
        case .accounts: ("person.crop.circle.fill", .indigo, "多账号 切换 头像 昵称 主账号 推荐 播放 取流 云端进度 分配 哔哩哔哩账号 刷新 登录哔哩哔哩 退出登录 确认退出 编辑个人资料 账号管理")
        case .privacy: ("hand.raised.fill", .purple, "无痕模式 隐身 记录 搜索记录 保存 历史记录 账号隔离 本机 资料库 分开 独立 Spotlight 系统索引 聚焦 书签 下载 笔记 观看与搜索 无痕播放与搜索 将播放进度同步至哔哩哔哩 进度同步 云端历史的默认分类 暂停云端历史 云历史 云历史暂停 关闭历史")
        case .recommendations: ("house.fill", .pink, "桌面 Web App 搜索建议 过滤 不感兴趣 分区 屏蔽词 关键词 正则表达式 点赞率 播放量 时长 已关注 UP 主 豁免 保留上次 看到位置 相关视频 发现内容 首页推荐源 输入时显示站内搜索联想 本机隐藏的推荐 按标题查找 恢复全部隐藏项 全部恢复")
        case .posts: ("rectangle.stack.fill", .orange, "分类 默认 互动 争议 警告 带货 转发 关键词 屏蔽 过滤 正则表达式 刷新 在原阅读位置提示新动态 停留在动态页时检查更新 检查未读动态")
        case .replies: ("bubble.left.and.bubble.right.fill", .teal, "默认打开评论区 番剧 影视 视频 折叠 行数 带货 过滤 简介 提及 正则表达式 屏蔽 关键词 可见性 图片 截图 置顶 常用表情 @ 发布评论 在本机保存自己发出的评论 保存自己发出的评论到本机 发布后检查访客能否看到评论 表情名称，每行一个 保存评论 评论留档")
        case .messages: ("bell.badge.fill", .red, "消息 系统 推送 macOS 提醒 通知中心 宣传 关键词 黑名单 回复 提及 赞 粉丝 未关注 账号 免打扰 后台 未关注人 本机显示 隐藏会话列表的私信预览 隐藏收到的图片 会话打开时每 30 秒刷新 屏蔽词 · 每行一个")
        case .playback: ("play.rectangle.fill", .pink, "开始 全屏 最小化 恢复 控件 显示时长 高能 进度条 拖动预览 下一集 停止 顺序 相关推荐 队列循环 列表循环 自动连播 循环 A–B A-B AB 倍速 临时 本次 长按 自定义 速度 档位 睡眠 迷你播放器 悬浮 置顶 画中画 单集循环 播放行为 打开视频时自动播放 打开视频窗口时自动播放 播放结束后 分集处理 播放队列 定时暂停自选档 定时关闭")
        case .streams: ("hifispeaker.fill", .blue, "默认画质 默认清晰度 4K画质 HDR 8K 4K 1080P 60 720P 480P 360P 杜比视界 AVC H264 H265 H.264 H.265 AV1 番剧 Anime4K 超分辨率 音质 音轨 FLAC 无损 杜比全景声 音量 媒体键 控制中心 正在播放 优先编码 优先使用 HEVC 硬件解码 播放画质 视频清晰度 片源")
        case .network: ("network", .indigo, "优先线路 CDN 域名 自动切换 卡顿 测速 播放缓存 上限 时长 视频 直播 恢复前缓存 播放线路 自动切线 播放失败或持续缓冲时尝试同画质备用线路 清除首选线路 网络缓冲 缓冲大小")
        case .subtitles: ("captions.bubble.fill", .cyan, "人工 AI 静音 字体 字号 大小 延时 延迟 位置 底边距 不透明度 背景 总结 摘要 大纲 文稿 全文检索 外挂 字幕搜索 搜索字幕 导入 导出 SRT WebVTT ASS SSA JSON 时间戳 Markdown 截图 字幕轨道 自动启用字幕 自动字幕 自动载入可用的第二字幕 双语字幕")
        case .barrage: ("text.bubble.fill", .orange, "颜色 大小 穿屏 区域 重复 合并 隐藏 滚动 顶部 底部 逆向 高级 BAS 动画 点击 单击 菜单 鼠标 悬停 白色 权重 屏蔽 关键词 正则表达式 云端规则 发送者 UID 黑名单 显示区域 显示与速度 显示弹幕 弹幕速度与范围 弹幕不透明度 弹幕字号")
        case .live: ("dot.radiowaves.left.and.right", .red, "默认清晰度 默认画质 直播间 过滤 关键词 屏蔽 用户 UID 颜色 SC SuperChat 直播清晰度 播放显示 隐藏画面上的醒目留言 彩色弹幕统一为白色 隐藏直播大表情弹幕 隐藏聊天勋章")
        case .skipping: ("forward.end.fill", .green, "空降助手 赞助 广告 分类 跳过番剧片头与片尾 自动跳过番剧片头片尾 使用 SponsorBlock 跳过标记片段")
        case .bookmarks: ("bookmark.fill", .orange, "智能书签 规则 分组 UP 主 作者 UID 标题 时长 过滤 稍后再看 正序 倒序 默认只显示未看完的视频 默认按最早添加优先排序")
        case .downloads: ("arrow.down.circle.fill", .green, "下载目录 存储 文件夹 外置盘 空间 大小 迁移 复制 占用 下载与续播 保存弹幕 保存字幕与章节 按分集记住离线进度，看完后重置 浏览与离线缓存 下载视频时保存字幕与章节 下载视频时保存弹幕 缓存排序 离线续播")
        case .backups: ("externaldrive.fill", .gray, "备份与恢复 个人数据 历史 书签 笔记 搜索 原版 WebDAV 钥匙串 测试连接 上传 下载 手机 平板 桌面 偏好设置 导出到文件 恢复或导入旧版 JSON")
        case .about: ("info.circle.fill", .blue, "原生版 PiliPaw 版本号 安装包 关于本机版本 手动检查更新 PiliPaw 发布清单 目标版本 对比本地应用 查看发布页 更新地址 更新源")
        }
    }

    // Every anchor belongs to a visible control in the corresponding form.
    // Keep the familiar names from the previous tab layout searchable, too.
    static let sections: [Self: [(String, String)]] = [
        .general: [
            ("intro", "视频详情 默认展开视频简介 显示相关推荐 视频页显示相关推荐"),
            ("launch", "启动 恢复上次的播放队列 恢复上次的播放窗口并暂停 恢复上次播放"),
        ],
        .input: [
            ("keys", "在列表顶部下拉刷新 下滑刷新 下拉刷新 刷新指示器高度 刷新滑动距离 下拉距离 自定义快捷键 快捷键提示 快捷键设置 快捷键指引 双击 cmd command 触控板与快捷键 启用滑动返回、切换、卡片操作和播放手势 连按两下 ⌘ 第二下长按 第二下按住显示窗口快捷键 按住 ⌘ 侧栏数字键 自定义浏览快捷键 滑动返回 灵敏度 还原"),
        ],
        .accounts: [
            ("roles", "主账号 分配账号 账号分工 播放账号 推荐账号 历史账号 取流 播放取流 云端历史与进度"),
        ],
        .privacy: [
            ("isolation", "独立 资料隔离 系统索引 聚焦 按账号分开保存资料 允许 Spotlight 检索书签、离线视频和笔记 切换资料库 多账号隔离"),
        ],
        .recommendations: [
            ("scope", "相关推荐 推荐范围 豁免已关注的 UP 主 也过滤播放页的相关视频 刷新首页时保留上次推荐 显示上次看到位置提示"),
            ("filters", "首页推荐过滤 屏蔽标题关键词 屏蔽分区关键词 标题使用正则表达式 分区使用正则表达式 最短时长 最低播放量 最低点赞率 视频时长"),
        ],
        .posts: [
            ("dynamicFilters", "动态过滤 动态分类 默认动态分类 屏蔽词 精华评论 屏蔽带货动态和相关转发 显示动态警告和争议提示 显示动态互动内容 动态使用正则表达式 关键词"),
        ],
        .replies: [
            ("comments", "普通视频显示评论 番剧和影视显示评论 默认打开评论区 折叠行数"),
            ("suppress", "过滤评论 屏蔽带货评论 屏蔽复制视频简介的评论 屏蔽只包含提及的评论 关键词，每行一个 评论使用正则表达式"),
        ],
        .messages: [
            ("notices", "系统通知 推送 后台 提到我 收到的赞 免打扰 账号设置 macOS 本机消息通知 管理黑名单 哔哩哔哩账号提醒设置"),
        ],
        .playback: [
            ("speed", "长按 临时 自定义 长按倍速 默认倍速 临时倍速 记忆倍速 自定义倍速 倍速档位 播放速度 播放器调速默认仅本次有效 还原档位 播放倍速"),
            ("window", "悬浮 悬浮窗 小窗 小窗口 置顶 窗口与控制条 迷你播放器保持在最前面 最小化时暂停，恢复窗口时继续 开始播放时自动全屏 播放结束时退出全屏 播放控件延长显示至 30 秒 拖动进度条时预览画面 显示高能进度条"),
        ],
        .streams: [
            ("audio", "音量 默认音量 默认音质 优先音质 最高音质 无损 FLAC 音轨 音频 杜比全景声 声音与系统控制 响应系统媒体键并接入控制中心 正在播放 系统播放控制"),
        ],
        .network: [
            ("releasePausedVideo", "多窗口 内存 节省内存 释放后台暂停窗口的播放缓存 缓存回收 预读 解码回收"),
            ("decode", "独立解码 预解码 并行解码 点播解码 点播使用独立音视频解码队列 高倍速"),
            ("liveBuffer", "直播缓冲 直播缓存上限 直播恢复前缓存 缓冲时长"),
            ("vodBuffer", "时长 播放缓存 缓冲时长 点播缓冲 缓存上限 视频缓存上限 视频恢复前缓存 点播缓存"),
        ],
        .subtitles: [
            ("notes", "文稿 时间戳 AI总结 AI摘要 视频总结 视频摘要 AI大纲 笔记截图 全文、摘要与时间笔记 打开字幕全文时读取站点 AI 摘要与大纲 新建时间笔记时附加当前画面截图 站点总结"),
            ("caption", "延迟 位置 字号 背景 不透明度 字幕大小 字幕字号 字幕延迟 字幕位置 字幕背景 字幕同步 样式与同步 底边距 字幕延时 重置字幕延时 字体 字幕底边距 字幕透明度"),
        ],
        .barrage: [
            ("words", "本机屏蔽关键词，每行一个 弹幕屏蔽关键词 本机过滤"),
            ("interactions", "发送者 过滤与互动 合并同屏重复弹幕 隐藏滚动弹幕 隐藏顶部弹幕 隐藏底部弹幕 单击弹幕打开操作菜单 点击弹幕 鼠标悬停时定住当前弹幕 隐藏逆向弹幕 隐藏高级弹幕 隐藏 BAS 文字与图形动画 视频弹幕统一为白色 最低弹幕权重 管理账号弹幕屏蔽规则 云屏蔽 云端规则 UID 黑名单"),
        ],
        .live: [
            ("chatBlock", "屏蔽词 关键词 UID 黑名单 本机直播屏蔽，每行一个"),
        ],
        .skipping: [
            ("categories", "分类 片段类型 赞助片段 SponsorBlock 跳过类别"),
        ],
        .bookmarks: [
            ("folders", "智能分组 书签分组 智能书签 作者 时长 最短 最长 UP 主 UID 分组名称 标题包含 编辑 删除 清空 保存分组"),
        ],
        .downloads: [
            ("location", "下载目录 下载路径 缓存目录 离线目录 文件夹 迁移 外置盘 占用 地址 存储位置 已完成 切换时复制当前资料库已完成的下载 在访达中显示 恢复默认位置 选择新位置 自定义目录 下载位置"),
            ("files", "离线文件 导入缓存 导出全部缓存 重新扫描"),
        ],
        .backups: [
            ("webdav", "旧版 备份目录 WebDAV · 仅同步偏好 目标 用户名 密码 服务器地址 文件地址 存入钥匙串 读取配置 移除配置 上传备份 下载并恢复 测试连接"),
            ("personal", "个人数据 个人资料 备份笔记 笔记备份 书签备份 书签与智能分组 时间笔记与截图 本机历史 搜索记录 导出所选 从文件合并所选"),
        ],
    ]

    private struct Entry {
        let text: String
        let targets: [(id: String, terms: String)]
    }

    private static func normalized(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace && !"，、·…".contains($0) }
    }

    // Build the searchable text once. SwiftUI reads the selected page and
    // visible rows several times per keypress.
    private static let index: [Self: Entry] = Dictionary(uniqueKeysWithValues: allCases.map { page in
        let targets = (sections[page] ?? []).map { ($0.0, normalized($0.1)) }
        var labels = [page.rawValue, page.details.2]
        if page == .input { labels += BrowseKey.allCases.map { $0.spec.0 } }
        let text = labels.map(normalized) + targets.map { $0.1 }
        return (page, Entry(text: text.joined(separator: "\n"), targets: targets))
    })

    func anchor(_ query: String) -> String? {
        let terms = Self.terms(query)
        guard !terms.isEmpty, let entry = Self.index[self] else { return nil }
        let phrase = terms.joined()
        if Self.normalized(rawValue).contains(phrase) { return nil }
        if let exact = entry.targets.first(where: { $0.terms.contains(phrase) }) { return exact.id }
        var best: (id: String?, score: Int) = (nil, 0)
        for target in entry.targets {
            let points = terms.filter { target.terms.contains($0) }.reduce(0) { $0 + $1.count }
            if points > best.score { best = (target.id, points) }
        }
        return best.id
    }

    static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map { normalized(String($0)) }.filter { !$0.isEmpty }
    }
    func matches(_ query: String) -> Bool { matches(terms: Self.terms(query)) }
    func matches(terms: [String]) -> Bool {
        guard let text = Self.index[self]?.text else { return false }
        return terms.allSatisfy { text.contains($0) }
    }
}
