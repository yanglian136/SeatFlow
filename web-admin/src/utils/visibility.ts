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
