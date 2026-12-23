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
| `.from(email, name:)`, `.to(…)`, `.cc(…)`, `.bcc(…)`, `.replyTo(…)` | Addresses. `to`, `cc` and `bcc` can be repeated. `from` is the default one if you leave it out |
| `.subject(text)` | |
| `.component(name, props:)`, `.html(text)` | The HTML. The plain text is made from it, unless you set it |
| `.text(text)` | The plain text |
| `.attach(MailAttachment(filename:, mimeType:, data:))` | |
| `.header(name, value)` | Another header. `To`, `Cc`, `Bcc`, `From`, `Reply-To` and `Subject` do what the calls above do: a `Bcc` gets the mail, and nobody sees the address |

Write the URLs in a mail in full. A mail has no state and no handlers: use a [static component](components.md#static-and-interactive). Styles go in
`style={…}`, as most mail programs ignore style sheets.

A line break in an address, a name, a subject or a header is an error (`Email subject cannot contain CR, LF, or NUL`), so a visitor's text can't add
headers.

## Where mail goes

Without a choice, mail is written to `lyn-swift-mail/mail.log` in the system's folder for temporary files while developing (on Linux, or with a `TMPDIR` of your own, to
`lyn-swift-mail-1000/mail.log`, with your user's number). At 5 MB a new file begins, and the one before is `mail.log.1`. In production it is an error:
`Mailer transport is not configured in production`. Choose in the bootstrap file:

| | |
| --- | --- |
| `Mailer.useResend(apiKey:)`, `Mailer.usePostmark(apiKey:)`, `Mailer.useMailgun(apiKey:, domain:)` | Over HTTPS |
| `Mailer.useSmtp(host: "smtp.example.com", username:, password:)` | A mail server, port 587. It must offer encryption (STARTTLS), or nothing is sent |
| `Mailer.useSmtp(host:, port: 465, username:, password:, encryption: .ssl)` | One that is encrypted from the start |
| `Mailer.useSmtp(host: "localhost", port: 25, encryption: .none)` | One on this machine. A user name and password are only sent to this machine |
| `Mailer.useLog(path: "storage/mail.log")` | A file, for development. `summaryOnly: true` writes one line for each mail |
| `Mailer.use(transport)` | Your own: a type with `send(_ message: MailMessage, defaultFrom: MailAddress?) throws`, as `MailTransportProtocol` asks. `message.buildMime(defaultFrom:)` gives the mail as text |

When a service or a mail server refuses a mail, `Mailer.send` throws its answer: `The mail server localhost refused the address ann@example.com: 550 no such user`.

The mail server's certificate must be for its host name and one this computer trusts. For a server with a CA of your own, add `caFile: "/etc/mail/ca.pem"`.

```swift
Mailer.useSmtp(host: "smtp.example.com", username: "shop", password: env("SMTP_PASSWORD"))
```

While developing, [Lyn Studio](studio.md#activity) shows the last mails under Activity, Sent Mail, wherever they went.

## In the background

`Mailer.send` waits for the service. `Mailer.queue(mail)` makes a [job](queue-and-schedule.md) of it, in the queue `mail`:

```swift
try Mailer.queue(MailMessage().to("ann@example.com").subject("Hello").text("Hi Ann"))
try Queue.work(queue: "mail")
```

Every worker knows how to send it, with all its parts. A [worker](queue-and-schedule.md#background-jobs) for that queue has to run. With its attachments the mail has to fit a job, 1 MB.

## In tests

`Mailer.fake()` keeps mails instead of sending them, and `Mailer.sentMessages()` lists them.

```swift
Mailer.fake()
try sendWelcome(email: "ann@example.com", name: "Ann")
let mail = Mailer.sentMessages()[0]
print(mail.to[0].email, mail.subject, mail.textBody ?? "")
```
