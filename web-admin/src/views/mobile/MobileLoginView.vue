<script setup lang="ts">
import { reactive, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { useAuthStore } from '@/stores/auth'
import { studentLogin, studentRegister } from '@/api/student'
import { getErrorMessage } from '@/utils/http'
import '@/styles/mobile.css'

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()

const mode = ref<'login' | 'register'>('login')
const busy = ref(false)
const form = reactive({ studentNo: '', password: '', nickname: '' })

function target(): string {
  const redirect = typeof route.query.redirect === 'string' && route.query.redirect.startsWith('/m')
    ? route.query.redirect
    : '/m'
  return redirect
}

async function submit(): Promise<void> {
  const studentNo = form.studentNo.trim()
  if (!studentNo || !form.password) {
    ElMessage.error('学号和密码都要填')
    return
  }
  busy.value = true
  try {
    if (mode.value === 'register') {
      await studentRegister({
        studentNo,
        password: form.password,
        nickname: form.nickname.trim() || studentNo
      })
      ElMessage.success('注册成功，正在登录')
    }
    const result = await studentLogin({ studentNo, password: form.password })
    auth.setLogin(result)
    if (result.user.passwordChangeRequired) {
      await router.replace('/m/password')
      return
    }
    await router.replace(target())
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <div class="m-login">
    <div class="m-pane">
      <div class="m-brand">
        <span class="brand-mark">SF</span>
        <div>
          <h1>SeatFlow</h1>
          <p>自习室预约 · 学生端</p>
        </div>
      </div>

      <div class="m-seg m-mode">
        <button :class="{ 'is-on': mode === 'login' }" type="button" @click="mode = 'login'">登录</button>
        <button :class="{ 'is-on': mode === 'register' }" type="button" @click="mode = 'register'">注册</button>
      </div>

      <div class="m-card">
        <div class="m-field">
          <label for="m-no">学号</label>
          <input id="m-no" v-model="form.studentNo" class="m-input" autocomplete="username" placeholder="请输入学号" @keyup.enter="submit" />
        </div>
        <div class="m-field">
          <label for="m-pw">密码</label>
          <input
            id="m-pw"
            v-model="form.password"
            class="m-input"
            type="password"
            autocomplete="current-password"
            placeholder="8-64 位"
            @keyup.enter="submit"
          />
        </div>
        <div v-if="mode === 'register'" class="m-field">
          <label for="m-nick">昵称（选填）</label>
          <input id="m-nick" v-model="form.nickname" class="m-input" placeholder="不填则用学号" @keyup.enter="submit" />
        </div>
        <button class="m-btn m-submit" type="button" :disabled="busy" @click="submit">
          {{ busy ? '处理中' : mode === 'login' ? '登录' : '注册并登录' }}
        </button>
        <p v-if="mode === 'register'" class="m-sub m-tip">注册按 IP 限流 3 次/小时。</p>
      </div>

      <a class="m-admin-link" href="/login">管理员入口</a>
    </div>
  </div>
</template>

<style scoped>
/* 与登录后同一个壳：桌面是居中的手机列，手机上是整屏。 */
.m-login {
  display: flex;
  justify-content: center;
  min-height: 100vh;
  background: #e9edf1;
}

.m-pane {
  display: flex;
  flex-direction: column;
  justify-content: center;
  min-height: 100vh;
  width: min(100%, 430px);
  padding: 36px 20px;
  background: var(--sf-bg);
  border-left: 1px solid var(--sf-border);
  border-right: 1px solid var(--sf-border);
}

.m-login .m-brand {
  margin-bottom: 20px;
}

.m-mode {
  margin-bottom: 12px;
}

.m-submit {
  width: 100%;
  height: 44px;
  margin-top: 2px;
  font-size: 14px;
}

.m-tip {
  margin: 10px 0 0;
}

.m-admin-link {
  display: block;
  margin-top: 16px;
  color: var(--sf-muted);
  font-size: 12px;
  text-align: center;
  text-decoration: none;
}
</style>
