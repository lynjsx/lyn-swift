import XCTest
import Foundation
@testable import LynSwift

/// (in a class on macOS, `bind` is a method of NSObject)
private func systemBind(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) { _ = bind(fd, address, length) }

final class MailTests: ServerTestCase {
    private func full() throws -> MailMessage {
        try MailMessage().from("shop@example.com", name: "The Shop").to("ann@example.com", name: "Änn").cc("cc@example.com").bcc("bcc@example.com").replyTo("help@example.com")
            .subject("Tea & milk = 1+1").html("<h1>Hi &amp; bye</h1><p>Two<br>lines</p>").header("X-Kind", "a&b").attach(MailAttachment(filename: "Grüße \"1\".pdf", mimeType: "application/pdf", data: Data("PDF".utf8)))
    }

    /// A worker is another process: it knows the job without having made one, and gets all of the mail.
    func testAQueuedMailArrivesWhole() throws {
        try Db.connect("sqlite::memory:")
        try Mailer.queue(try full())
        Queue.reset() // (as in a new process)
        let sent = Mailer.fake()
        XCTAssertEqual(try Queue.work(queue: "mail"), 1)
        let want = try full(), m = try XCTUnwrap(sent.sent.current.first)
        XCTAssertEqual([m.from, m.replyTo], [want.from, want.replyTo])
        XCTAssertEqual([m.to, m.cc, m.bcc], [want.to, want.cc, want.bcc])
        XCTAssertEqual([m.subject, m.textBody, m.htmlBody], [want.subject, want.textBody, want.htmlBody])
        XCTAssertEqual(m.customHeaders.map { $0.0 + $0.1 }, ["X-Kinda&b"])
        XCTAssertEqual(m.attachments, want.attachments)
    }

    func testTheServicesGetAllOfTheMail() throws {
        let asked = Locked<[(url: String, type: String, body: String)]>([])
        Outbound.mock { _, url, headers, body in
            asked.withLock { $0.append((url, headers["Content-Type"] ?? "", String(decoding: body ?? Data(), as: UTF8.self))) }
            return Outbound.HTTPResult(status: 200)
        }
        Mailer.useResend(apiKey: "k"); try Mailer.send(full())
        Mailer.usePostmark(apiKey: "k"); try Mailer.send(full())
        Mailer.useMailgun(apiKey: "k", domain: "d"); try Mailer.send(full())
        let file = Data("PDF".utf8).base64EncodedString()
        let resend = try LynValue.parseJSON(asked.current[0].body)
        XCTAssertEqual(resend["cc"], ["cc@example.com"])
        XCTAssertEqual(resend["bcc"], ["bcc@example.com"])
        XCTAssertEqual(resend["reply_to"], "help@example.com")
        XCTAssertEqual(resend["headers"]?["X-Kind"], "a&b")
        XCTAssertEqual(resend["attachments"]?[0]?["content"], .string(file))
        let postmark = try LynValue.parseJSON(asked.current[1].body)
        XCTAssertEqual([postmark["Cc"], postmark["Bcc"], postmark["ReplyTo"]], ["cc@example.com", "bcc@example.com", "help@example.com"])
        XCTAssertEqual(postmark["Headers"]?[0]?["Name"], "X-Kind")
        XCTAssertEqual(postmark["Attachments"]?[0]?["Content"], .string(file))
        // Mailgun's is a form: read it as a server does
        let form = Request(method: "POST", uri: "/", headers: ["Content-Type": asked.current[2].type], body: Data(asked.current[2].body.utf8))
        XCTAssertEqual(form.formFields["subject"], "Tea & milk = 1+1")
        XCTAssertEqual([form.formFields["cc"], form.formFields["bcc"], form.formFields["h:Reply-To"], form.formFields["h:X-Kind"]], ["cc@example.com", "bcc@example.com", "help@example.com", "a&b"])
        XCTAssertEqual(form.formFields["html"], "<h1>Hi &amp; bye</h1><p>Two<br>lines</p>")
        XCTAssertEqual(form.files["attachment"]?.data, Data("PDF".utf8))
        Outbound.mock { _, _, _, _ in Outbound.HTTPResult(status: 422, body: Data("no such domain".utf8)) }
        XCTAssertThrowsError(try Mailer.send(full())) { XCTAssertTrue($0.localizedDescription.contains("no such domain")) }
    }

    /// Who is named in a header gets the mail, and a Bcc stays hidden, whichever way it is sent.
    func testPeopleGivenAsAHeader() throws {
        XCTAssertEqual(try MailAddress.list("\"Jo <other@y.example>\" <me@x.example>").map(\.email), ["me@x.example"], "a name isn't an address")
        let m = try MailMessage().from("shop@example.com").to("ann@example.com").subject("Hi").text("t").header("BCC", "hidden@example.com, \"Bo \\\"B\\\", jr\" <bo@example.com>").header("cc", "Cy <cy@example.com>").header("Reply-To", "help@example.com").header("X-Kind", "a")
        let mime = try m.buildMime()
        XCTAssertFalse(mime.contains("hidden@example.com") || mime.lowercased().contains("bcc:"), mime)
        XCTAssertTrue(mime.contains("Cc: \"Cy\" <cy@example.com>\r\n") && mime.contains("Reply-To: help@example.com\r\n") && mime.contains("X-Kind: a\r\n"), mime)
        let sent = Mailer.fake()
        try Mailer.send(m)
        XCTAssertEqual(sent.sent.current[0].bcc.map { $0.formatted() }, ["hidden@example.com", "\"Bo \\\"B\\\", jr\" <bo@example.com>"]); XCTAssertEqual(sent.sent.current[0].customHeaders.map(\.0), ["X-Kind"])
        Mailer.reset()
        let asked = Locked<[String]>([])
        Outbound.mock { _, _, _, body in asked.withLock { $0.append(String(decoding: body ?? Data(), as: UTF8.self)) }; return Outbound.HTTPResult(status: 200) }
        Mailer.useResend(apiKey: "k"); try Mailer.send(m)
        let resend = try LynValue.parseJSON(asked.current[0])
        XCTAssertEqual(resend["bcc"]?.arrayValue?.count, 2); XCTAssertEqual(resend["headers"], ["X-Kind": "a"]); XCTAssertEqual(resend["reply_to"], "help@example.com")
        for bad in ["\"open <a@b.example>", "a@b.example, <c", "not an address at all", "a b <c d@e>"] { XCTAssertThrowsError(try Mailer.send(MailMessage().from("a@b.example").to("c@d.example").header("Bcc", bad)), bad) }
        XCTAssertEqual(try MailAddress.list(" , ").count, 0)
        let own = try MailMessage().to("c@d.example").header("From", "Shop <s@d.example>").header("Subject", "Of a header").addressed()
        XCTAssertEqual(own.from?.email, "s@d.example"); XCTAssertEqual(own.subject, "Of a header")
    }

    func testAMailsParts() throws {
        let mime = try full().buildMime()
        XCTAssertNotNil(mime.range(of: "Date: [A-Z][a-z]{2}, [0-9]{2} [A-Z][a-z]{2} [0-9]{4} [0-9:]{8} [+-][0-9]{4}\r\n", options: .regularExpression), mime)
        XCTAssertTrue(mime.contains("@example.com>\r\n"))
        // mixed(alternative(text, html), file)
        let kinds = mime.components(separatedBy: "\r\n").filter { $0.hasPrefix("Content-Type: ") }.map { $0.dropFirst(14).prefix { $0 != ";" } }
        XCTAssertEqual(kinds, ["multipart/mixed", "multipart/alternative", "text/plain", "text/html", "application/pdf"])
        XCTAssertTrue(mime.contains("filename=\"Gr__e _1_.pdf\"; filename*=UTF-8''Gr%C3%BC%C3%9Fe%20%221%22.pdf"), mime)
        XCTAssertFalse(mime.contains("bcc@"))
        XCTAssertEqual(try full().textBody, "Hi & bye\nTwo\nlines")
        XCTAssertFalse(try MailMessage().from("a@b.co").to("a@b.co").text("x").buildMime().contains("multipart"))
        for bad in ["a@b.co> SIZE=1", "a@b.co, c@d.co", "", "a b@c.co", "a@b.co\r\nRCPT"] { XCTAssertThrowsError(try MailAddress(bad), bad) }
    }

    /// A mail server that says these things, one for each thing it is told.
    private func server(_ answers: [String]) throws -> (port: UInt16, heard: Locked<String>) {
        let fd = socket(AF_INET, Sockets.stream, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in systemBind(fd, p, len); listen(fd, 1); return getsockname(fd, p, &len) } }
        let heard = Locked("")
        Thread.detachNewThread {
            let c = accept(fd, nil, nil)
            defer { close(c); close(fd) }
            for a in answers {
                for byte in Array((a + "\r\n").utf8) { var b = byte; send(c, &b, 1, 0) } // (a byte at a time)
                var bytes = [UInt8](repeating: 0, count: 65536), text = ""
                repeat {
                    let n = recv(c, &bytes, bytes.count, 0)
                    if n <= 0 { return }
                    text += String(decoding: bytes[0..<n], as: UTF8.self)
                } while a.hasPrefix("354") && !text.hasSuffix("\r\n.\r\n")
                heard.withLock { $0 += text }
            }
        }
        return (UInt16(bigEndian: addr.sin_port), heard)
    }

    func testSmtpListensToTheServer() throws {
        let good = ["220 hi", "250-me\r\n250-PIPELINING\r\n250 8BITMIME", "235 in", "250 ok", "250 ok", "251 ok", "250 ok", "354 go", "250 queued"]
        let (port, heard) = try server(good)
        Mailer.useSmtp(host: "localhost", port: port, username: "u", password: "p", encryption: .none)
        try Mailer.send(full())
        for line in ["EHLO example.com", "AUTH PLAIN AHUAcA==", "MAIL FROM:<shop@example.com>", "RCPT TO:<bcc@example.com>", "DATA"] { XCTAssertTrue(heard.current.contains(line + "\r\n"), line) }
        for (at, text) in [(4, "550 no such user"), (8, "554 spam"), (2, "535 wrong password"), (0, "421 busy")] {
            var answers = good
            answers[at] = text
            Mailer.useSmtp(host: "127.0.0.1", port: try server(answers).port, username: "u", password: "p", encryption: .none)
            XCTAssertThrowsError(try Mailer.send(full()), text) { XCTAssertTrue($0.localizedDescription.contains(text), $0.localizedDescription) }
        }
        Mailer.useSmtp(host: "127.0.0.1", port: try server(["220 hi"]).port, encryption: .none)
        XCTAssertThrowsError(try Mailer.send(full()), "gone in the middle")
    }
}
