import LoomCompiler
@testable import LoomCore
@testable import LoomUI
import XCTest

final class OverMediaMarksTests: XCTestCase {
    private final class Page {
        let session: LoomLayoutSession
        var marks = LoomOverMediaMarks()

        init(_ source: String) throws {
            session = LoomLayoutSession(document: try LoomCompiler.compile(source), measurer: FixedTextMeasurer(text: CGSize(width: 40, height: 16), image: CGSize(width: 20, height: 20)))
            layout()
        }

        func layout() { _ = session.layout(in: CGSize(width: 400, height: 400)) }

        func set(_ name: String, _ value: Bool) {
            session.runtime.set(name, .bool(value))
            layout()
        }

        func element(_ id: String) throws -> Element {
            var found: Element?
            session.runtime.root.forEachDescendant { if found == nil, $0.style.id == id { found = $0 } }
            return try XCTUnwrap(found, id)
        }

        func mark(_ media: String = "photo", raises: Bool = true) throws { marks.markContent(over: try element(media)) { raises } }

        func marked(_ ids: String...) throws -> [String] {
            try ids.filter { id in
                let element = try element(id)
                return marks[ObjectIdentifier(element)]?.element === element
            }
        }
    }

    private static let photo = "Media(\"photo\").frame(width: 200, height: 120).id(\"photo\")"
    private static func box(_ id: String, x: Int, y: Int) -> String { "Rect().frame(width: 40, height: 18).offset(x: \(x), y: \(y)).id(\"\(id)\")" }

    func testContentDeclaredAfterMediaIsMarkedWhereItCoversTheMedia() throws {
        let page = try Page("""
        ZStack(alignment: .topLeading) {
            \(Self.box("behind", x: 0, y: 0))
            \(Self.photo)
            \(Self.box("pill", x: 150, y: 90))
            \(Self.box("beside", x: 201, y: 0))
            \(Self.box("hidden", x: 0, y: 0)).hidden()
            ZStack { Rect().frame(width: 10, height: 10).id("dot") }.id("badge")
        }
        """)
        try page.mark()
        XCTAssertEqual(try page.marked("behind", "photo", "pill", "beside", "hidden", "badge", "dot"), ["pill", "badge"])
    }

    func testTheMediaIsComparedWhereItsOffsetsPutIt() throws {
        let page = try Page("""
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) { \(Self.photo).offset(x: 100) }.offset(x: 60, y: 40)
            \(Self.box("left", x: 119, y: 60))
            \(Self.box("above", x: 170, y: 21))
            \(Self.box("inside", x: 121, y: 23))
            \(Self.box("right", x: 361, y: 60))
        }
        """)
        try page.mark()
        XCTAssertEqual(try page.marked("left", "above", "inside", "right"), ["inside"])
    }

    func testTheMediaIsFollowedThroughTheFramesAroundIt() throws {
        let page = try Page("""
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0, alignment: .leading) { Rect().frame(width: 200, height: 100); ZStack { \(Self.photo) } }
            \(Self.box("above", x: 0, y: 40))
            \(Self.box("inside", x: 0, y: 190))
        }
        """)
        try page.mark()
        XCTAssertEqual(try page.marked("above", "inside"), ["inside"])
    }

    func testHiddenViewsAndOtherChoicesOfAFitAreNeverMarked() throws {
        let page = try Page("ZStack(alignment: .topLeading) { \(Self.photo); \(Self.box("gone", x: 0, y: 0)).hidden() }")
        try page.element("gone").frame = CGRect(x: 0, y: 0, width: 40, height: 18)
        try page.mark()
        XCTAssertTrue(page.marks.isEmpty)
        let fit = try Page("ViewThatFits { \(Self.photo); \(Self.box("smaller", x: 0, y: 0)) }")
        try fit.element("photo").frame = CGRect(x: 0, y: 0, width: 200, height: 120)
        try fit.element("smaller").frame = CGRect(x: 0, y: 0, width: 40, height: 18)
        try fit.mark()
        XCTAssertTrue(fit.marks.isEmpty)
    }

    func testAConditionalIsMarkedByWhatItShows() throws {
        let page = try Page("""
        state shown = true
        ZStack(alignment: .topLeading) {
            \(Self.photo)
            if shown { \(Self.box("first", x: 0, y: 0)) } else { \(Self.box("second", x: 0, y: 0)) }
            for name in ["a", "b"] key name { Rect().frame(width: 10, height: 10).id(name) }
        }
        """)
        try page.mark()
        XCTAssertEqual(try page.marked("first", "a", "b"), ["first", "a", "b"])
        page.set("shown", false)
        try page.mark()
        XCTAssertEqual(try page.marked("second"), ["second"])
    }

    func testContentBeforeALaterMediaIsNotMarkedAndLosesItsMark() throws {
        let page = try Page("""
        state late = false
        ZStack(alignment: .topLeading) {
            \(Self.photo)
            \(Self.box("middle", x: 0, y: 0))
            if late { ZStack { Media("late").frame(width: 20, height: 20) }.id("holder") }
            \(Self.box("last", x: 0, y: 40))
        }
        """)
        try page.mark()
        XCTAssertEqual(try page.marked("middle", "last"), ["middle", "last"])
        XCTAssertTrue(LoomOverMediaMarks.staysOverMedia(try page.element("middle")))
        page.set("late", true)
        XCTAssertFalse(LoomOverMediaMarks.staysOverMedia(try page.element("middle")))
        XCTAssertTrue(LoomOverMediaMarks.staysOverMedia(try page.element("last")))
        try page.element("middle").touched = false
        try page.mark()
        XCTAssertEqual(try page.marked("middle", "holder", "last"), ["last"])
        XCTAssertTrue(try page.element("middle").touched)
    }

    func testATransformedAncestorKeepsItsContentButNotWhatFollowsIt() throws {
        for modifier in [".opacity(faded ? 0.5 : 1)", ".scale(faded ? 0.9 : 1)", ".pressScale(faded ? 0.95 : 1)", ".rotation(faded ? 10 : 0)"] {
            let page = try Page("""
            state faded = false
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) { \(Self.photo); \(Self.box("near", x: 0, y: 0)) }
                    \(Self.box("inside", x: 0, y: 0))
                }\(modifier)
                \(Self.box("after", x: 0, y: 0))
            }
            """)
            try page.mark()
            XCTAssertEqual(try page.marked("near", "inside", "after"), ["near", "inside", "after"], modifier)
            page.set("faded", true)
            XCTAssertEqual(try ["near", "inside", "after"].map { LoomOverMediaMarks.staysOverMedia(try page.element($0)) }, [false, false, true], modifier)
            try page.mark()
            XCTAssertEqual(try page.marked("near", "inside", "after"), ["after"], modifier)
        }
    }

    func testMarksStayInsideTheRowOfAListAndNeedAScrollThatRaisesThem() throws {
        let page = try Page("""
        ZStack(alignment: .topLeading) {
            List(spacing: 0) { for row in [1] key row { ZStack(alignment: .topLeading) { \(Self.photo); \(Self.box("one", x: 0, y: 0)); \(Self.box("two", x: 0, y: 0)) } } }
            \(Self.box("outside", x: 0, y: 0))
        }
        """)
        var asked = 0
        page.marks.markContent(over: try page.element("photo")) {
            asked += 1
            return false
        }
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(page.marks.isEmpty)
        page.marks.markContent(over: try page.element("photo")) {
            asked += 1
            return true
        }
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(try page.marked("one", "two", "outside"), ["one", "two"])
        page.marks.removeAll()
        XCTAssertTrue(page.marks.isEmpty)
    }

    func testAMarkIsSetOnceAndAskedForOnlyWhenSomethingCoversTheMedia() throws {
        let page = try Page("ZStack(alignment: .topLeading) { \(Self.photo); \(Self.box("pill", x: 0, y: 0)) }")
        let pill = try page.element("pill")
        pill.touched = false
        try page.mark()
        let mark = page.marks[ObjectIdentifier(pill)]
        XCTAssertTrue(pill.touched)
        pill.touched = false
        page.marks.markContent(over: try page.element("photo")) {
            XCTFail("a marked view is not looked up again")
            return true
        }
        XCTAssertFalse(pill.touched)
        XCTAssertTrue(page.marks[ObjectIdentifier(pill)] === mark)
        let apart = try Page("ZStack(alignment: .topLeading) { \(Self.photo); \(Self.box("pill", x: 300, y: 0)); Spacer() }")
        apart.marks.markContent(over: try apart.element("photo")) {
            XCTFail("nothing covers the media")
            return true
        }
        XCTAssertTrue(apart.marks.isEmpty)
    }

    func testMarksOfRemovedViewsAreDropped() throws {
        var crowd: Page? = try Page("ZStack(alignment: .topLeading) { \(Self.photo); for n in range(255) key n { Rect().frame(width: 5, height: 5).id(\"\\(n)\") } }")
        let page = try Page("ZStack(alignment: .topLeading) { \(Self.photo); \(Self.box("pill", x: 0, y: 0)) }")
        try crowd?.mark()
        page.marks = try XCTUnwrap(crowd?.marks)
        let gone = ObjectIdentifier(try XCTUnwrap(try crowd?.element("7")))
        crowd = nil
        XCTAssertNotNil(page.marks[gone])
        XCTAssertNil(page.marks[gone]?.element)
        try page.mark()
        XCTAssertNil(page.marks[gone])
        XCTAssertEqual(try page.marked("pill"), ["pill"])
    }
}
