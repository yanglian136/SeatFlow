<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage, type FormInstance, type FormRules } from 'element-plus'
import { Lock, Refresh, User } from '@element-plus/icons-vue'
import { adminLogin, getCaptcha } from '@/api/auth'
import { useAuthStore } from '@/stores/auth'
import { getErrorMessage } from '@/utils/http'

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()
const formRef = ref<FormInstance>()
const loading = ref(false)
const captchaLoading = ref(false)
const captchaId = ref('')
const captchaImage = ref('')

const form = reactive({
  studentNo: '',
  password: '',
  captchaCode: ''
})

const rules: FormRules = {
  studentNo: [{ required: true, message: '请输入管理员学号', trigger: 'blur' }],
  password: [{ required: true, message: '请输入密码', trigger: 'blur' }],
  captchaCode: [{ required: true, message: '请输入验证码', trigger: 'blur' }]
}

async function loadCaptcha(): Promise<void> {
  captchaLoading.value = true
  try {
    const result = await getCaptcha()
    captchaId.value = result.captchaId
    captchaImage.value = result.image
    form.captchaCode = ''
  } catch (error) {
    captchaId.value = ''
    captchaImage.value = ''
    ElMessage.error(`验证码加载失败：${getErrorMessage(error)}`)
  } finally {
    captchaLoading.value = false
  }
}

async function submit(): Promise<void> {
  if (!formRef.value) {
    return
  }
  const valid = await formRef.value.validate().catch(() => false)
  if (!valid) {
    return
  }
  if (!captchaId.value) {
    ElMessage.error('验证码已失效，请刷新后重试')
    await loadCaptcha()
    return
  }
  loading.value = true
  try {
    const result = await adminLogin({
      studentNo: form.studentNo.trim(),
      password: form.password,
      captchaId: captchaId.value,
      captchaCode: form.captchaCode.trim()
    })
    if (result.user.role !== 1) {
      ElMessage.error('该账号不是管理员，请使用管理员账号登录')
      // The login attempt consumed this captcha on the server, so the next click would fail as
      // "captcha error" and read like a wrong password.
      await loadCaptcha()
      return
    }
    auth.setLogin(result)
    if (result.user.passwordChangeRequired) {
      ElMessage.warning('首次登录需要先修改初始密码')
      await router.replace('/change-password')
      return
    }
    ElMessage.success(`欢迎回来，${result.user.nickname || result.user.studentNo}`)
    const redirect = typeof route.query.redirect === 'string' && route.query.redirect.startsWith('/')
      ? route.query.redirect
      : '/dashboard'
    await router.replace(redirect)
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
    await loadCaptcha()
  } finally {
    loading.value = false
  }
}

onMounted(loadCaptcha)
</script>

<template>
  <div class="login-page">
    <div class="glow glow-one"></div>
    <div class="glow glow-two"></div>

    <section class="brand-panel">
      <div class="brand-badge">SF</div>
      <h1>SeatFlow</h1>
      <h2>校园自习室管理端</h2>
      <p>统一管理自习室、时段容量、预约核销与规则配置。</p>
      <ul>
        <li>实时查看预约与签到数据</li>
        <li>批量生成时段，安全调整容量</li>
        <li>管理员关键操作全程留痕</li>
      </ul>
    </section>

    <el-card class="login-card" shadow="never">
      <div class="login-heading">
        <div class="login-eyebrow">ADMIN CONSOLE</div>
        <h3>管理员登录</h3>
        <p>使用管理员账号进入 SeatFlow 管理端</p>
      </div>

      <el-form ref="formRef" :model="form" :rules="rules" label-position="top" @keyup.enter="submit">
        <el-form-item label="学号" prop="studentNo">
          <el-input v-model="form.studentNo" size="large" placeholder="请输入管理员学号" :prefix-icon="User" autocomplete="username" />
        </el-form-item>
        <el-form-item label="密码" prop="password">
          <el-input
            v-model="form.password"
            size="large"
            type="password"
            show-password
            placeholder="请输入密码"
            :prefix-icon="Lock"
            autocomplete="current-password"
          />
        </el-form-item>
        <el-form-item label="验证码" prop="captchaCode">
          <div class="captcha-row">
            <el-input
              v-model="form.captchaCode"
              size="large"
              maxlength="4"
              placeholder="请输入验证码"
              autocomplete="off"
              @keyup.enter="submit"
            />
            <button class="captcha-box" type="button" title="点击刷新验证码" @click="loadCaptcha">
              <img v-if="captchaImage" :src="captchaImage" alt="验证码" class="captcha-image" />
              <span v-else class="captcha-loading">
                {{ captchaLoading ? '加载中' : '点击刷新' }}
              </span>
              <el-icon class="captcha-refresh"><Refresh /></el-icon>
            </button>
          </div>
        </el-form-item>
        <el-button class="login-button" type="primary" size="large" :loading="loading" @click="submit">
          登录管理端
        </el-button>
      </el-form>

      <div class="login-hint">
        <span>管理员账号</span>
        <code>admin / secrets/admin_password.txt</code>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.login-page {
  position: relative;
  display: grid;
  grid-template-columns: minmax(0, 1.1fr) minmax(360px, 460px);
  align-items: center;
  gap: 72px;
  min-height: 100vh;
  padding: 64px clamp(32px, 8vw, 140px);
  overflow: hidden;
  background: linear-gradient(135deg, #182433 0%, #22364c 55%, #1d2c3e 100%);
}

.glow {
  position: absolute;
  border-radius: 50%;
  filter: blur(10px);
  pointer-events: none;
}

.glow-one {
  width: 460px;
  height: 460px;
  top: -160px;
  right: 8%;
  background: radial-gradient(circle, rgba(64, 158, 255, 0.36), transparent 68%);
}

.glow-two {
  width: 380px;
  height: 380px;
  bottom: -180px;
  left: 14%;
  background: radial-gradient(circle, rgba(124, 92, 255, 0.28), transparent 68%);
}

.brand-panel {
  position: relative;
  z-index: 1;
  max-width: 560px;
  color: #fff;
}

.brand-badge {
  display: grid;
  place-items: center;
  width: 58px;
  height: 58px;
  margin-bottom: 28px;
  border-radius: 18px;
  background: linear-gradient(135deg, #409eff, #7c5cff);
  font-size: 20px;
  font-weight: 800;
  letter-spacing: 1px;
  box-shadow: 0 18px 40px rgba(64, 158, 255, 0.35);
}

.brand-panel h1 {
  margin: 0;
  font-size: clamp(42px, 5vw, 64px);
  letter-spacing: -1.5px;
}

.brand-panel h2 {
  margin: 14px 0 0;
  color: #cfe2f7;
  font-size: 24px;
  font-weight: 500;
}

.brand-panel p {
  max-width: 460px;
  margin: 18px 0 28px;
  color: #9db3ca;
  font-size: 15px;
  line-height: 1.8;
}

.brand-panel ul {
  display: grid;
  gap: 12px;
  padding: 0;
  margin: 0;
  color: #b7cadf;
  font-size: 14px;
  list-style: none;
}

.brand-panel li::before {
  content: '';
  display: inline-block;
  width: 7px;
  height: 7px;
  margin-right: 10px;
  border-radius: 50%;
  background: #5ab0ff;
  box-shadow: 0 0 0 4px rgba(90, 176, 255, 0.12);
}

.login-card {
  position: relative;
  z-index: 1;
  width: 100%;
  padding: 12px 14px 6px;
  border: none;
  border-radius: 20px;
  box-shadow: 0 28px 70px rgba(4, 12, 24, 0.38);
}

.login-heading {
  margin-bottom: 22px;
}

.login-eyebrow {
  color: #409eff;
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 1.6px;
}

.login-heading h3 {
  margin: 8px 0 6px;
  color: #1f2d3d;
  font-size: 26px;
}

.login-heading p {
  margin: 0;
  color: #8a94a6;
  font-size: 13px;
}

.captcha-row {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
}

.captcha-row :deep(.el-input) {
  flex: 1;
}

.captcha-box {
  position: relative;
  display: flex;
  align-items: center;
  justify-content: center;
  width: 132px;
  height: 40px;
  padding: 0;
  overflow: hidden;
  border: 1px solid #dcdfe6;
  border-radius: 8px;
  background: #f5f8fc;
  cursor: pointer;
  flex: none;
}

.captcha-box:hover {
  border-color: #409eff;
}

.captcha-image {
  display: block;
  width: 120px;
  height: 40px;
  object-fit: cover;
}

.captcha-loading {
  color: #9aa5b5;
  font-size: 12px;
}

.captcha-refresh {
  position: absolute;
  right: 4px;
  bottom: 3px;
  color: #7d8a9c;
  font-size: 12px;
  opacity: 0.75;
}

.login-button {
  width: 100%;
  margin-top: 6px;
  border: none;
  border-radius: 10px;
  background: linear-gradient(135deg, #409eff, #337ecc);
  font-weight: 600;
  letter-spacing: 0.4px;
}

.login-hint {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  margin-top: 18px;
  padding-top: 16px;
  border-top: 1px dashed #e4eaf2;
  color: #9aa5b5;
  font-size: 12px;
}

.login-hint code {
  padding: 4px 8px;
  border-radius: 6px;
  background: #f3f6fa;
  color: #5b6b80;
  font-size: 12px;
}

@media (max-width: 920px) {
  .login-page {
    grid-template-columns: 1fr;
    gap: 32px;
    padding: 40px 20px;
  }

  .brand-panel {
    max-width: none;
  }

  .brand-panel ul {
    display: none;
  }

  .brand-panel p {
    margin-bottom: 0;
  }
}
</style>
