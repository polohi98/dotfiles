import RexKit
import Testing

@Test func matchesTermsInOrder() {
    #expect(Fuzzy.penalty("dtf", in: "~/dotfiles") != nil)
    #expect(Fuzzy.penalty("ftd", in: "~/dotfiles") == nil)
}

@Test func everyTermMustMatch() {
    #expect(Fuzzy.penalty("pi orch", in: "pi orchestrator ~/workspace/qashier-crew") != nil)
    #expect(Fuzzy.penalty("pi zzz", in: "pi orchestrator") == nil)
}

@Test func contiguousBeatsScattered() throws {
    let contiguous = try #require(Fuzzy.penalty("dot", in: "~/dotfiles"))
    let scattered = try #require(Fuzzy.penalty("dot", in: "~/d-o-t"))
    #expect(contiguous < scattered)
}

@Test func wordStartBeatsMidWord() throws {
    let wordStart = try #require(Fuzzy.penalty("crew", in: "~/workspace/crew"))
    let midWord = try #require(Fuzzy.penalty("crew", in: "~/screwdriver"))
    #expect(wordStart < midWord)
}
