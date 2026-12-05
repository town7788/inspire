import Foundation

/// 本地 tagger 的 WD14 词表是英文 Danbooru 标签（`black_background`、`text_focus`…），
/// 中文设计师看不懂，也不够用。这一层把英文标签翻成中文设计词，并允许**一词多译**：
/// 一个英文标签可以扩成多个中文词（`text_focus` → 文字焦点 / 排版 / 字体设计），
/// 既解决可读性，也把标签覆盖面撑开。
///
/// 定位：纯映射，不做模型推断。未收录的标签原样返回，绝不丢数据。
public enum TagVocabulary {
    /// 英文标签 → 中文同义词（首个为展示主名）。键统一小写、下划线分隔。
    public static let table: [String: [String]] = [
        // 背景与构图
        "black_background": ["黑色背景"],
        "white_background": ["白色背景"],
        "simple_background": ["简洁背景", "纯净背景"],
        "grey_background": ["灰色背景"],
        "gradient_background": ["渐变背景"],
        "negative_space": ["留白", "负空间"],
        "no_humans": ["无人", "空景"],
        "close_up": ["特写", "局部特写"],
        "upper_body": ["半身", "人物半身"],
        "depth_of_field": ["景深", "虚化背景"],
        "bokeh": ["光斑", "焦外"],
        "blurry": ["模糊"],
        "symmetry": ["对称构图"],
        "centered": ["居中构图"],
        "rule_of_thirds": ["三分构图"],
        // 风格与质感
        "monochrome": ["单色", "黑白"],
        "greyscale": ["灰度", "黑白"],
        "dark": ["暗调", "低明度"],
        "light": ["明亮", "高调"],
        "minimalism": ["极简", "简约"],
        "flat_design": ["扁平化", "扁平设计"],
        "abstract": ["抽象"],
        "geometric": ["几何", "几何图形"],
        "pattern": ["图案", "纹理"],
        "gradient": ["渐变"],
        "high_contrast": ["高对比"],
        "low_contrast": ["低对比"],
        "saturated": ["高饱和", "浓色"],
        "pastel": ["粉彩", "低饱和"],
        "neon": ["霓虹", "荧光"],
        "vintage": ["复古", "怀旧"],
        "retro": ["复古", "怀旧风"],
        "cyberpunk": ["赛博朋克", "霓虹未来感"],
        "vaporwave": ["蒸汽波", "粉紫渐变"],
        "film_grain": ["颗粒感", "胶片感"],
        "texture": ["质感", "肌理"],
        "noise": ["噪点"],
        // 平面设计版式
        "poster": ["海报", "平面设计"],
        "typography": ["排版", "字体排印"],
        "text": ["文字"],
        "text_focus": ["文字焦点", "排版", "字体设计"],
        "chinese_text": ["中文文字"],
        "english_text": ["英文文字"],
        "logo": ["标志", "Logo"],
        "watermark": ["水印"],
        "border": ["边框", "描边"],
        "frame": ["画框", "外框"],
        "collage": ["拼贴", " collage"],
        "mockup": ["样机", "场景展示"],
        "brochure": ["画册", "宣传册"],
        "flyer": ["传单", "单页"],
        "banner": ["横幅", "Banner"],
        "packaging": ["包装", "包装设计"],
        "album_cover": ["专辑封面", "唱片封套"],
        "book_cover": ["书籍封面"],
        "business_card": ["名片"],
        "menu": ["菜单设计"],
        "ui": ["界面设计", "UI"],
        "web_design": ["网页设计"],
        "infographic": ["信息图", "数据可视化"],
        "qr_code": ["二维码"],
        "chart": ["图表"],
        // 表现手法
        "illustration": ["插画"],
        "watercolor": ["水彩"],
        "sketch": ["手绘", "素描"],
        "line_art": ["线稿", "描线"],
        "pixel_art": ["像素风"],
        "3d_render": ["3D 渲染", "立体感"],
        "clay": ["黏土质感"],
        "paper_cut": ["剪纸", "纸艺"],
        "comic": ["漫画", "漫画风"],
        "anime": ["动漫", "二次元"],
        "manga": ["日漫"],
        "chibi": ["Q 版"],
        "photography": ["摄影", "实拍"],
        "photo_illustration": ["照片拼贴"],
        // 题材
        "person": ["人物"],
        "portrait": ["人像", "肖像"],
        "male_focus": ["男性人物"],
        "female": ["女性人物"],
        "solo": ["单人"],
        "food": ["美食"],
        "animal": ["动物"],
        "flower": ["花卉"],
        "tree": ["树木"],
        "sky": ["天空"],
        "water": ["水景"],
        "building": ["建筑"],
        "vehicle": ["交通工具"],
        "car": ["汽车"],
        "product": ["产品", "产品图"],
        "interior": ["室内"],
        "landscape": ["风景"],
        "general": ["综合", "通用"],
        // 色彩
        "red": ["红色"],
        "orange": ["橙色"],
        "yellow": ["黄色"],
        "green": ["绿色"],
        "blue": ["蓝色"],
        "purple": ["紫色"],
        "pink": ["粉色"],
        "brown": ["棕色"],
        "gold": ["金色"],
        "silver": ["银色"],
    ]

    /// 英文标签 → 中文词表（未收录返回空）。
    public static func chineseTerms(for raw: String) -> [String] {
        table[normalize(raw)] ?? []
    }

    /// 展示名：有映射取首个中文词，没有则原样返回（不丢未收录标签）。
    public static func displayName(for raw: String) -> String {
        chineseTerms(for: raw).first ?? raw
    }

    /// 生成期使用：把一条英文标签展开成中文标签，未收录则保留原文。
    /// 空串与纯下划线条目直接丢弃（WD14 词表里有占位垃圾）。
    public static func spokenTags(for raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let terms = chineseTerms(for: trimmed)
        guard !terms.isEmpty else { return [trimmed] }
        return terms
    }

    /// 归一：去空白、小写、空格与连字符统一成下划线（模型词表里 `Close-Up` 与
    /// `close_up` 两种写法都存在）。
    static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")
    }
}
