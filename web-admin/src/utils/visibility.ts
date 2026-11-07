// A background tab polls for data nobody is looking at: the login page asks the public board every
// 30 seconds and the student shell asks for unread count + board every 60, and each of those board
// requests sweeps every room's today slots. Hidden tabs are pure waste, so the interval stops while
// the document is hidden and one refresh is fired the moment the tab comes back - the visible page
// is never staler than before this existed.

export function startVisibleInterval(fn: () => void, ms: number): () => void {
  let timer = 0

  const stop = (): void => {
    if (timer !== 0) {
      window.clearInterval(timer)
      timer = 0
    }
  }

  const start = (): void => {
    stop()
    timer = window.setInterval(fn, ms)
  }

  const onVisibility = (): void => {
    if (document.hidden) {
      stop()
      return
    }
    fn()
    start()
  }

  document.addEventListener('visibilitychange', onVisibility)
  start()

  return (): void => {
    stop()
    document.removeEventListener('visibilitychange', onVisibility)
  }
}

// A wall clock is the one timer that must keep running in a background tab: it asks the server for
// nothing, and the page left open as a duty board is read precisely by someone glancing at it from
// behind another window. Data polling stops when hidden; a display of real time does not. Both live
// here so `window.setInterval` never appears in a view.
//
// Running it every second forever in a tab nobody is looking at is still work - one reactive update
// per second, all day, on a duty board. So the hidden period is separate: a background tab advances
// once a minute, and the moment it is shown again it fires immediately and goes back to seconds.
// The visible page never shows a stale second; the hidden one is at most a minute coarse.
export function startWallClock(fn: () => void, ms: number, hiddenMs = 60_000): () => void {
  let timer = 0

  const runAt = (period: number): void => {
    if (timer !== 0) {
      window.clearInterval(timer)
    }
    timer = window.setInterval(fn, period)
  }

  const onVisibility = (): void => {
    fn()
    runAt(document.hidden ? hiddenMs : ms)
  }

  document.addEventListener('visibilitychange', onVisibility)
  runAt(ms)

  return (): void => {
    if (timer !== 0) {
      window.clearInterval(timer)
    }
    document.removeEventListener('visibilitychange', onVisibility)
  }
}
