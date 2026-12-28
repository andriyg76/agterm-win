import agtermCore
import Foundation
import Testing

/// Two remotes that reach one agterm-server: the second window is refused, as a Mac's library refuses it.
@MainActor
struct ServerCatalogBindingsTests {
    @Test func aSecondNameForAShownServerIsADuplicateOfTheFirstWindow() {
        let bindings = ServerCatalogBindings()
        let catalog = UUID()
        #expect(bindings.bind(catalog, key: "agterm-docker") == .bound)
        #expect(bindings.bind(catalog, key: "agterm-docker") == .bound)
        #expect(bindings.bind(catalog, key: "agterm-docker-ssh") == .duplicate("agterm-docker"))
        #expect(bindings.settled("agterm-docker-ssh", connecting: true) == "agterm-docker")
        #expect(bindings.bind(UUID(), key: "other") == .bound)
    }

    @Test func onceTheFirstWindowClosesTheOtherNameMayShowIt() {
        let bindings = ServerCatalogBindings()
        let catalog = UUID()
        _ = bindings.bind(catalog, key: "a")
        _ = bindings.bind(catalog, key: "b")
        bindings.release("a")
        bindings.opening("b")
        #expect(bindings.settled("b", connecting: true) == nil)
        #expect(bindings.bind(catalog, key: "b") == .bound)
        #expect(bindings.settled("b", connecting: false) == "b")
        #expect(bindings.bind(catalog, key: "a") == .duplicate("b"))
    }

    @Test func aServerThatChangedItsCatalogFreesTheOldOne() {
        let bindings = ServerCatalogBindings()
        let old = UUID(), new = UUID()
        _ = bindings.bind(old, key: "a")
        _ = bindings.bind(new, key: "a")
        #expect(bindings.bind(old, key: "b") == .bound)
    }
}
