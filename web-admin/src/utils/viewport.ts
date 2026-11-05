import { onBeforeUnmount, onMounted, ref } from 'vue'
import type { Ref } from 'vue'

/** 学生端桌面壳的断点，样式里的媒体查询要与此一致 */
export const WIDE_BREAKPOINT = 1000

/** 只在桌面才需要的数据（侧栏余量、表格视图）用它来避免手机上白发请求 */
export function useIsWide(): Ref<boolean> {
  const wide = ref(false)
  let mql: MediaQueryList | null = null

  const sync = () => {
    wide.value = mql?.matches ?? false
  }

  onMounted(() => {
    mql = window.matchMedia(`(min-width: ${WIDE_BREAKPOINT}px)`)
    sync()
    mql.addEventListener('change', sync)
  })

  onBeforeUnmount(() => mql?.removeEventListener('change', sync))

  return wide
}
