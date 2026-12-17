# Uploads and Storage

## Receiving a file

An endpoint with a `Request` gets the files of a form by the names of their fields:

```swift
// ui/api/uploads.lyns
struct Saved: Codable {
    let path: String
    let name: String
    let size: Int
    let type: String
}

@Route("POST", "/api/upload")
@Auth
func upload(req: Request) throws -> Saved {
    guard let file = req.files["file"] else { throw RpcError("Choose a file", status: 422) }
    try file.validate(maxBytes: 5_000_000, allowedMimes: ["image/*", "application/pdf"])
    let path = file.safeStoredName(prefix: "photos")
    try Storage.disk().put(path, data: file.data)
    return Saved(path: path, name: file.name, size: file.size, type: file.sniffedMime)
}
```

```bash
curl -F file=@cat.png http://127.0.0.1:8080/api/upload
# {"path":"photos/1f2d88ca19f7a1be0e6d3c52.png","name":"cat.png","size":48211,"type":"image/png"}
```

| Member | Value |
| --- | --- |
| `file.name` | The client's file name, cleaned: no folders, no leading dots, at most 200 bytes |
| `file.size`, `file.data` | |
| `file.sniffedMime` | The type found **in the file's bytes**: PNG, JPEG, GIF, WebP, BMP, PDF, ZIP, GZIP, MP4, MP3, SVG, HTML, JSON, CSV or plain text; `application/octet-stream` for others |
| `file.clientMime` | What the browser said. Don't trust it |
| `file.safeExtension()` | An extension that fits `sniffedMime`; `bin` when there is no safe one |
| `file.safeStoredName(prefix:)` | A random name with that extension |
| `file.sha256Hex()` | A hash of the content |
| `file.validate(maxBytes:, allowedMimes:, allowedExtensions:)` | Throws a 422 such as `File type 'text/html' is not allowed.`, with the messages in `data.errors.file`. `maxBytes` is 10 MB if you leave it out |

`image/*` doesn't include SVG, which can hold scripts. A request may be up to 50 MB and is read into memory; larger ones get 413. One file per
field name is kept.

## Progress

`call()` sends a file as the form field `file` and reports progress:

```swift
// ui/pages/upload.lyns
func Upload() -> LynNode {
    let (saved, status, error, loading, send, progress) = call("/api/upload", method: "POST")
    return (
        <main>
            <input type="file" disabled={loading} onChange={(e) => send(e.target.files[0])} />
            {loading ? <progress max="100" value={progress}></progress> : nil}
            {status == "success" ? <p>Saved {saved["name"]}</p> : nil}
            <p class="error">{error}</p>
        </main>
    )
}
```

## Disks

A disk is a place for files. `Storage.disk()` is the folder `storage/` in the app's folder, unless you register another one as `local`. Register
disks in the bootstrap file:

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    Storage.register("local", disk: try LocalDisk(root: "storage/files", baseUrl: "/files"))
    Storage.register("media", disk: S3Disk(
        bucket: "media",
        region: "auto",
        accessKey: env("S3_KEY"),
        secretKey: env("S3_SECRET"),
        endpoint: "https://ACCOUNT.r2.cloudflarestorage.com"
    ))
}
```

```swift
let disk = try Storage.disk()                       // or Storage.disk("media")
try disk.put("reports/may.txt", data: Data("Hello".utf8))
let text = try disk.get("reports/may.txt")          // nil when it doesn't exist
let names = try disk.list("reports")                // ["reports/may.txt"]
print(text?.count ?? 0, names, disk.exists("reports/may.txt"), disk.size("reports/may.txt") ?? 0)
try disk.delete("reports/may.txt")
```

Paths are relative, with `/`. `..`, a backslash, or a link that leads out of the folder is refused:
`Path traversal refused in storage key '../x'`. On a local disk only the user that runs the app can read the files.

`S3Disk` works with Amazon S3, Cloudflare R2 and MinIO. Without `endpoint` it is Amazon's for the region. `pathStyle: false` puts the bucket in the
host name. Objects are stored without a content type.

## Download links

`temporaryUrl` gives a link that works for a while. On S3 it points to the bucket, for up to 7 days. On a local disk it is signed with `APP_KEY` and
starts with `baseUrl`, and **you provide the endpoint behind it**:

```swift
// ui/api/files.lyns
@Route("GET", "/files/{...path}")
func download(req: Request, path: String, expires: Int = 0, signature: String = "") throws -> Response {
    guard let disk = try Storage.disk() as? LocalDisk,
          disk.verifyTemporaryUrl(path: path, expires: Int64(expires), signature: signature)
    else { throw RpcError("This link has expired", status: 403) }
    guard let data = try disk.get(path) else { throw RpcError("No such file", status: 404) }
    return Response(headers: [("Content-Type", "application/octet-stream"), ("Content-Disposition", "attachment")], body: data)
}

@Route("GET", "/api/link")
@Auth
func link(path: String) throws -> [String: String] {
    ["url": try Storage.disk().temporaryUrl(path, ttlSeconds: 60, method: "GET")]
}
```

Check in `link` that this user may have this file. Send uploads as attachments, as here, or with a type you checked. Don't put them in `public/`: a
file there is served with the type of its extension.

`temporaryUrl` for a local disk needs `APP_KEY`, of at least 32 bytes in production. Pass `signingKey:` to `LocalDisk` to use another key.
