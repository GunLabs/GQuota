import Testing
import Foundation
@testable import GQuotaKit

@Test func decodesPayloadClaim() throws {
    // header.payload.signature；payload = {"chatgpt_plan_type":"plus","x":1}
    let payloadJSON = #"{"chatgpt_plan_type":"plus","x":1}"#
    let b64 = Data(payloadJSON.utf8).base64URLEncodedString()
    let jwt = "aaa.\(b64).bbb"
    let claims = try JWTDecoder.decodePayload(jwt)
    #expect(claims["chatgpt_plan_type"] as? String == "plus")
}

@Test func malformedJWTThrows() {
    #expect(throws: JWTError.malformed) { try JWTDecoder.decodePayload("not-a-jwt") }
}

@Test func invalidJSONPayloadThrowsMalformed() {
    let b64 = Data("not json".utf8).base64URLEncodedString()
    let jwt = "aaa.\(b64).bbb"
    #expect(throws: JWTError.malformed) { try JWTDecoder.decodePayload(jwt) }
}

@Test func emptyPayloadSegmentThrowsMalformed() {
    let fallbackPayload = Data(#"{"x":1}"#.utf8).base64URLEncodedString()
    let jwt = "aaa..\(fallbackPayload)"
    #expect(throws: JWTError.malformed) { try JWTDecoder.decodePayload(jwt) }
}

@Test func nonObjectJSONPayloadThrowsMalformed() {
    let b64 = Data(#"["not","an","object"]"#.utf8).base64URLEncodedString()
    let jwt = "aaa.\(b64).bbb"
    #expect(throws: JWTError.malformed) { try JWTDecoder.decodePayload(jwt) }
}

@Test func isExpiredRespectsExpClaimAndLeeway() {
    let exp: TimeInterval = 10_000
    let payloadJSON = #"{"exp":\#(Int(exp))}"#
    let b64 = Data(payloadJSON.utf8).base64URLEncodedString()
    let jwt = "aaa.\(b64).bbb"

    #expect(JWTDecoder.isExpired(jwt, now: Date(timeIntervalSince1970: exp)))
    #expect(JWTDecoder.isExpired(jwt, now: Date(timeIntervalSince1970: 5_000)) == false)
    // leeway: treat as expired only when now + leeway past exp boundary... 
    // isExpired: expDate <= now + leeway → at now=exp-100 with leeway=300 → expired
    #expect(JWTDecoder.isExpired(jwt, now: Date(timeIntervalSince1970: exp - 100), leeway: 300))
    #expect(JWTDecoder.isExpired(jwt, now: Date(timeIntervalSince1970: exp - 100), leeway: 0) == false)
}

@Test func isExpiredMalformedTokenIsNotExpired() {
    #expect(JWTDecoder.isExpired("not-a-jwt", now: Date()) == false)
}

@Test func iso8601TimestampParsesFractionalAndPlain() {
    #expect(ISO8601Timestamp.parse("2026-06-12T03:39:59.614364+00:00") != nil)
    #expect(ISO8601Timestamp.parse("2026-06-17T19:59:59Z") != nil)
    #expect(ISO8601Timestamp.parse(nil) == nil)
    #expect(ISO8601Timestamp.parse("garbage") == nil)
}
