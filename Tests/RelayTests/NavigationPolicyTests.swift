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

final class SMSLinkTests: XCTestCase {
    private func parse(_ string: String) -> SMSLink.Parsed? { SMSLink.parse(URL(string: string)!) }

    func testPlainNumber() {
        XCTAssertEqual(parse("sms:+15551234567"), .init(recipient: "+15551234567", body: nil))
        XCTAssertEqual(parse("sms://+15551234567"), .init(recipient: "+15551234567", body: nil))
        XCTAssertEqual(parse("sms:(555)%20123-4567"), .init(recipient: "(555) 123-4567", body: nil))
    }

    func testBodyFromQueryIsDecoded() {
        XCTAssertEqual(parse("sms:+15551234567?body=Hello%20there%21"), .init(recipient: "+15551234567", body: "Hello there!"))
        XCTAssertEqual(parse("sms:?body=Just%20text"), .init(recipient: nil, body: "Just text"))
    }

    func testSmsToBodyAfterColon() {
        XCTAssertEqual(parse("smsto:+15551234567:On%20my%20way"), .init(recipient: "+15551234567", body: "On my way"))
        XCTAssertEqual(parse("smsto:+15551234567"), .init(recipient: "+15551234567", body: nil))
    }

    func testFirstOfSeveralRecipients() {
        XCTAssertEqual(parse("sms:+15551111111,+15552222222")?.recipient, "+15551111111")
    }

    func testRejectsNonNumbersAndOtherSchemes() {
        XCTAssertNil(parse("sms:Ada%20Lovelace"), "names are not accepted from links")
        XCTAssertNil(parse("sms:%3Cscript%3E"))
        XCTAssertNil(parse("sms:"))
        XCTAssertNil(parse("tel:+15551234567"))
        XCTAssertNil(parse("https://example.com"))
    }
}

final class RecipientMatchTests: XCTestCase {
    func testPhoneNumbersMatchAcrossFormats() {
        XCTAssertTrue(RecipientMatch.matches("+12512999320", conversationName: "(251) 299-9320"))
        XCTAssertTrue(RecipientMatch.matches("251-299-9320", conversationName: "+1 251 299 9320"))
        XCTAssertFalse(RecipientMatch.matches("+12512999321", conversationName: "(251) 299-9320"))
    }

    func testNamesMatchExactlyIgnoringCase() {
        XCTAssertTrue(RecipientMatch.matches("ada lovelace", conversationName: "Ada Lovelace"))
        XCTAssertFalse(RecipientMatch.matches("Ada", conversationName: "Ada Lovelace"))
    }

    func testCountryCodesAreNotIgnored() {
        // A different national number that merely ends the same way is not the same number.
        XCTAssertFalse(RecipientMatch.matches("+44 2512999320", conversationName: "+1 251 299 9320"))
        XCTAssertFalse(RecipientMatch.matches("+44 20 7946 0958", conversationName: "020 7946 0958"))
        XCTAssertTrue(RecipientMatch.samePhoneNumber("+44 7700 900123", "7700 900123"))
        XCTAssertFalse(RecipientMatch.samePhoneNumber("555 0100", "+1 202 555 0100"))
    }

    func testOnlyAnUnmistakableConversationIsPicked() {
        let conversations = [(id: "1", name: "Chris Evans"), (id: "2", name: "Chris Evans"), (id: "3", name: "Dana Scully"), (id: "4", name: "(251) 299-9320")]
        XCTAssertEqual(RecipientMatch.match("dana scully", among: conversations), .one("3"))
        XCTAssertEqual(RecipientMatch.match("Chris Evans", among: conversations), .several)
        XCTAssertEqual(RecipientMatch.match("Chris", among: conversations), RecipientMatch.Result.none)
        XCTAssertEqual(RecipientMatch.match("+1 251 299 9320", among: conversations), .one("4"))
    }

    func testShortNumbersAndGroupsDoNotMatchByDigits() {
        XCTAssertFalse(RecipientMatch.matches("12345", conversationName: "12345 Main St"))
        XCTAssertFalse(RecipientMatch.matches("+12512999320", conversationName: "Ada, (251) 299-9320"))
    }
}
