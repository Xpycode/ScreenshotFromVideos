import Foundation

@main
enum SceneOutputFolderTests {
    static func main() async throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let parent = root.appendingPathComponent("destination", isDirectory: true)
        try files.createDirectory(at: parent, withIntermediateDirectories: false)

        let first = SceneOutputFolder.defaultLabel(forSceneNumber: 1)
        let second = SceneOutputFolder.defaultLabel(forSceneNumber: 2)
        precondition(first == "Scene 001" && second == "Scene 002")
        precondition(SceneOutputFolder.defaultLabel(forSceneNumber: 1000) == "Scene 1000")
        let original = try SceneOutputFolder.create(in: parent, label: first)
        precondition(original == parent.appendingPathComponent(first, isDirectory: true))
        let marker = original.appendingPathComponent("frame.png")
        let contents = Data("already exported".utf8)
        try contents.write(to: marker)

        let occupied = parent.appendingPathComponent("Scene 001 (2)")
        try contents.write(to: occupied)
        let repeatExport = try SceneOutputFolder.create(in: parent, label: first)
        precondition(repeatExport.lastPathComponent == "Scene 001 (3)")
        let repeatFiles = try files.contentsOfDirectory(atPath: repeatExport.path)
        let savedFrame = try Data(contentsOf: marker)
        let savedFile = try Data(contentsOf: occupied)
        precondition(repeatFiles.isEmpty && savedFrame == contents && savedFile == contents)

        // A link at an otherwise free name is occupied, even if its target is absent.
        let link = parent.appendingPathComponent(second)
        let target = root.appendingPathComponent("absent")
        try files.createSymbolicLink(at: link, withDestinationURL: target)
        let next = try SceneOutputFolder.create(in: parent, label: second)
        precondition(next.lastPathComponent == "Scene 002 (2)")
        precondition(!files.fileExists(atPath: target.path))

        for label in ["", "  ", ".", "..", "../escaped", "nested/folder", "broken\0name"] {
            do {
                _ = try SceneOutputFolder.create(in: parent, label: label)
                fatalError("Invalid scene label accepted: \(label.debugDescription)")
            } catch CocoaError.fileWriteInvalidFileName {}
        }
        precondition(!files.fileExists(atPath: root.appendingPathComponent("escaped").path))
        for invalidParent in [occupied, target] {
            do {
                _ = try SceneOutputFolder.create(in: invalidParent, label: first)
                fatalError("Folder allocated under invalid parent: \(invalidParent)")
            } catch {}
        }
        precondition(!files.fileExists(atPath: target.path))

        let workers = 12
        let allocated = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<workers {
                group.addTask { try SceneOutputFolder.create(in: parent, label: "Concurrent") }
            }
            var names = Set<String>()
            for try await folder in group {
                let values = try folder.resourceValues(forKeys: [.isDirectoryKey])
                precondition(values.isDirectory == true)
                names.insert(folder.lastPathComponent)
            }
            return names
        }
        let expected = ["Concurrent"] + (2...workers).map { "Concurrent (\($0))" }
        precondition(allocated == Set(expected))
        print("SceneOutputFolder: default labels, repeat exports, file and link collisions, invalid inputs and concurrent allocations passed")
    }
}
