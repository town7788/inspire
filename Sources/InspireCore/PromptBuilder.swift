import Foundation

/// 四维 Prompt 构造器（S2.4）。
/// 产品文案红线：字体维只能输出「相似推荐」语义，禁确证字样。
public enum PromptBuilder {
    /// 字体维禁词（断言与 prompt 文案共用同一清单）。
    public static let fontForbiddenPhrases: [String] = [
        "识别",
        "确定是",
        "一定是",
        "识别出真实字体",
        "确认字体",
        "真实字体是",
        "鉴定字体",
    ]

    /// 通用收尾：JSON schema + 可复用标签原则（AI 动作范式）。
    public static let commonRules = """
        仅输出一个 JSON 对象，不要输出其他文字或解释。
        JSON 必须符合给定 schema；字段缺失时用空数组或 false，不要编造。
        标签优先选择通用、可复用、搜索价值高的词；只保留最具检索价值的少数标签。
        """

    public static let objectSchema = """
        {"objects":[{"label":"string","confidence":0.0}]}
        """

    public static let styleSchema = """
        {"style":{"labels":["string"],"mood":"string"}}
        """

    public static let holidaySchema = """
        {"holiday":{"isHoliday":true,"name":"string","evidence":["string"]}}
        """

    public static let fontSchema = """
        {"fonts":[{"name":"string","confidence":0.0,"note":"string"}]}
        """

    /// 物品维候选词表（领域）。
    public static let objectVocabulary = [
        "人物", "动物", "植物", "食物", "建筑", "风景", "交通工具", "电子产品",
        "家具", "服饰", "节日用品", "图标", "插画角色", "产品", "UI 元素",
    ]

    /// 风格维候选词表（风格 / 技法 / 材质 / 氛围）。
    public static let styleVocabulary = [
        // 风格
        "国潮", "扁平插画", "像素风", "赛博朋克", "极简", "手绘", "3D 渲染",
        "水彩", "油画", "水墨", "拟物", "孟菲斯", "蒸汽波",
        // 技法
        "描边", "渐变", "噪点", "剪纸", "版画", "厚涂", "线稿",
        // 材质
        "纸质", "木质", "金属", "玻璃", "布料", "大理石",
        // 氛围
        "喜庆", "清新", "复古", "梦幻", "科技感", "温馨", "冷峻",
    ]

    /// 节日维中文节日名示例（输出 name 时优先从中选取，可超出）。
    public static let holidayExamples = [
        "春节", "元宵节", "端午节", "七夕", "中秋节", "重阳节",
        "国庆节", "元旦", "劳动节", "儿童节", "圣诞节", "万圣节",
    ]

    /// 图中字体相似推荐候选（示例，非封闭集合）。
    public static let fontExamples = [
        "思源宋体", "思源黑体", "方正黑体", "站酷快乐体", "阿里巴巴普惠体",
    ]

    // MARK: - 四维 prompt

    public static func objectPrompt() -> String {
        """
        请分析图片中的主要物品/主体，输出 JSON。

        \(commonRules)

        Schema:
        \(objectSchema)

        候选词表（领域，可补充更准确的通用词）：
        \(objectVocabulary.joined(separator: "、"))

        每个 label 使用简短中文名词；confidence 为 0~1。
        """
    }

    public static func stylePrompt() -> String {
        """
        请分析图片的视觉风格与氛围，输出 JSON。

        \(commonRules)

        Schema:
        \(styleSchema)

        候选词表（风格/技法/材质/氛围，优先可复用标签）：
        \(styleVocabulary.joined(separator: "、"))

        labels 给出 2~5 个最有检索价值的风格标签；mood 为单个氛围词，可为空字符串。
        """
    }

    public static func holidayPrompt() -> String {
        """
        请判断图片是否与节日相关，输出 JSON。

        \(commonRules)

        Schema:
        \(holidaySchema)

        节日名示例（中文）：\(holidayExamples.joined(separator: "、"))。
        无节日时输出 isHoliday=false，name 可省略或为空字符串，evidence 为空数组。
        有节日时 name 填具体节日名，evidence 列出图中支撑该判断的元素（如灯笼、春联、月饼）。
        """
    }

    public static func fontPrompt() -> String {
        """
        请根据图片中文字的字形特征，给出**相似字体推荐**（仅供检索参考），输出 JSON。

        \(commonRules)

        Schema:
        \(fontSchema)

        相似字体候选示例：\(fontExamples.joined(separator: "、"))。
        要求：
        - 只做相似推荐，note 固定或包含「相似推荐」；
        - 图中无文字时输出空数组 fonts:[]；
        - 不要下任何确证性结论，只给可能相似的字体与置信度。
        """
    }

    /// 四维合并 prompt（一次请求要全量 JSON；字段与 AIAnalysis 对齐）。
    public static func fullPrompt() -> String {
        """
        请对图片做四维结构化打标，只输出一个 JSON 对象。

        \(commonRules)

        输出 JSON schema（字段级均可缺省，缺省用空数组/false）：
        {
          "objects": [{"label": "string", "confidence": 0.0}],
          "style": {"labels": ["string"], "mood": "string"},
          "holiday": {"isHoliday": false, "name": "string", "evidence": ["string"]},
          "fonts": [{"name": "string", "confidence": 0.0, "note": "相似推荐"}]
        }

        1) objects：主要物品/主体，候选领域词：\(objectVocabulary.joined(separator: "、"))。
        2) style：风格/技法/材质/氛围，候选：\(styleVocabulary.joined(separator: "、"))。
           优先通用可复用、搜索价值高的标签，只留少数最关键的。
        3) holiday：节日三元组。中文节日示例：\(holidayExamples.joined(separator: "、"))。
           无节日则 isHoliday=false、evidence=[]。
        4) fonts：仅输出与图中文字字形**相似的字体推荐**（供检索参考）。
           图中无文字则 fonts=[]；note 使用「相似推荐」。
        """
    }

    /// 供 MimoBackend 默认 promptBuilder 使用。
    public static func fullPrompt(forImageAt url: URL) throws -> String {
        _ = url
        return fullPrompt()
    }

    /// 红词检测：字体维文案禁词出现在 prompt 中即违规（测试断言用）。
    public static func fontForbiddenHits(in text: String) -> [String] {
        fontForbiddenPhrases.filter { text.contains($0) }
    }

    /// 对字体维 prompt 做禁词断言准备（返回违规词列表，空 = 通过）。
    public static func validateFontPrompt(_ text: String) -> [String] {
        // 「相似推荐」等正面语义不含在禁词里；仅查禁词。
        fontForbiddenHits(in: text)
    }
}
