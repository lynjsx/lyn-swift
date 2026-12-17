# Mail

A mail is built step by step, and its HTML can be a component:

```swift
// ui/mails/welcome.lyns
func WelcomeMail(name: String, url: String) -> LynNode {
    return (
        <div>
            <h1>Welcome, {name}</h1>
            <p><a href={url}>Confirm your address</a></p>
        </div>
    )
}

func sendWelcome(email: String, name: String) throws {
    let mail = try MailMessage()
        .to(email, name: name)
        .subject("Welcome to the shop")
        .component("WelcomeMail", props: ["name": .string(name), "url": "https://shop.example.com/confirm"])
    try Mailer.send(mail)
}
```

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    try Mailer.defaultFrom("shop@example.com", name: "The Shop")
    if let key = Env.get("RESEND_KEY") { Mailer.useResend(apiKey: key) }
}
```

| Step | |
| --- | --- |
| `.from(email, name:)`, `.to(…)`, `.cc(…)`, `.bcc(…)` | Addresses. `to`, `cc` and `bcc` can be repeated. `from` is the default one if you leave it out |
| `.subject(text)` | |
| `.component(name, props:)`, `.html(text)` | The HTML. The plain text is the HTML without its tags, unless you set it |
| `.text(text)` | The plain text |
| `.attach(MailAttachment(filename:, mimeType:, data:))` | |
| `.header(name, value)` | Another header |
| `message.replyTo = try MailAddress("help@example.com")` | On a `var`: there is no step for it |

Write the URLs in a mail in full. A mail has no state and no handlers: use a [static component](components.md#static-and-interactive). Styles go in
`style={…}`, as most mail programs ignore style sheets.

A line break in an address, a name, a subject or a header is an error (`Email subject cannot contain CR, LF, or NUL`), so a visitor's text can't add
headers.

## Where mail goes

Without a choice, mail is written to `lyn-swift-mail/mail.log` in the system's folder for temporary files while developing, and is an error in production:
`Mailer transport is not configured in production`. Choose in the bootstrap file:

| | |
| --- | --- |
| `Mailer.useResend(apiKey:)`, `Mailer.usePostmark(apiKey:)` | Over HTTPS |
| `Mailer.useMailgun(apiKey:, domain:)` | Don't use it in 0.1.0: the text isn't encoded, so a `&` in a subject or a body breaks the mail |
| `Mailer.useSmtp(host: "127.0.0.1", port: 25, encryption: .none)` | A mail server on this machine or in your network |
| `Mailer.useLog(path: "storage/mail.log")` | A file, for development. `summaryOnly: true` writes one line for each mail |

The HTTP services get the sender, the `to` addresses, the subject and both texts. **`cc`, `bcc`, `replyTo`, headers and attachments aren't sent to them**
in 0.1.0, without an error. SMTP sends all of them.

SMTP has no encryption yet. With the default, `encryption: .tls`, sending fails with `SMTP TLS requires verified TLS relay; use HttpApiMailTransport …`.
`host` is an IP address or `localhost`, and a user name and password are only sent to this machine. The answers of the mail server aren't checked,
so a refused mail gives no error. Text and HTML go as two parts of one mail (`multipart/mixed`), so some programs show both. Run a relay such as Postfix beside the app, and look at its log.

For another service, write a transport: a type with `send(_ message: MailMessage, defaultFrom: MailAddress?) throws`, as `MailTransportProtocol` asks.
`message.buildMime(defaultFrom:)` gives the mail as text. `Mailer` can't be given one, so call it yourself.

## In the background

`Mailer.send` waits for the service. `Mailer.queue(mail)` makes a [job](queue-and-schedule.md) of it, in the queue `mail`:

```swift
try Mailer.queue(MailMessage().to("ann@example.com").subject("Hello").text("Hi Ann"))
try Queue.work(queue: "mail")
```

In 0.1.0 only the process that called `Mailer.queue` knows how to send it. `queue:work` in another process fails the job with
`No handler registered for job '_lyn_mail_send'`, and `cc`, `bcc`, names and attachments are lost. A job of your own works everywhere:

```swift
// app/Jobs.swift
import LynSwift

/// Call it in bootstrap()
func registerJobs() {
    Queue.register("welcome") { payload, _ in
        try sendWelcome(email: payload["email"]?.stringValue ?? "", name: payload["name"]?.stringValue ?? "")
    }
}
```

Then `try Queue.dispatch("welcome", payload: ["email": "ann@example.com", "name": "Ann"], queue: "mail")`.

## In tests

`Mailer.fake()` keeps mails instead of sending them, and `Mailer.sentMessages()` lists them.

```swift
Mailer.fake()
try sendWelcome(email: "ann@example.com", name: "Ann")
let mail = Mailer.sentMessages()[0]
print(mail.to[0].email, mail.subject, mail.textBody ?? "")
```
