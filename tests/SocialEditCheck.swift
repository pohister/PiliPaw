#if SOCIAL_EDIT_CHECK
import Foundation

@main struct SocialEditCheck {
    static func main() throws {
        try SocialCheck.community()
        try SocialCheck.nativeMigration()
        try SocialCheck.editing()
        print("PASS 原生动态 · 二次编辑、复杂附卡、混排修订、草稿隔离及发布字段（仅本地样例）")
    }
}
#endif
