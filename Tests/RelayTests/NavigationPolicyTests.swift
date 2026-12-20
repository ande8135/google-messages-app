import XCTest
@testable import Relay

final class NavigationPolicyTests: XCTestCase {
    private func url(_ string: String) -> URL { URL(string: string)! }

    func testMessagesAndSignInStayInTheApp() {
        XCTAssertTrue(NavigationPolicy.isAppPage(url("https://messages.google.com/web/conversations")))
        XCTAssertTrue(NavigationPolicy.isAppPage(url("https://accounts.google.com/signin")))
    }

    func testOtherPagesAreNotAppPages() {
        XCTAssertFalse(NavigationPolicy.isAppPage(url("http://messages.google.com/web")), "plain http")
        XCTAssertFalse(NavigationPolicy.isAppPage(url("https://docs.google.com/document/d/1")))
        XCTAssertFalse(NavigationPolicy.isAppPage(url("https://evil.example/messages.google.com")))
        XCTAssertFalse(NavigationPolicy.isAppPage(url("https://messages.google.com.evil.example/")))
        XCTAssertFalse(NavigationPolicy.isAppPage(url("https://lh3.googleusercontent.com/x")))
        XCTAssertFalse(NavigationPolicy.isAppPage(nil))
    }

    func testSignInRedirectsMayUseOtherGoogleHostsButNotUserContent() {
        XCTAssertTrue(NavigationPolicy.isGoogleSignInHost(url("https://consent.google.com/ml")))
        XCTAssertTrue(NavigationPolicy.isGoogleSignInHost(url("https://google.com/")))
        XCTAssertFalse(NavigationPolicy.isGoogleSignInHost(url("https://sites.googleusercontent.com/view/x")))
        XCTAssertFalse(NavigationPolicy.isGoogleSignInHost(url("https://notgoogle.com/")))
        XCTAssertFalse(NavigationPolicy.isGoogleSignInHost(url("http://accounts.google.com/")))
    }

    func testOnlySafeSchemesAreHandedToTheSystem() {
        for ok in ["https://example.com", "http://example.com", "mailto:a@b.co", "tel:+15551234567", "sms:+15551234567"] {
            XCTAssertTrue(NavigationPolicy.isSafeExternalScheme(url(ok)), ok)
        }
        for bad in ["file:///Applications/Calculator.app", "javascript:alert(1)", "x-apple.systempreferences:", "ssh://host", "data:text/html,hi"] {
            XCTAssertFalse(NavigationPolicy.isSafeExternalScheme(url(bad)), bad)
        }
    }
}
