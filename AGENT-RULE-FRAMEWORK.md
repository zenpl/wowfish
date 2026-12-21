# 规则 × 智能双层交易框架

目标：确定性规则负责低成本、高频、连续运行；智能层按需、周期加入，只在自己有判断价值的灰区做局部调整，不能成为交易主循环的单点依赖。

**双方职责、交接数据、决策优先级和失败语义的正式接入契约见 [`AGENT-CONTRACT.md`](AGENT-CONTRACT.md)。** 本文说明架构与运行方式；契约是接入验收依据。

## 两个循环

| | 规则层（热路径） | 智能层（冷路径） |
|---|---|---|
| 频率 | 每次快扫/每笔交易/每个页面更新 | 默认每小时一次，独立会话 |
| 成本 | 本地 Lua / Python，无大模型调用 | 周期性读取数据并产出少量策略 |
| 依赖 | 常驻，不依赖网络 | 可选；不运行、失败或超时不影响规则层 |
| 决策边界 | 已验证的价格、利润、预算、库存、流拍规则 | 识别规则不好量化的灰区、特定货品、短期异常 |
| 产物 | 订单、保护性收购、上架、账本 | 带过期时间的机器策略覆盖 |

## 数据流

```
游戏 → 像素流水 / SavedVariables → quant auto → 行情库 / Recommendations.lua → 游戏规则层 → 交易
                                      │
                                      └→ 每小时复盘 Agent（可选）
                                           ├→ 人类报告 logs/agent-market-review.md
                                           └→ data/agent_policy.json（主产物）
                                                → quant.agentpolicy 校验
                                                → ForeverQuantAgentPolicy（Recommendations.lua）
                                                → Core Verdict / LiveCompute / Guard 消费
```

## 规则层先兜底

原有规则（验证、星级/差价、流拍惩罚、每种库存、他人挂单数量、每天预算、历史人工「要/不要」）持续自主运行。**用户授权智能用证据挑战先前设置**：历史「要/不要」是可选先验，不是永久禁令；有效智能覆盖按优先级生效。智能层不参与每个 tick 的常规判断，缺失时交易照常按基线规则跑。

默认策略为空 `rules=[]` 或文件不存在、格式不合法、版本不符、整份 `expires_at` 已过期时：规则层完全不改变。策略过期后自动回落到基线，无需人工撤销。

## 智能覆盖协议（`forever-quant/data/agent_policy.json`）

```json
{
  "version": 1,
  "generated_at": 1797800000,
  "expires_at": 1797886400,
  "notes": "本轮复盘摘要",
  "rules": [
    {
      "item_id": 12345,
      "suffix_id": 14309,
      "name": "完整物品名",
      "action": "watch",
      "expires_at": 1797810000,
      "reason": "真实成交/竞争/风险的证据"
    }
  ]
}
```

每条规则针对具体物品（`item_id`，可选 `suffix_id` / `name`），最多 100 条；只能用下列动作：

- `skip`：候选从实时列表移除，Verdict 也不自动买；可覆盖旧的「要」，但需记录证据、风险和有效期。
- `watch`：只观察，不自动买。
- `boost`：仅调整排序分，限制 ±30，不改变验证、利润、风险门槛。
- `control`：我们持有并在挂该名时启用严格控盘保护；未卖满 3 次也按最低挂价的 75%/73%/66% 档。可绕「同款仓位满/每种2件」，但每天20金预算、别人同款≤2、流拍仍生效；旧人工不要先要用有价格上限的 approve 实验挑战。
- `approve`：用于绿装、蓝紫装或配方的灰色候选；必须带正的 `max_unit_price`（铜）。它可覆盖旧的「不要」、`nobuy` 等旧禁令/人工先验，但仍须通过同款仓位、流拍/验证（绿装）或蓝装预算、单档单件上限与总额上限（蓝紫/配方）。旧「要」恢复仍按其它门槛，不得越过预算等硬闸。

每条规则可单独设 `expires_at`，建议最长 24 小时。`approve` 无价格上限视为无效。可选实验元数据 `experiment_id`、`hypothesis`、`review_at` 会被保留并导出，但不影响 Lua 的买卖判断。Python 校验并忽略非法/过期条目，Lua 消费时也会检查过期时间。

## 灰区是智能层的核心工作

周期复盘不是只找程序报错。它必须复审被硬规则挡住但可能有收益的候选：

- “值得看”：差价达标但组合未验证；
- “犹豫”：接近但未达到星级差价门槛；
- “囤够了”：库存上限挡住的机会；
- “流拍多/流拍降档”：风险折价后仍可能有利可图；
- “待卖出”：没经手过的货；
- 上一轮被 `watch` / `approve` / `boost` 的具体 SKU。

判断依据来自真实结果：成交次数/售出率、成交耗时、同款竞争、挂牌变化、库存年龄、资金占用、历史流拍、机会成本。每轮必须给出明确处置；没有足够证据就维持原判并写明缺什么数据，不能为“有动作”而批量开闸。

## 持续进化：主动实验闭环

智能层不是每轮从零写报告，而是维护连续实验，读自己上一轮的完整 `agent_policy.json` 和报告，按结果推进：

1. **复盘上轮实验**：被 `approve`/`control`/`boost` 的 SKU 是否真买到、买入后是否在预期时间内卖出、是否流拍/过期、占用多少资金；`watch`/`skip` 的货是否后来高价成交或长期滞销。效果要和未放行的基线/同类货对照，不能只看单笔成交就追加大额。
2. **保留 / 调整 / 结束**：有效才延长或扩大（仍须有上限）；无效、亏损或证据不足就缩短、降级或删除。失败实验不能自动续期；快到期的规则必须重审。
3. **发起新实验**：写清可证伪的假设（例如“这个实测高需求类别中，某个未验证后缀被‘值得看’错杀”）、可量化成功标准、有限风险范围（单个 SKU、很短的 `expires_at`、`approve` 必须有 `max_unit_price`）和复盘时间 `review_at`。主动找新的高需求、高真实差价、供给少的 SKU；不要为了数量广撒。
4. **留下最新完整覆盖文件**：每轮用新快照覆盖 `data/agent_policy.json`，不是追加历史授权。保留的规则、新规则、收紧/删除决定都在这一份里；过期和失败的旧规则不能复制回来。每条规则可带 `experiment_id`、`hypothesis`、`review_at` 供下轮对照；这些元数据不改交易语义。
5. **记录可学习结论**：在报告记录实验编号、假设、动作、实际结果、继续/停止及证据；没有新证据可以保持策略，但必须复看即将到期规则并明确说“没有足够数据，继续观察”。

权限逐步升级：先 `watch`/`skip` 观察 → 有明确错杀证据后小范围 `approve` → 结果持续良好才考虑 `control`。单次实验不能扩大全局预算、移除安全闸门或授权未点名商品。没有成交样本时继续观察，不能强行得出盈利结论。

## 安全与审计

- 规则层始终独立运行；智能层可选、失败即无操作。
- 覆盖动作都是小粒度、可过期、可回滚；预算和安全闸门不交给大模型。
- `approve` 必须有价格上限和短有效期，只能影响被点名的 SKU。
- 每次智能运行写机器策略 + 人类摘要；变更、发生原因和过期时间可追踪。
- 结构性改动仍需改代码、跑测试、本地提交；不是策略文件能做的动作。

## 可移植接入：任何有智能的机器都能当策略提供者

框架不绑定 DSH、不绑定本机 Windows 定时任务。这台机器上的每小时会话只是 **adapter 之一**；真正协议是 `agent_policy.json` + `quant.agentpolicy` + `ForeverQuantAgentPolicy` 消费点。另一个有推理能力的机器/供应商只要能读上下文并写出这个 JSON，就能接入，无需运行本机调度器代码。

### 接入步骤（其他机器）

1. **只读上下文**：挂载/同步项目目录，或通过 SSH/共享盘读取 `forever-quant/data/market.sqlite`、`logs/analysis.log`、`logs/agent-market-review.md`、`forever-quant/addon/ForeverQuantData/Recommendations.lua` 等。上下文位置是相对的，不要求固定盘符。
2. **生成标准策略**：按 `forever-quant/agent_policy.schema.json` 写候选 JSON，保留版本、生成时间、过期时间、规则原因/假设/复盘时间。实验编号等元数据可选。
3. **本地校验**：`python -m quant.agentpolicy check <proposed.json>`（纯 Python 标准库，可先在其他机器运行）。非法/过期条目会被过滤并报告。
4. **原子安装**：在交易主机执行 `python -m quant.agentpolicy install <proposed.json>`。它校验 schema，拒绝 `generated_at` 早于当前策略的旧快照，避免多个智能体写回时“旧文件覆盖新文件”，再原子替换。默认写入 `forever-quant/data/agent_policy.json`；可用环境变量 `FQ_AGENT_POLICY` 指定共享目录路径。
5. **导出并上线**：交易主机运行 `cd forever-quant; python -m quant gear` 重新生成 Recommendations，再由本机 adapter 复制到游戏 AddOns 目录并安全 `/reload`。如果远端机器无法访问游戏，只需把通过 `check` 的候选 JSON 交给目标主机/共享盘，由目标主机 adapter 负责 install→export→reload。

### 写入者约定

- 生产环境同一时刻只应有一个“策略提供者”持有写权限；其他智能体可作为只读评审/建议者，提交不同候选文件由 adapter 决定应用。
- 文件落盘采用原子替换；`generated_at` 单调递增；过期靠 `expires_at`，不靠删除进程。不要并发直接改 `Recommendations.lua`，它是生成文件。
- 跨主机传输 JSON 只传数据，不传可执行代码；任何新动作必须先在目标规则层实现并通过测试，远端智能只能使用已公布的 action 白名单。
- 适配器接口固定为：`check → install → export (quant gear) → sync/reload`。更换模型、调度器、操作系统或传输方式不需要改 `agentpolicy.py` 的校验逻辑，也不需要改游戏内消费逻辑。

## 实现位置

- 机器策略校验/导出：`forever-quant/quant/agentpolicy.py`
- 可交换 schema：`forever-quant/agent_policy.schema.json`
- 导出注入：`forever-quant/quant/export_lua.py`、`quant/__main__.py`
- 游戏消费：`forever-quant/addon/ForeverQuant/Core.lua`（`ForeverQuantAgent`）
- 测试：`forever-quant/tests/test_agentpolicy.py`
- 当前运行策略：`forever-quant/data/agent_policy.json`（初始为空）
- 周期任务：每小时，提示词要求先写机器政策再写报告
- 报告：`logs/agent-market-review.md`
