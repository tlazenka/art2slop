import Foundation
import Testing
@testable import SchemaCodegen

@Suite struct TrackingDictionaryTests {
    static let header = "event,parameter,type,required,values,description\n"

    @Test func emitsNewEventsAndTheirDeclaredTypesInFileOrder() throws {
        let dictionary = try TrackingDictionary(Self.header + """
        *,utc_offset,int,true,,Local offset
        paused,,,,,Playback paused
        rate_changed,,,,,"A speed change, in the player"
        rate_changed,rate,double,TRUE,,New speed
        rate_changed,source,string,true,player,Where
        rate_changed,reason,string,FALSE,too_fast|too_slow,Why
        """)
        let output = TrackingEmitter(dictionary: dictionary, path: "analytics.csv").file()
        #expect(dictionary.events.map(\.key) == ["paused", "rate_changed"])
        #expect(output.contains("public static let paused = TrackingEvent(name: .paused, parameters: [:])"))
        #expect(output.contains("/// A speed change, in the player"))
        #expect(output.contains("rate: Double,\n        reason: Reason? = nil"))
        #expect(output.contains("case tooFast = \"too_fast\""))
        #expect(output.contains("_fields[.source] = .string(\"player\")"))
        #expect(output.contains("_fields[.rate] = .double(rate)"))
    }

    @Test(arguments: [
        "open_app,,,,,Duplicate declaration",
        "absent,tag,string,false,,Undeclared event",
        "open_app,tag,boolean,true,,Unknown type",
        "open_app,tag,int,yes,,Bad required flag",
        "open_app,tag,int,true,a|b,Choices on a number",
        "open_app,tag,string,true,a||b,Empty choice",
        "open_app,tag,string,true,too_hot|too-hot,Ambiguous Swift case",
        "open_app,tag,string,false,one|one,Repeated choice",
        "open_app,tag,string,true,,Extra,column",
        "open_app,ga_reserved,int,false,,Reserved prefix",
        "open_app,invalid-name,int,true,,Invalid key",
        "open_app,utc_offset,int,true,,Shadows automatic field",
        "open_app,tag,int,true,,First\nopen_app,tag,int,false,,Duplicate key",
        "open_app,tag,int,true,,First\n*,tag,int,true,,Shadowed field",
        "open_app,tag_1,int,true,,First\nopen_app,tag1,int,true,,Colliding key",
        "open_app,tag,int,true,,First\nclose_app,,,,,\nclose_app,tag,string,true,,Type changed",
        "open_app,tag,string,true,a|b,First\nclose_app,,,,,\nclose_app,tag,string,true,a|c,Choices changed",
    ])
    func rejectsInvalidDefinitions(_ rows: String) {
        let csv = Self.header + "*,utc_offset,int,true,,Offset\nopen_app,,,,,Opened\n" + rows
        #expect(throws: SchemaError.self) { _ = try TrackingDictionary(csv) }
    }

    @Test func includesSharedFieldsInTheCollectorsLimit() throws {
        let fields = (1...24).map { "play,field_\($0),int,false,,Counter\n" }.joined()
        let csv = Self.header + "*,utc_offset,int,true,,Offset\nplay,,,,,Played\n" + fields
        #expect(try TrackingDictionary(csv).keys.count == 25)
        #expect(throws: SchemaError.self) { _ = try TrackingDictionary(csv + "play,extra,int,false,,Too many") }
    }

    @Test func changesAreDetectedAndInvalidEditsKeepTheLastGoodFile() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let definitions = GeneratedFilesTests.packageRoot.appendingPathComponent("Definitions")
        try FileManager.default.copyItem(at: definitions, to: temp.appendingPathComponent("Definitions"))
        let codegen = Codegen(root: temp)
        let csv = temp.appendingPathComponent(Codegen.trackingPath)
        let path = "\(Codegen.modelDirectory)/TrackingEvent.generated.swift"
        try codegen.write()
        #expect(try codegen.write().isEmpty)
        let original = try String(contentsOf: csv, encoding: .utf8)
        try (original + "\nnew_tip,,,,,Shown\n").write(to: csv, atomically: true, encoding: .utf8)
        #expect(try codegen.stalePaths() == [path])
        #expect(try codegen.write() == [path])
        let swift = temp.appendingPathComponent(path)
        let good = try Data(contentsOf: swift)
        try (Self.header + "bad,row\n").write(to: csv, atomically: true, encoding: .utf8)
        #expect(throws: SchemaError("Definitions/analytics.csv: line 2: Expected 6 fields, found 2.")) {
            try codegen.write()
        }
        #expect(try Data(contentsOf: swift) == good)
        try FileManager.default.removeItem(at: csv)
        #expect(throws: SchemaError.self) { try codegen.stalePaths() }
    }
}
