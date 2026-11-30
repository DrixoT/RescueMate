import Foundation
import Testing
@testable import RescueMate

/// The incoming alert's address names the country only when it is known to be foreign to the viewer.
struct IncomingAddressTests {
    private let us = Locale.current.localizedString(forRegionCode: "US") ?? "United States"

    @Test func aDomesticAddressDropsTheCountry() {
        let line = "Coit Tower, 1 Telegraph Hill Blvd, San Francisco, CA, \(us)"
        #expect(IncomingAlertView.addressLine(line, city: "San Francisco", viewerRegion: .unitedStates)
            == "Coit Tower, 1 Telegraph Hill Blvd, San Francisco")
    }

    @Test func noRegionOnTheLocaleDropsTheCountry() {
        let line = "Coit Tower, 1 Telegraph Hill Blvd, San Francisco, CA, \(us)"
        #expect(IncomingAlertView.addressLine(line, city: "San Francisco", viewerRegion: nil)
            == "Coit Tower, 1 Telegraph Hill Blvd, San Francisco")
    }

    @Test func aForeignAddressKeepsTheCountry() {
        let line = "Coit Tower, 1 Telegraph Hill Blvd, San Francisco, CA, \(us)"
        #expect(IncomingAlertView.addressLine(line, city: "San Francisco", viewerRegion: .germany)
            == "Coit Tower, 1 Telegraph Hill Blvd, San Francisco, \(us)")
    }

    @Test func theViewersOwnCountryWinsOverTheLocale() {
        let line = "Coit Tower, 1 Telegraph Hill Blvd, San Francisco, CA, \(us)"
        #expect(IncomingAlertView.addressLine(line, city: "San Francisco", viewerRegion: .germany, viewerCountry: us)
            == "Coit Tower, 1 Telegraph Hill Blvd, San Francisco")
    }
}
