import Testing
@testable import LibraryCore

/// So o dominio do Humble (e subdominios) fornece a sessao.
@Test func sessionCookieDomainIsExact() {
    #expect(SessionStore.isHumbleDomain("humblebundle.com"))
    #expect(SessionStore.isHumbleDomain(".humblebundle.com"))
    #expect(SessionStore.isHumbleDomain("www.humblebundle.com"))
    #expect(!SessionStore.isHumbleDomain("evilhumblebundle.com"))
    #expect(!SessionStore.isHumbleDomain("humblebundle.com.evil.io"))
}
