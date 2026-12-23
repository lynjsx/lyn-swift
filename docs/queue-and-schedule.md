# Jobs and Schedules

## Background jobs

A job is work that a request starts and something else finishes. Give it a name and a handler in the bootstrap file:

```swift
// app/bootstrap.swift
import Foundation
import LynSwift

func bootstrap(_ app: LynApp) throws {
    Queue.register("export") { payload, job in
        let year = payload["year"]?.intValue ?? 2026
        for month in 1...12 {
            Thread.sleep(forTimeInterval: 0.2)                              // the work
            job.progress(month * 100 / 12, message: "Month \(month) of \(year)")
        }
        job.progress(100, message: "Done", result: ["file": .string("export-\(year).csv")])
    }
    Live.channel("job:{id}") { user, p in Queue.isOwner(jobId: p["id"] ?? "", user: user) }
}
```

```swift
let id = try Queue.dispatch("export", payload: ["year": 2025])
print(id)
```

Jobs are rows in the app's database, so they survive a restart. **Something has to work on them**: `lyns serve` doesn't. Start a worker beside it:

```bash
lyns queue:work                        # while developing
./dist/app queue:work                  # after `lyns build`
# Working on default. Stop with Ctrl+C.
```

It does one job after another and waits for more. `lyns queue:work` builds the app first, and doesn't notice later changes: start it again.

| Option | |
| --- | --- |
| `--queue high,default` | These queues. Jobs of the first one go first |
| `--stop-when-empty` | End when there is nothing to do |
| `--max-jobs 100` | End after so many |

For a small app a thread of the app itself can do it. Put this in the bootstrap file:

```swift
Thread.detachNewThread {
    while true {
        _ = try? Queue.work()
        Thread.sleep(forTimeInterval: 1)
    }
}
```

| Option of `dispatch` | Meaning |
| --- | --- |
| `payload:` | A `[String: LynValue]`, at most 1 MB |
| `queue: "mail"` | Another queue. Work on it with `queue:work --queue mail` |
| `delaySeconds: 60` | Not before that |
| `priority: 10` | Higher ones first |
| `maxAttempts: 3` | How often to try |
| `uniqueKey: "export-2025"` | While such a job waits or runs, `dispatch` gives its id instead of making another |
| `owner: "7"` | Whose job it is. The signed-in user if you leave it out |

`dispatch("export", payload: …)` without `Queue.` is a short form.

### When a job fails

An error in the handler puts the job back, to try again after 5, then 10 seconds, and so on. After `maxAttempts` tries it goes to the failed jobs:

These commands are there for `lyns` too:

```bash
./dist/app queue:status       # {"pending": 0, "delayed": 0, "reserved": 0, "failed": 1, "queues": {}}
./dist/app queue:failed       # the failed ones with their errors, as JSON
./dist/app queue:retry 4      # one again, or: queue:retry all
```

The same happens when the worker itself stops in the middle of a job, because the program crashed or the server was restarted. The next worker tries the job
again after 60 seconds, and that counts as a try. A job that stops its worker every time goes to the failed jobs with `The worker stopped while the job ran, 3 times`.

A job whose name has no handler fails with `No handler registered for job 'exprt'`. One whose payload isn't a JSON object any more fails too, without running, and keeps its text.

While the database doesn't answer, a worker tries again for 30 seconds, and ends then. A job that was done when the database went away isn't run again: the worker stores its end before it takes the next one.

A worker has a job for 60 seconds. If it is still running then, another worker may start it as well, unless it says `job.progress(…)` in between, which gives it
60 more. So write jobs that can run twice: check what is done already.

### Progress

`jobProgress(id)` is the state of a job: `status` (`pending`, `running`, `completed` or `failed`), `progress`, `message`, `result` and `error`. `error` is
what the job says itself: the text of an `RpcError` or a `ValidationError`. For any other error it is `The job failed`, in development too. The details are for you: in Studio, in `queue:failed` and in the log. It stays in the database. A page of its own shows it as it goes:

```swift
// ui/pages/exports.lyns
struct Progress: Codable {
    var status: String = "unknown"
    var percent: Int = 0
    var message: String = ""
    var file: String? = nil
}

@Auth
func startExport(year: Int) throws -> Int {
    Int(try Queue.dispatch("export", payload: ["year": .int(Int64(year))], uniqueKey: "export-\(year)"))
}

@Auth
func exportProgress(id: Int) throws -> Progress {
    guard Queue.isOwner(jobId: "\(id)", user: Auth.user()), let job = jobProgress(Int64(id)) else { throw RpcError("No such export", status: 404) }
    return Progress(
        status: job["status"]?.stringValue ?? "", percent: job["progress"]?.intValue ?? 0,
        message: job["message"]?.stringValue ?? "", file: job["result"]?["file"]?.stringValue
    )
}

@Route("/exports")
@Auth
func Exports() -> LynNode {
    return (<button onClick={() => { let id = try startExport(year: 2025); navigate("/exports/\(id)") }}>Export 2025</button>)
}

@Route("/exports/{id}")
@Auth
func Export(id: Int) throws -> LynNode {
    var job: Progress = live("job:\(id)", try exportProgress(id: id))
    return (
        <main>
            <progress max="100" value={job.percent}></progress>
            <p>{job.message}</p>
            {job.status == "completed" ? <a href={"/files/\(job.file ?? "")"}>Download</a> : nil}
            {job.status == "failed" ? <p class="error">That didn't work.</p> : nil}
        </main>
    )
}
```

Each step sends an event on the channel `job:<id>`, which the rule in the bootstrap file opens for the owner of the job. The page asks for them as
[Live Updates](live.md#how-fast) describes.

## Schedules

Tasks that run at certain times go in the bootstrap file too:

```swift
Schedule.call("remove old carts") { try db("carts").where("updated_at", "<", "2026-01-01").delete() }.dailyAt(3, 30)
Schedule.call("report") { try Queue.dispatch("report") }.cron("0 8 * * 1-5").timezone("Europe/Berlin").withoutOverlapping()
Schedule.call("sync") { print("sync") }.everyFiveMinutes().when { Env.isProduction() }
```

Something has to run them. `schedule:work` keeps going and runs what is due each minute:

```bash
lyns schedule:work                     # while developing
./dist/app schedule:work
# Running scheduled tasks every minute. Stop with Ctrl+C.
```

Or let cron, or any other timer, start this once a minute. It runs what is due and ends:

```text
* * * * * cd /srv/shop && LYN_ENV=production ./app schedule:run
```

```bash
./dist/app schedule:list
#   30 3 * * *  remove old carts
#   0 8 * * 1-5  report [no-overlap]
#   */5 * * * *  sync
./dist/app schedule:run
#   [ran] sync
```

The exit code is 1 when a task failed, or could not run since the file for its lock can't be made. The others run anyway. `schedule:work --once` is the same as `schedule:run`.

While developing, [Lyn Studio](studio.md#activity) lists the tasks under Activity, Schedules, with their last run, and **Run now** runs one at once.

| When | |
| --- | --- |
| `.everyMinute()`, `.everyFiveMinutes()`, `.hourly()`, `.daily()` | |
| `.dailyAt(3, 30)`, `.weeklyOn(1, hour: 8)`, `.weekdays()` | 3:30; Mondays at 8:00 (0 is Sunday); Monday to Friday at 9:00 |
| `.cron("*/15 * * * *")` | Minute, hour, day of the month, month, day of the week. Numbers, `a-b`, `a,b`, `*/n`, and `@hourly`, `@daily`, `@weekly`, `@monthly`, `@yearly` |
| `.timezone("Europe/Berlin")` | Times are in UTC without it |
| `.when { … }` | Only if it says yes |
| `.withoutOverlapping()` | Not while it still runs, on this machine |

A task with a wrong time never runs; the others do. The app says so when it starts (`Scheduled task 'report' never runs: Invalid cron value 'mon'`: days are numbers), `schedule:run`
reports it as failed each time, and Lyn Studio shows it. If your app shouldn't start then, end the bootstrap with `try Schedule.check()`.

Tasks run one after another in one process. Let a long one dispatch a job. `Schedule.job("nightly", jobName: "export", payload: [:], expression: "0 2 * * *")` is short for that.
