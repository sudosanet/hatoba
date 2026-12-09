import Foundation
import PackagePlugin

/// シムを `npm run build` で `shim.js` にする。サンドボックスはネットワークを使えないので npm install はビルドの外で行う。
@main struct ShimBundler: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let project = target.directoryURL.appending(path: "shim")
        guard isExecutableFile(project.appending(path: "node_modules/.bin/esbuild")) else {
            throw Failure(description: "\(project.path(percentEncoded: false)) で npm install を実行してください")
        }
        // Xcode からだと PATH に Homebrew などが入らないので定番の場所も探す
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin"]
        guard let bin = path.first(where: { isExecutableFile(URL(filePath: $0).appending(path: "npm")) }) else {
            throw Failure(description: "npm が見つかりません。Node.js を入れてください")
        }
        let src = project.appending(path: "src")
        let inputs = (FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "ts" }
            + ["package.json", "package-lock.json", "tsconfig.json"].map { project.appending(path: $0) }
        let out = context.pluginWorkDirectoryURL.appending(path: "shim")
        return [.buildCommand(
            displayName: "npm run build (shim.js)",
            executable: URL(filePath: bin).appending(path: "npm"),
            arguments: ["--prefix", project.path(percentEncoded: false), "run", "build"],
            environment: ["PATH": bin + ":/usr/bin:/bin", "SHIM_OUT": out.path(percentEncoded: false),
                          "HOME": context.pluginWorkDirectoryURL.path(percentEncoded: false)],
            inputFiles: inputs,
            outputFiles: [out.appending(path: "shim.js")])]
    }
}

/// npm も esbuild もリンクなので辿る。
private func isExecutableFile(_ url: URL) -> Bool {
    let v = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey])
    return v?.isRegularFile == true && v?.isExecutable == true
}

struct Failure: Error, CustomStringConvertible {
    let description: String
}
