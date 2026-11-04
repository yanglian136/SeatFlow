<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { ElMessage } from 'element-plus'
import { Refresh } from '@element-plus/icons-vue'
import { getRuleConfig, updateRuleConfig } from '@/api/config'
import type { RuleConfig } from '@/types/api'
import { getErrorMessage } from '@/utils/http'

const loading = ref(false)
const saving = ref(false)
const form = reactive<RuleConfig>({
  dailyLimit: 3,
  pendingLimit: 2,
  aheadDays: 7,
  checkinBeforeMinutes: 15,
  checkinAfterMinutes: 15,
  freeCancelBeforeMinutes: 30,
  violationThreshold: 3,
  banDays: 7
})

async function load(): Promise<void> {
  loading.value = true
  try {
    Object.assign(form, await getRuleConfig())
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

async function save(): Promise<void> {
  saving.value = true
  try {
    Object.assign(form, await updateRuleConfig({ ...form }))
    ElMessage.success('规则配置已保存，新请求立即生效')
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    saving.value = false
  }
}

onMounted(load)
</script>

<template>
  <div class="page">
    <el-card class="page-card config-card" shadow="never" v-loading="loading">
      <div class="panel-head">
        <span class="panel-title">规则配置</span>
        <span class="head-spacer"></span>
        <el-button :icon="Refresh" @click="load">重新读取</el-button>
        <el-button type="primary" :loading="saving" @click="save">保存配置</el-button>
      </div>

      <el-form label-width="180px" class="panel-body config-form">
        <el-row :gutter="24">
          <el-col :xs="24" :md="12">
            <el-form-item label="每日预约上限">
              <el-input-number v-model="form.dailyLimit" :min="1" :max="20" style="width: 100%" />
              <div class="form-hint">同一 slot_date 最多创建的预约数</div>
            </el-form-item>
          </el-col>
          <el-col :xs="24" :md="12">
            <el-form-item label="同时待签到上限">
              <el-input-number v-model="form.pendingLimit" :min="1" :max="10" style="width: 100%" />
              <div class="form-hint">用户同时持有的待签到预约数</div>
            </el-form-item>
          </el-col>
          <el-col :xs="24" :md="12">
            <el-form-item label="可预约未来天数">
              <el-input-number v-model="form.aheadDays" :min="1" :max="31" style="width: 100%" />
              <div class="form-hint">学生可查询和预约的天数窗口</div>
            </el-form-item>
          </el-col>
          <el-col :xs="24" :md="12">
            <el-form-item label="签到提前分钟数">
              <el-input-number v-model="form.checkinBeforeMinutes" :min="0" :max="120" style="width: 100%" />
              <div class="form-hint">允许在时段开始前多久签到</div>
            </el-form-item>
          </el-col>
          <el-col :xs="24" :md="12">
            <el-form-item label="签到延后分钟数">
              <el-input-number v-model="form.checkinAfterMinutes" :min="0" :max="120" style="width: 100%" />
              <div class="form-hint">签到窗口在开始后延长的时间</div>
            </el-form-item>
          </el-col>
          <el-col :xs="24" :md="12">
            <el-form-item label="免费取消提前分钟数">
              <el-input-number v-model="form.freeCancelBeforeMinutes" :min="0" :max="1440" style="width: 100%" />
              <div class="form-hint">晚于该时间取消将记违约</div>
            </el-form-item>
          </el-col>
          <el-col :xs="24" :md="12">
            <el-form-item label="违约封禁阈值">
              <el-input-number v-model="form.violationThreshold" :min="1" :max="10" style="width: 100%" />
              <div class="form-hint">累计违约达到该次数触发封禁</div>
            </el-form-item>
          </el-col>
          <el-col :xs="24" :md="12">
            <el-form-item label="封禁天数">
              <el-input-number v-model="form.banDays" :min="1" :max="365" style="width: 100%" />
              <div class="form-hint">触发封禁后的限制天数</div>
            </el-form-item>
          </el-col>
        </el-row>
      </el-form>

      <div class="panel-foot note">
        保存后写入 sys_config 并立即生效，本次修改会记入操作日志；已有预约的签到与取消截止时间是创建时的快照，不回溯。
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.config-card {
  max-width: 1080px;
}

.config-form {
  padding-top: 8px;
}
</style>
