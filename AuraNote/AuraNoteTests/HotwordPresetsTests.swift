import XCTest
@testable import AuraNote

@MainActor
final class HotwordPresetsTests: XCTestCase {
    func testLegacyPresetNamesFollowTheInterfaceWithoutChangingTerms() throws {
        let legacyJSON = #"{"id":"general_business","name":"通用办公 (General Business)","words":["书展","Kick-off"]}"#
        var group = try JSONDecoder().decode(HotwordCategory.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(group.displayName(inEnglish: true), "General Business")
        XCTAssertEqual(group.displayName(inEnglish: false), "通用办公 (General Business)")
        XCTAssertEqual(group.words, ["书展", "Kick-off"])

        group.name = "开幕组 (Friday)"
        XCTAssertEqual(group.displayName(inEnglish: true), group.name)
        group.id = "custom"
        group.name = "通用办公 (General Business)"
        XCTAssertEqual(group.displayName(inEnglish: true), group.name)
    }

    func testBundledVocabularyGroupsHaveEnglishNames() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "hotword_presets", withExtension: "json"))
        let groups = try JSONDecoder().decode([HotwordCategory].self, from: Data(contentsOf: url))
        XCTAssertEqual(groups.map { $0.displayName(inEnglish: true) }, [
            "General Business", "IT & Software", "Medical & Health", "Finance & Economy",
            "Business & Marketing", "Legal Consultation", "Chemical & Energy",
            "Telecommunications", "Education & Training"
        ])
    }

    func testEnglishLocaleAndVocabularyCounts() throws {
        XCTAssertTrue(usesEnglishInterface("en-GB"))
        XCTAssertFalse(usesEnglishInterface("zh-Hans"))
        XCTAssertEqual(usesEnglishInterface(""), usesEnglishInterface(Locale.preferredLanguages.first ?? "zh"))
        for (key, count, expected) in [
            ("vocabulary_term_one", 1, "1 term"), ("vocabulary_term_many", 0, "0 terms"),
            ("vocabulary_use_one", 1, "Use 1 group"), ("vocabulary_use_many", 2, "Use 2 groups")
        ] {
            XCTAssertEqual(String(format: try XCTUnwrap(enLocale[key]), count), expected)
        }
    }
    
    func testHotwordPresetsLoadAndGroup() {
        let manager = HotwordPresetsManager.shared
        manager.load()
        
        // 验证预设行业词库加载属性正常
        XCTAssertNotNil(manager.categories, "预设管理容器不可为空")
        
        // 如果是从Bundle中加载成功或者本地测试已构建好文件，验证检索过滤逻辑
        let categories = manager.categories
        if let first = categories.first {
            let wordsString = manager.getWords(for: [first.id])
            XCTAssertFalse(wordsString.isEmpty, "针对确切存在的ID查询对应热词组应当返回正确的非空拼合串")
        }
        
        // 验证未知或无效分类ID时不会出错并返回空
        let emptyWords = manager.getWords(for: ["invalid-test-category-id-999"])
        XCTAssertEqual(emptyWords, "", "查询不存在的分组应当平稳响应并输出空串")
    }
}
