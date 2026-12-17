import Foundation
import GubuCore

/// Lets tasks started on the main actor run up to their next suspension.
@MainActor
func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// A queue with its own switch, so tests never touch the user's setting.
@MainActor
func makeTestQueue(sequential: Bool) -> (TransferQueue, cleanUp: () -> Void) {
    let suite = "dev.gubu.selftest.queue-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let queue = TransferQueue(defaults: defaults)
    queue.isSequential = sequential
    return (queue, { defaults.removePersistentDomain(forName: suite) })
}

@MainActor
func runTransferQueueTests() async {
    // All at once (the default): nobody waits.
    do {
        let (queue, cleanUp) = makeTestQueue(sequential: false)
        defer { cleanUp() }
        let first = CancellationToken(), second = CancellationToken()
        var waited = false
        await queue.waitForTurn(first) { waited = true }
        await queue.waitForTurn(second) { waited = true }
        check(!waited, "all at once: a second transfer starts without waiting")
    }

    // One after another: the second waits until the first has finished.
    do {
        let (queue, cleanUp) = makeTestQueue(sequential: true)
        defer { cleanUp() }
        let first = CancellationToken(), second = CancellationToken()
        await queue.waitForTurn(first) {}
        var waited = false, started = false
        Task { await queue.waitForTurn(second) { waited = true }; started = true }
        await settle()
        check(waited && !started, "one after another: the second transfer waits")
        queue.finished(first)
        await settle()
        check(started, "one after another: the second starts when the first is done")

        // A waiting transfer that is cancelled leaves the queue at once.
        let third = CancellationToken()
        var thirdStarted = false
        Task { await queue.waitForTurn(third) {}; thirdStarted = true }
        await settle()
        check(!thirdStarted, "a third transfer waits behind the running one")
        third.cancel()
        queue.cancelled(third)
        await settle()
        check(thirdStarted, "a cancelled waiting transfer leaves the queue at once")

        // Switching to all at once lets everything waiting go.
        let fourth = CancellationToken()
        var fourthStarted = false
        Task { await queue.waitForTurn(fourth) {}; fourthStarted = true }
        await settle()
        queue.isSequential = false
        await settle()
        check(fourthStarted, "switching to all at once starts the waiting transfers")
    }

    // Quitting with nothing open: no question.
    do {
        let (queue, cleanUp) = makeTestQueue(sequential: false)
        defer { cleanUp() }
        var asked = false
        check(queue.mayQuitNow(ask: { _ in asked = true; return .stay }, terminate: {}) && !asked, "quitting with no transfer open asks nothing")
    }

    // Don't Quit: transfers go on, nothing quits later.
    do {
        let (queue, cleanUp) = makeTestQueue(sequential: false)
        defer { cleanUp() }
        let token = CancellationToken()
        queue.opened(token)
        var askedCount = 0, terminated = false
        let now = queue.mayQuitNow(ask: { askedCount = $0; return .stay }, terminate: { terminated = true })
        check(!now && askedCount == 1 && !token.isCancelled, "Don't Quit keeps the transfer running")
        queue.closed(token)
        check(!terminated, "after Don't Quit the end of the transfer does not quit")
    }

    // Quit When Done: quits once the last open transfer has closed.
    do {
        let (queue, cleanUp) = makeTestQueue(sequential: false)
        defer { cleanUp() }
        let a = CancellationToken(), b = CancellationToken()
        queue.opened(a); queue.opened(b)
        var terminated = false
        let now = queue.mayQuitNow(ask: { _ in .quitWhenDone }, terminate: { terminated = true })
        check(!now && !a.isCancelled && !queue.isQuitting, "Quit When Done lets the transfers finish")
        queue.closed(a)
        check(!terminated, "Quit When Done waits for every open transfer")
        queue.closed(b)
        check(terminated, "Quit When Done quits after the last one")
    }

    // Cancel and Quit: everything is cancelled, a waiting one too, and the
    // queue says it is quitting until the last one has cleaned up.
    do {
        let (queue, cleanUp) = makeTestQueue(sequential: true)
        defer { cleanUp() }
        let running = CancellationToken(), waiting = CancellationToken()
        queue.opened(running); queue.opened(waiting)
        await queue.waitForTurn(running) {}
        var waitingStarted = false
        Task { await queue.waitForTurn(waiting) {}; waitingStarted = true }
        await settle()
        var terminated = false
        let now = queue.mayQuitNow(ask: { _ in .cancelAndQuit }, terminate: { terminated = true })
        await settle()
        check(!now && running.isCancelled && waiting.isCancelled, "Cancel and Quit cancels running and waiting transfers")
        check(waitingStarted, "Cancel and Quit releases a waiting transfer")
        check(queue.isQuitting, "while cancelling for a quit the queue says so")
        queue.closed(running)
        check(!terminated && queue.isQuitting, "the quit waits for every clean-up")
        queue.closed(waiting)
        check(terminated && !queue.isQuitting, "the quit follows the last clean-up")
    }

    // The transfer ended while the question was open: quit right away.
    do {
        let (queue, cleanUp) = makeTestQueue(sequential: false)
        defer { cleanUp() }
        let token = CancellationToken()
        queue.opened(token)
        var terminated = false
        let now = queue.mayQuitNow(ask: { _ in queue.closed(token); return .quitWhenDone }, terminate: { terminated = true })
        check(now && queue.onAllClosed == nil && !terminated, "a transfer that ended during the question lets the app quit at once")
    }
}
