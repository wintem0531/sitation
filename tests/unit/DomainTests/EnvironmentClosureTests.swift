import Domain
import Foundation
import RuntimeContracts
import SitationFoundation
import Testing

/// 环境闭包解析。ADR 0001 §4.4 要求设备 B 只比对包组 digest 得到三态结论，
/// 且缺失必须成为显式结论而非静默失败。
@Suite("环境闭包三态解析")
struct EnvironmentClosureTests {
    private func group(_ id: String, _ version: String, _ seed: String) -> PackageGroupReference {
        PackageGroupReference(id: id, version: version, digest: ContentDigest(hashing: Data(seed.utf8)))
    }

    private func manifest(_ groups: [PackageGroupReference]) -> EnvironmentManifest {
        EnvironmentManifest(
            baseline: .init(rootfsDigest: ContentDigest(hashing: Data("base".utf8)), version: "1.0"),
            packageGroups: groups
        )
    }

    @Test("digest 全部一致时可直接继续")
    func allSatisfiedAllowsResume() {
        let g = group("python-base", "1.0", "p1")
        let resolution = manifest([g]).resolve(against: [g])
        #expect(resolution.canResume)
        #expect(resolution.satisfied.count == 1)
        #expect(resolution.missing.isEmpty)
    }

    @Test("缺包组产出显式 missing 结论，不静默通过")
    func missingIsExplicit() {
        let required = group("node-base", "20.0", "n20")
        let resolution = manifest([required]).resolve(against: [])
        #expect(!resolution.canResume)
        #expect(resolution.missing.map(\.id) == ["node-base"])
    }

    @Test("同 id 不同 digest 归为版本冲突，与缺失区分")
    func mismatchIsDistinct() {
        let required = group("python-base", "2.0", "p2")
        let local = group("python-base", "1.0", "p1")
        let resolution = manifest([required]).resolve(against: [local])
        #expect(!resolution.canResume)
        #expect(resolution.missing.isEmpty)
        #expect(resolution.mismatched.count == 1)
        #expect(resolution.mismatched.first?.available.version == "1.0")
    }

    @Test("解析只比对 digest，不做逐包依赖求解")
    func resolutionIsDigestOnly() {
        let many = (0 ..< 50).map { group("g-\($0)", "1.0", "seed-\($0)") }
        let resolution = manifest(many).resolve(against: many)
        #expect(resolution.canResume)
        #expect(resolution.satisfied.count == 50)
    }
}
