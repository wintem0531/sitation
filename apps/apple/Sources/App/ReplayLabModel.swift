import AgentCore
import Foundation
import Observation
import SitationFoundation

@Observable
@MainActor
final class ReplayLabModel {
    var input = "在 iPhone 上验证 Sitation 的可重放执行。"
    private(set) var snapshot: FileReplaySnapshot?
    private(set) var isBusy = false
    private(set) var didLoad = false
    var errorMessage: String?
    private let service: FileReplayLab?

    init(rootURL: URL?) {
        do {
            if let rootURL {
                service = try FileReplayLab(rootURL: rootURL, deviceID: DeviceID(DeviceIdentity.current()))
            } else {
                service = nil
                errorMessage = "本地存储不可用，无法保存重放记录。"
            }
        } catch {
            service = nil
            errorMessage = "重放存储初始化失败：\(error.localizedDescription)"
        }
    }

    var isAvailable: Bool { service != nil }

    func load() async {
        guard !didLoad, !isBusy, let service else { return }
        isBusy = true
        defer { isBusy = false; didLoad = true }
        do { snapshot = try await service.load() }
        catch { errorMessage = "读取记录失败：\(error.localizedDescription)" }
    }

    func record() async {
        guard !isBusy, let service else { return }
        isBusy = true
        defer { isBusy = false }
        do { snapshot = try await service.record(text: input) }
        catch { errorMessage = error.localizedDescription }
    }

    func replay() async {
        guard !isBusy, let service, let archive = snapshot?.archive else { return }
        isBusy = true
        defer { isBusy = false }
        do { snapshot = try await service.replay(archive) }
        catch { errorMessage = error.localizedDescription }
    }

    func importArchive(from url: URL) async {
        guard !isBusy, let service else { return }
        isBusy = true
        defer { isBusy = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 262_145) ?? Data()
            snapshot = try await service.importArchive(data)
        } catch { errorMessage = "导入失败：\(error.localizedDescription)" }
    }
}
