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
    <div class="m-login-brand">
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
        <input id="m-no" v-model="form.studentNo" class="m-input" autocomplete="username" placeholder="请输入学号" />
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
      <p class="m-sub m-tip">注册接口按 IP 限流 3 次/小时，演示时别连续注册。</p>
    </div>

    <a class="m-admin-link" href="/login">管理员入口</a>
  </div>
</template>

<style scoped>
.m-login {
  min-height: 100vh;
  padding: 44px 20px 32px;
  background-color: var(--sf-bg);
  background-image: radial-gradient(circle, rgba(38, 48, 59, 0.07) 1px, transparent 1px);
  background-size: 22px 22px;
}

.m-login-brand {
  display: flex;
  align-items: center;
  gap: 10px;
  margin-bottom: 22px;
}

.m-login-brand h1 {
  margin: 0;
  font-size: 18px;
  font-weight: 600;
}

.m-login-brand p {
  margin: 2px 0 0;
  color: var(--sf-muted);
  font-size: 12px;
}

.m-mode {
  margin-bottom: 14px;
}

.m-submit {
  width: 100%;
  height: 44px;
  margin-top: 4px;
}

.m-tip {
  margin: 12px 0 0;
}

.m-admin-link {
  display: block;
  margin-top: 18px;
  color: var(--sf-muted);
  font-size: 12px;
  text-align: center;
  text-decoration: none;
}
</style>
