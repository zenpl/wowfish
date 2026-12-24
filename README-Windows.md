# wowfish Windows 交易端

这份移植基于上游 `main`（2026-12-12，`bef9fe2`）的 Windows 11 x64 版本，运行 wowfish 的**交易相关功能**：

- 游戏内两个插件：
  - **ForeverQuant**：拍卖行扫描、绿装/蓝装/分解/大宗/配方面板、账本、自动扫货/买入/上架、取信走路等程序逻辑。
  - **ForeverQuantData**：只放电脑端按本机市场生成的 `Recommendations.lua`；上游在 2026-12 把它从 ForeverQuant 拆了出来。
- 电脑端 `agent.py`：读取插件画在游戏客户区左上角的色块和像素通道数据条；只在魔兽窗口位于前台时发按键（普通动作、按住方向键走路、松开等）；后台运行 `quant auto` 做行情分析并写回插件。
- Windows 后端 `windows_backend.py`：用 Win32 API 找窗口、GDI 截屏、`SendInput` 发送键盘扫描码和松开事件；`wire.py` 的像素通道在 Windows 上也走这套截屏。只依赖标准库 `ctypes` 和 `numpy`，不需要 X11 或 pywin32。
- 蓝武/蓝甲/紫装行情：电脑端适配了这台机器的 **DungeonsForeverGear 2.x** 装备库（物品表已从旧的内嵌文件改到本地化模板/编码元数据），重新生成 `blue`、需求指数和蓝装页数据。
- 历史背包货品：新增 `/fq adopt`，也可直接点面板「上架背包里的货」；会把背包里未绑定的历史绿/蓝/紫装备（品质 ≥ 2、有商店回收价、未绑定/非任务物品）纳入待上架，按同款挂价定价、商店回收价做地板，不触发购买。开着「自动上架」时每 10 秒还会自动认领新取回/流拍退回来的历史装备，持续腾出背包空位，避免信箱里的新货被满包卡住。

**不包含听声钓鱼。** Windows 上 `agent.py` 不加载音频设备、不会抛竿，`fisher.py` 的钓鱼入口也会拒绝运行。游戏里的「自动钓鱼」请保持关闭。macOS 的独立钓鱼脚本 `mac/` 也没有移植。上游新增的**取信走路**和**像素通道**已移植：走路用按住/松开方向键的 `key_down` / `key_up` 实现；像素通道只在魔兽处于前台时读，因为 Windows 的 GDI 截屏会包含盖在游戏上的其他窗口。

## 这台机器的安装位置

- 项目：`C:\Users\Administrator\Documents\deepseek-harness\default-workspace\wowfish`
- 游戏：`H:\网络游戏\魔兽世界无限\World of Warcraft\_forever_`
- 两个插件会被复制到 `Interface\AddOns\ForeverQuant` 和 `Interface\AddOns\ForeverQuantData`
- 本机配置写在 `forever-quant\local.toml`（不进仓库），记录 AddOns 路径
- Git：本仓库的 `windows-port` 分支 = 上游 `origin/main` + 提交 `Port trading agent and addon install to Windows`；便携 Git 在 `wowfish-port\tools\mingit\cmd\git.exe`（不在项目仓库内）

## 安装/更新

需要 Python 3.11 以上。当前机器已创建 `.venv`，不需要重复安装；换机器、上游更新后或重装时在 PowerShell 里执行：

```powershell
cd C:\Users\Administrator\Documents\deepseek-harness\default-workspace\wowfish
powershell -ExecutionPolicy Bypass -File .\install.ps1 -WowAddons "H:\网络游戏\魔兽世界无限\World of Warcraft\_forever_\Interface\AddOns"
```

也可以双击 `install.cmd`。脚本会：

1. 找 Python 3.11+，复用或创建 `.venv`，安装 `requirements-windows.txt`（`numpy`）。
2. 自动从注册表/常见目录找 `Interface\AddOns`；也可以像上面一样用 `-WowAddons` 明确指定。
3. 复制 **ForeverQuant**（`ForeverQuant.toc`、`Scan.lua`、`Core.lua`）和 **ForeverQuantData**（`ForeverQuantData.toc`、`Recommendations.lua`）两个插件；如果 `ForeverQuantData\Recommendations.lua` 还没有，就用 `Recommendations.default.lua` 生成占位。
4. 清理旧版（本移植 rebase 前）留在 `AddOns\ForeverQuant` 里的 `Recommendations*.lua`，避免被新版误加载。
5. 写 `forever-quant\local.toml`，创建 `logs`、`forever-quant\data`。不会创建 Windows 服务/计划任务，也不会启动游戏。

机器上如果只是临时有 Python，可以加 `-Python "C:\...\python.exe"`；设置 `WOWFISH_PYTHON` 环境变量也一样。更上游的仓库更新后，本项目使用 Git rebase 保持移植提交在最新 `origin/main` 之上。

## 启动电脑端

在 PowerShell 里前台运行，按 `Ctrl+C` 退出：

```powershell
cd C:\Users\Administrator\Documents\deepseek-harness\default-workspace\wowfish
.\agent.cmd
```

`agent.cmd` 会调用 `agent.ps1`：从 `.venv\pyvenv.cfg` 找到创建虚拟环境的基础 Python，用基础解释器加载 `.venv` 里安装的包来运行 `agent.py`。**不要在这个工作区里直接用 `.venv\Scripts\python.exe agent.py` 作为常驻启动方式**：DSH 工作区文件带 Low 完整性标签，`.venv` 里的 `python.exe` 从高权限终端启动也可能被降到 Medium；而你的 WoW 由 Battle.net 以 High 运行，Windows 的 UIPI 会把低完整性进程的 `SendInput` 静默丢掉，表现就是日志显示“已按”但游戏面板一直“没连上”。`agent.ps1` 避免了这个问题。

如果游戏是以管理员身份启动的，请也从同等级（管理员/高完整性）的终端运行 `agent.cmd`；普通权限进程同样不能向高权限游戏注入按键。同一桌面会话内必需，锁屏/断开 RDP 时不会工作。

常用参数：`--no-analysis` 只发按键、不跑行情分析；`--de-interval 4.6` 调自动分解按键间隔；`--no-fishing` 在 Linux/macOS 上关闭钓鱼（Windows 始终关闭）。日志在 `logs\agent-YYYYMMDD.log`，行情分析子进程输出在 `logs\analysis.log`。

Windows 上 agent 只会在 `GetForegroundWindow()` 属于 `Wow.exe` / `WowClassic.exe` 时才截屏用 `SendInput`，不会因为浏览器标题里出现 "World of Warcraft" 而把按键发到别的程序。`tap` 在键盘按下前再检查一次前台；走路按住键时一旦失焦，`Walker` 会立刻发松开并释放全部按键，回来还会补点方向键防止游戏漏掉松开事件。

## 游戏内一次性设置

1. **首次安装或更新后必须完整重登一次**（退出角色回登录界面或重启客户端），不是只 `/reload`：新增的 ForeverQuantData 属于新插件，客户端只在登录时扫描新插件。之后改动行情数据才可以用 `/reload` 或面板「载入结果」。重登后输入 `/fq` 打开 ForeverQuant 面板。
2. 插件登录时会自动占用 F5–F9、F11、F12 里空闲的键作为「动作键」（买入/上架/心跳/分解），不要把这些键绑给别的宏。没有空闲键时，在游戏按键设置里手动为一个空闲键绑定 `ForeverQuantActionButton` 或按面板提示处理。
3. 只做买卖的话，不需要配置听声钓鱼的钓鱼按键、自动拾取或音乐环境音。**若要用上游新版「去取信/自动取信走路」**：按键设置里把「与目标互动」绑到 `SHIFT+F10`（绑定名是 `INTERACTTARGET`），方向键保持默认的 `Up / Left / Right` 控制前进和转向；站在拍卖师跟前开着拍卖行执行 `/fq walk rec`，按上游步骤手动走到信箱并打开它录路线。不打算用走路就不用开 `/fq walk on`。Windows 的 `agent.ps1` 会给 `agent.py` 传 `--interact-key SHIFT+F10`，走路互动按组合键；`F10` 保留原来的背包功能。
   - 本机实测发现 `SoftTargetInteract` 默认是 `1`（只对手柄启用），按互动键会找不到信箱/拍卖师；而这个客户端把 `/console SoftTargetInteract 3` 拒绝了（提示只读或受保护）。插件现在会在 `/fq walk on` 和每次出发前自动检查：低于 `2` 就用 `C_CVar.SetCVar` 设为 `3`，并在聊天框说明；设置失败就不出发并提示去游戏「选项 → 控制」开启与目标互动/软目标。`/fq walk debug` 可查看当前值、位置朝向和 `softinteract`/`target` 状态。
4. 打开拍卖行，点面板里的「扫描整个拍卖行」。扫完按 `/reload` 存档一次；电脑端会检测到新扫描，自动拉 AHledger 行情、分析并把结果写回 **ForeverQuantData\Recommendations.lua**，同时同步到游戏的 `AddOns\ForeverQuantData`。再在游戏里 `/reload` 或点「载入结果」看结果。新版扫描完成时还会通过像素通道把行情直接送到电脑端，无需等重载。
5. 面板标题显示「电脑端程序：已连上」说明插件和 agent 的心跳/信号已通（大约每分钟一次）。没有连上时先确认 agent 在跑、游戏窗口在前台、进程完整性不低、两个插件都已加载。
6. 自动开关按需开启：**自动扫货 → 自动买入 → 自动上架**，以及新版可能有的大宗/蓝装等自动功能。它们在游戏里控制，Windows agent 只按插件亮出的信号键；不会修改游戏内存或绕开游戏规则。
7. 以前剩下、不在当前「绿装捡漏」名单里的装备：打开拍卖行后点「上架背包里的货」，或输入 `/fq adopt`。开着「自动上架」时插件也会每 10 秒自动认领这类未绑定装备。历史装备按当前同款最低价压 3% 挂；同款低到不如商店回收价时按商店保底，同款只有一件且偏离常理时也按保底参考价。`/fq holdings` 查看待上架清单；`/fq bagdump` 和 `/fq bagwhy` 可诊断背包识别。不要卖的东西先拿出背包，或卖完剩余批次后用 `/fq unsell` 清空。

## 风险与注意

- 上游 README 的提醒仍然适用：自动按键违反暴雪用户协议，账号有被封风险。本项目没有做躲避检测。
- **自动买入/自动上架会用真实金币。** 先用「标注」和手动交易确认建议靠谱，再考虑开启自动买入。单笔价格核对、金币不足跳过等保险在插件里；没有总花费上限。上游新版的自动取信/走路/大宗/蓝装功能也可能真实操作角色、领取邮件和操作金币，不熟悉就先别开。本轮验证只手动 `/fq walk go` 做了取信往返测试（实际打开信箱领取邮件并重新打开拍卖行），没有开启自动买入、自动上架或钓鱼，也没有购买或上架任何物品。
- Windows 上行情默认读 `forever-quant\config.toml` 的 `[market] id = "forever.normal.horde.us"`。它按上游作者的一个服务器调校；这台客户端当前的角色阵营是 Horde，但你的服务器/区域若不同，请先改 `[market] id`（以及 `[capital] total`、`max_per_trade` 等），再重跑分析，否则建议可能来自错误的市场。
- Windows 版不改动游戏内 Lua 的规则/界面；上游更新后重新运行 `install.ps1` 覆盖两个插件。不要把 `ForeverQuantData\Recommendations.lua` 或 `forever-quant\data\` 发给别人，那是本机账号/市场数据。
- 不要开启「自动钓鱼」；Windows 上没有音频后端，它不会替你钓鱼，也请勿把其它平台的听声脚本套过来。

## 诊断与手工命令

在项目目录、`forever-quant` 子目录下运行（手工分析/测试可以用 `.venv` 里的 Python；只有常驻发按键的 agent 需要注意上面的完整性级别）：

```powershell
..\.venv\Scripts\python.exe -m quant collect       # 只拉一次行情
..\.venv\Scripts\python.exe -m quant gear          # 用最新游戏内扫描重算并写回插件
..\.venv\Scripts\python.exe -m quant run           # 拉行情 + 生成常规建议（会写 Recommendations.lua）
..\.venv\Scripts\python.exe -m quant tod            # 各时段价格
..\.venv\Scripts\python.exe -m quant blue           # 蓝色武器进货线
..\.venv\Scripts\python.exe -m quant auto           # 单独跑自动分析（平时由 agent 带起）
..\.venv\Scripts\python.exe -m unittest discover -s tests
```

上游 Lua 对照测试需要 `lupa`，像素通道测试需要 `pillow`；运行时代码不需要它们。本机 `.venv` 已为全套 217 项测试装了 `lupa` 和 `pillow`。

`agent.py` 启动后如果游戏还没登录，插件存盘文件尚不存在，`quant auto` 会退出并由 agent 每 30 秒重试；这属于正常等待状态。日志里看到 `找不到插件存盘文件` 时，先在游戏里完成一次扫描并按 `/reload`。如果游戏正在运行、agent 也显示收到心跳并按下动作键，但游戏面板一直“没连上”，优先检查 agent 的完整性级别是否低于 WoW（见上面启动章节）。

Windows 适配的关键点：

- 截的是**客户区**（`GetClientRect` + `ClientToScreen`），不包含标题栏/边框；插件 `UIParent` 左上角正好对应客户区左上角。
- 模块导入时启用 Per-Monitor DPI awareness，显示缩放不会让截图坐标偏移。
- 颜色判断沿用上游：主信号块必须是至少 10×10、颜色误差很小的纯色方块；分解信号按 DE_KEYS 顺序对应品红色，买入/上架对应蓝色；走路信号是绿里带蓝、蓝通道 30 的倍数；心跳等纯色块、像素通道的定位标都由 `vision`/`wire` 的上游算法识别。
- 像素通道的数据条由 `wire.Reader` 单独线程读取。Windows 上要魔兽位于前台且窗口未被其他应用遮挡时才会读；插件会循环重播每帧，短暂切换注意力漏一帧不要紧，长期后台时不会读。小规格（10,255 字节）和全量扫描用的大容量规格（268,825 字节测试消息）都在这台机器上真实收全过。
- 插件导出 `Recommendations.lua` 后，`quant/export_lua.py` 会把它复制到 `local.toml` 指定的 `AddOns\ForeverQuantData`（Windows 的副本安装没有符号链接）；`patch_watch` / `patch_wave` 也会同步。
- AHledger 价格表在 2026-12 已实测变成 **11 列**（第 10/11 列尚未写入公开文档）；解析器只读前 9 个已核对字段并忽略追加列，同时保留上游的限流/429 等待逻辑，并对连接超时/中断/5xx 短暂重试（默认最多 3 次）。
- `DungeonsForeverGear` 2.0.3（2026-12 更新）把 `Core/Data/Data_Gear.lua` 换成了只读 TOC 元数据的加载器，旧式物品表移到 `Core/Data/enUS/Data_Gear.lua` / `zhTW/Data_Gear.lua`，第 4 列图标既可能是字符串也可能是数字。`blue.gear_db` 现在按 `WTF/Config.wtf` 的 `textLocale` 选择本地化文件（zhCN 用最全的简体中文 enUS 表）并兼容旧内嵌格式；本机实测解析出 **12,894 件装备**（2,401 武器 / 10,493 护甲）、当前快照中有 **701 件**蓝/紫候选有挂单。这里只修补了装备库读取，没有修改第三方插件本身。

## 已在本机完成的真实验证

- 上游最新 `main` 已 rebase 到 `windows-port` 之上，`origin/main` 是本地提交的祖先；工作区干净。
- 全套测试 238 项通过（包含上游新增 Lua 对照、像素通道、新行走协议、新版装备库解析、历史货品认领/跟价、快扫池打包、自适应池大小、误补记卖出回滚，以及本移植的 Windows 信号/按键/颜色/配置测试）。
- 在本机实际 WoW（Battle.net 启动的 High 完整性进程）窗口上验证：前台窗口识别、客户区截屏、新版 130 像素高信号区、F6 心跳信号按下后信号消失、面板显示「电脑端程序：已连上」。
- 在新版插件里触发 `/fq wire test` 与 `/fq wire big`：agent 分别收到 10,255 字节 small 规格和 268,825 字节 bulk 规格的完整 `TEST` 消息，`quant auto` 也从收件箱读到了两条测试（新版像素通道真实可用）。
- 旧版运行时完成过一次 `/fq scan` 全量只读扫描（102 批、23,252 条绿装/一口价记录），并完成过一次完整行情分析、导出 Recommendations。升级到最新 `main` 后，`quant auto` 已继续自动运行于新版数据和收件箱；本轮未开启任何自动买卖或钓鱼。
- 取信走路真实验证：原路线 24 点、46 码。修复前 `SoftTargetInteract=1`，F10 找不到软目标，走到信箱后面板报“转着圈按了一轮互动键也没打开信箱”，回拍卖师处也打不开。把该值设为 `3` 后，同一条录制路线手动 `/fq walk go` 完整往返：自动打开信箱、领取邮件、走回拍卖师并自动重新打开拍卖行。最终插件已验证能在重载后从 `1` 自动改成 `3`，并用 `/fq walk on` 恢复自动取信开关。
- 蓝装数据真实验证：`blue.gear_db(cfg)` 读取本机新版插件得到 12,894 条（旧解析为 0）。AHledger 限流下分 6 轮（每轮最多 120 件）补齐了 **701/701** 个 7 天价格档案，最终导出 695 件蓝/紫候选；重新加载后蓝武页实际显示 **盯 212 把（蓝装一共 237）**，逐件有买价、现价、净赚、指数；蓝甲页的数据也已写入。导出可用 `FQ_BLUE_MAX_FETCH=0 python -m quant gear` 只读已有缓存先出一版，不占限流；真正抓取用 `quant auto` 或后台维护脚本分轮跑。
- 历史货品真实验证：`/fq bagwhy` 对账 60 行、71 个背包格子，未登记装备全部被识别为“名单上也没有”。执行 `/fq adopt` 后从背包认领 **67 件**未绑定绿/蓝装备（另有 2 条旧持仓不在包中、炉石与绑定/非装备不纳入），待上架共 69 件。恢复 agent 后首轮全部处理完：账本记录 POST 79 次（含流拍重挂）、SOLD 35 笔、EXPIRED 2 笔、UNSOLD 2 笔、BUY 4 笔；包含流拍→取回→重新定价上架的完整回合（如敏捷之吟游诗人护腕 79s 流拍，随后重新挂 79s）。随后自动循环继续：重新打开拍卖行后自动买入并挂出新的蓝/绿装、再次售出并取信。进一步压力测试发现：等自动买的货到了信箱、而背包里又攒着 70 件取回/旧的历史未绑定装备时，只留 1 个空位的背包会让取信每趟只拿 1 件并卡住。把历史装备认领加入自动上架循环后，重启 24 秒内就自动连续挂出巨猿之刚硬手套、猎鹰之歹徒夹克、夜枭之歹徒肚带等，背包空位回升、后续自动取信继续。规则里的“自动买入/上架”是用户游戏里的开关状态（重载后第一次打开拍卖行按原插件默认“鬼子进村”开启），本修复本身不开启购买。
- 循环稳定性压力验证（2026-12-20 00:20–01:01）：自动交易连续运行多轮，期间出现并修复了三个会让循环看似停住的问题：① 自动快扫每 5 秒一轮，与取信器每 5 秒检查相位锁死，导致 12 件已付款货在信箱闲置 6 分钟；取信器空闲检查改为每 2 秒。② `HasNewMail` 在新取完一批信+新买货后可能为 false，导致有 1 件真实待取却不调用 `W.Due`；改为“Pending 比上一趟基线多”也算有需求，仍保留 3 分钟最小间隔和 45 秒合并窗口。③ 历史装备被自动认领后，系统到期消息又给同一件加了第二条 cost=0 记录，生成 6 条“不在背包也不在信箱”的幽灵；用 `/fq drop <itemId>` 清理了 6 条（9775、6557、6582、15304、6552、6558），并在 `Ledger.Expired` 发现已有同名待上架就不重复添加。修复后实测：01:01:11 无人操作时自动取信（拿 1 封、18 秒往返），01:01:34 自动给“铁片刀”定价并挂出 3g34s。期间全套测试仍为 **227 项通过**。
- 历史快扫池与动态上限（2026-12-20 04:15–04:22）：已把 `origin/main` 的 `085ddab`（`pool/quick_pool.json`）和 `3b81295`（兼容追加列并拒绝空解析）纳入 rebase；`collector.py` 的冲突保留上游解析和 Windows 连接重试。首次加载把包内 2,105 条 known 中本机缺的 1,966 条合并入池（本机原有 171 条保留），合并 96 条手标，「要」标记 81 条；旧价格只作快扫候选的历史参考，实际买卖仍以本轮拍卖行现价/同款价为闸门。`QuickPool.lua` 单独放在 ForeverQuantData 随 AddOns 加载，不改写 `Recommendations.lua`。
- 快扫池现在是动态总量：`ForeverQuantDB.quickPoolCap` 初始沿用包内偏好上限 100，实际总量被 `favCap`（客户端可用偏好位）钳制；每完成一轮「偏好批量」按平滑耗时反馈，快（<1.5s 且本轮填满）则 +4，慢（>2.5s）则 -4，细查超时则 -8，下限 24、上限 100。首轮导入后实测 100 件出现 12.8 秒且 2 个细查超时，控制器随后把池缩到 41 件并把 EMA 记为 4.80，证明不是在硬跑 100 件；`/fq selfcheck` 会同时显示池大小、目标、EMA 和实际偏好位上限。
- 自检/自愈：`/fq selfcheck` 现在一次报出待上架（在包/不在包）、空包位、取信待取、快扫池/目标及绿蓝份额、扫描/买入/上架开关、联网与邮件状态，并把结果存进 `ForeverQuantDB.selfcheck`。取信器在“信箱已取空”这个硬证据下自动调用 `Trade.PruneGhosts()`，只删既不在背包也不在信箱的幽灵待上架并显示名称；此前已再次用 `/fq drop 15112/15312` 清掉两条，当前逻辑会在今后每次信箱取空时自动做这一步。全套测试 **236 项通过**。
- 误报蓝武卖出的修复（2026-12-20 04:38–04:44）：根因是 `Ledger.Reconcile()` 看到某挂单没出现在一次“我的拍卖”结果里，就推断“没到期却不见了 = 已卖出”，写入 `SOLD … 补记`。已彻底去掉凭一次缺席补记卖出的分支，并加入 `Ledger.RepairInferredSold()`：当真实的“我的拍卖”快照表明同名货仍在售时，只撤回多记的 `SOLD|补记`，不碰系统售出消息/拍卖行 `soldAt`。本次真实 owned 快照（133 条：108 在售含同名多件、23 已售待收款）触发回滚 **55 条**，其中四把仍在售的蓝武 **石窟利刃、破天投矛、巫术手杖、城市卫兵的黯淡之刃** 已恢复 OPEN；其余两把早期补记（熔渣战锤、黑色长牙）不在当前在售快照中，未擅自改动。电脑端 `game_ledger` 也按修复后的存盘重建（1357→1304 行），不再保留那四把的假卖出；战斗记录里的历史旧日志是 append-only，无法回滚文本，但后续对账与统计以修正后的流水为准。
- 绿装“可买变少”的根因与刷新机制（2026-12-20 06:45–06:51）：不是降阈值时候。分析端看到旧的全量行情是 12-19 23:15（已 7.1 小时），触发 6 小时保鲜规则而把绿装建议清零；期间没有提高利润门槛。手动发起一次完整只读扫描（06:46:32–06:48:19，115 批，26,417 条一口价绿装，带后缀 24,835；上一扫为 23,252/21,693，其实供给还增加了），新行情重算后有 5 条通过全部过滤且 5 条都在本金内，所有预算占用 76s61c、利润上限 1g73s12c。agent 随后在 06:49:36 真实买下第一条 `力量之野性甲胄`（14s1c）。已给自动循环加硬保鲜调度：`lastScanAt` 超过 4 小时就在自动买卖空闲时调用 `ForeverQuantScan.Start()` 做只读全量刷新（失败 5 分钟后重试，兼容 Lua 200 局部变量上限）；阈值没有放宽。全套测试 **238 项通过**，无需改动交易规则。
- 保底试挂原型（2026-12-20 07:00–07:10，玩家提出“接近商店收购价 → 下行有保底、盈亏杠杆好”）：在活扫描层新增独立的 `ForeverQuantFloor`，不是无风险套利——一次 2 小时挂单押金实测约为商店收购价的 5%，若没卖出再卖店，最坏损失 = 现价 + 押金 − 商店价；自动取信关着时会按 8 小时押金约 20% 严算。当前门槛：现价不超过商店价的 1.2 倍、同件物品至少有另外两个后缀挂价作参照、成功目标=最便宜的其他后缀挂价再让 10%、扣 5% 成交抽成后净利至少 1 银、最坏亏损不超过本金的 15%、盈亏比至少 3 倍。只输出最优的一只；每天保底试挂预算按玩家要求设为 **20 金**（`DAILY=200000`，铜），由 `floorBook` 在真实成交入账时增加已用额度；原有绿装模型、星级、验证与买入阈值不动，人工「不要」仍一票否决。初始实现+预算联动测试覆盖 5 个场景，全套 **243 项通过**；截至 07:09 这次原型的实盘购买尚未观察到真实成交，需继续观察，不可当成已验证盈利策略。
- 保底试挂首轮空转的修复（2026-12-20 11:09）：盘面 14 小时只有16件持仓、绿装6条、蓝武/蓝甲0条；其中新规则没有买过一件。原因不是没有合格标的：用最新完整扫描（10:46，27,035条）复算，`奥术防护之简易上衣`（3银，商店275铜）与`奥术防护之绿纹外衣`（14银90铜，商店1374铜）能过门槛。实盘没选出来，是因为活扫描列表的名字来自拍卖行接口，`C_Item.GetItemInfo` 对未缓存物品的商人价返回 nil/0，`ForeverQuantFloor` 因此把所有候选用 `vendor 0` 排除。已加 `ForeverQuantFloor.VendorMap()`：直接读全量扫描持久化的 `#VENDOR` 行（itemID→商店收购价）作兜底，并在 `lastScanAt` 改变时重建；`GetItemInfoInstant` 提供类别/部位的兜底。新加1项回归测试，全套 **244项通过**，20金/天预算不变。修复已部署重载并恢复自动循环；仍需下一次实际成交确认该策略真的生效。
- 扩容与低价买断倾向（2026-12-20 11:18–11:21，玩家选“1+2+低价倾向”）：保留默认门槛（未验证仍用 `floor_ratio=1.3`、`min_gap=3.0`、单件≤30银、保底差价2.5/3倍），仅对 `is_confirmed` 或实测指数 `si>=100` 的已验证/卖得动组合放宽：`verified_max_price=5000`（50银）、`verified_floor_ratio=1.5`、`verified_min_gap=2.5`，并把自动买入的保底差价降到 `verified_gap=1.5`。最新扫描（27,035条）从4条原始候选增到5条，新增 `祭司之鬼行者束腕`（买50银，目标75银99铜，估算净赚22银19铜，已验证；在旧门槛下会被价差栏挡住）。另加低价买断排序加分：买价低于 `cheap_price=1000`（10银）时按 `cheap_bonus=8` 封顶给分（越便宜加分越多），只改变排队优先级，不降低验证、利润和保底差价门槛。Python→Lua 导出字段、`find_by_rule`、`LiveCompute`、`Verdict` 同步修改；重跑 `quant gear` 后5条（本金内4条），全套测试 **244项通过**，已重启 agent/quant auto 加载新代码并将新推荐同步进游戏。
- 低价压单的保护性收购（2026-12-20 11:30）：最近压价日志里，我们自己正挂着的多件货被压到 20 银以下（如 `巨猿之步兵护手` 我们挂 53 银、别人挂 7 银99铜；`智力之牧者长靴` 我们挂 56 银99铜、别人挂 11 银31铜；`力量之斥候长裤` 96 银→12 银49铜），但旧 `Trade.GUARD` 要求该货自己卖出过≥3次才收货，这些 `ever=0/1/2` 的压单全部没触发。已扩为：只要我们还持有该同款在挂，别人挂价 ≤ `Trade.GUARD.lowPrice=2000`（20银）且不高于我们最低挂价的75%/73%/66%（按手里同款数量），即使从未卖出过3次也保护性买下并按我们自己的挂价重挂；原有已验证高价保护不变，仍受每天20金、每种每天最多2件、别人同款≤2件、流拍惩罚以及自动买入开关约束。已部署并重载恢复；实盘最近被压的低价单在加载前已消失，暂时只能确认规则与预算逻辑上线，尚需下一笔真实触发验证。
- 绿装持续保护与“囤够了”修正（2026-12-21 05:18–05:30）：实盘证明绿装保护已运行：`/fq guard` 显示 12-21 已收8件/花1g50s20c，名额记在 `奥法惩戒之凶猛束腰`×2、`强盗之缀鳞皮甲护腕`×2、`孤狼之超强腰带`×2、`智力之青布短裤`、`野熊之野性甲胄`；但周期性覆盖不全——`Pool.Build` 原先把蓝装优先拿满40位，动态 cap=42 时绿装只剩2席，在挂绿装只有轮到时或上架查价才看得到。已改为：**所有当前在挂绿装强制优先进入每轮快扫**，`capacity=max(cap, must)`，蓝装让位；其他绿装候选再按原评分排。同时采纳玩家要求：快扫池硬上限从“受实际偏好位 favCap(42/74) 限制”改为 `POOL_MAX=100`，`Pool.HardCap()` 直接返回100；超出偏好位的条目走原有逐件轮查，自适应耗时反馈保留。并修正“囤够了”：保护性收购本来就绕过 `Overstocked`，但低价≤20银保护单仍会被每种每天2件截断；现在 ≤20银的保护单不再受每种2件/囤够了限制，只受每天20金总额约束，高价保护仍每种每天2件；上架时的保护性收购也不再因手里已有3件而被拦（普通标错单的3件上限保留）。更新 `test_quickpool_cap` 断言；全套 **244项测试通过**。
- 保护门槛再放宽 + 紫装独立页（2026-12-21 05:25–）：玩家要求保护性压单条件为“低于20银 **或者** 三倍差价（对方价 ≤ 我们最低挂价的1/3）”。`Trade.GuardLine` 现在对未验证新品取 `max(原75%档位且不超过20银, floor(我们最低挂价/3))`，已验证高档仍取原比例；`Trade.GuardWant` 低总价豁免判定也改为“≤20银 或 价格×3≤我们最低挂价”，因此深度三倍压单同样不受每种2件/囤够了限制，但仍受每天20金预算、别人同款≤2件、人工不要/流拍等约束。界面新增 `紫装捡漏` 页签（`/fq epic`），把 `Recommendations.blue.items` 里 `epic=true` 的紫武和紫甲合并显示，并从蓝武/蓝甲页剔除；新增 `data.epicBuyN`、独立标题和持有段，蓝武/蓝甲/紫装页签共用原蓝装扫货/买入/上架开关与预算。全套 **244项测试通过**。
- 定时复盘 agent 的机器指令接入实时交易流（2026-12-21 05:29–05:35）：新增 `quant/agentpolicy.py`，读取 `forever-quant/data/agent_policy.json`，校验版本/过期时间/动作/分数范围，再导出 `ForeverQuantAgentPolicy` 到 `Recommendations.lua`。指令不是给人看的报告，而是直接进入 `Core.lua`：`skip` 从实时候选删除且 Verdict 不自动买（人工标“要”仍优先），`watch` 只观察，`boost` 只调排序分，`control` 对已持有且在挂的指定货启用严格控盘保护（未卖满3次也用75/73/66%挂价档，绕过囤够了和每种2件，但仍受每日20金、同款≤2、流拍等限制）；规则和整份策略均有 `expires_at` 自动失效，最多100条。已生成空的初始策略（规则为空，不改变当前交易），导出桥接与Lua已部署；新增 `tests/test_agentpolicy.py` 后全套 **246项测试通过**。对应的每小时独立复盘任务已改为必须先把判断写成 JSON（主产物），Markdown 只是人类摘要，并负责重新导出、复制进插件及安全时 `/reload` 使政策当日生效。
- 复盘 agent 参与灰色地带决策（2026-12-21 05:48）：定时任务新增要求，每轮必须复审“值得看、犹豫、囤够了、流拍多、待卖出”等被简单规则拦下但有风险收益的候选，结合真实成交率/耗时、竞争挂单、库存年龄和成本，给个别 SKU 明确处置。为了能正向放行而不是只会拦截，机器指令新增 `approve`：仅对正常绿装，在人工「不要」、囤够了、流拍惩罚、已验证等既有风控仍通过的前提下，若走到最后的星级/验证门槛仍拿不准，可在指定 `max_unit_price`（铜）和短时 `expires_at` 内自动买；无价格上限或过期的 approve 无效，不能绕蓝色预算等其它风控。其他灰区仍用 skip/watch/boost/control。已更新 `agentpolicy.py`、`Core.lua`、测试与定时任务提示；全套 **246项测试通过**。
- 修复“保护性收货只打字、没真买”（2026-12-21 07:04）：实盘核对06:48 `孤狼之超强长靴` 报保护（别人15银，我们挂93银）却没有对应 BUY。定位到保护候选的 `marked="want"` 会被 `ApplyMarks` 按人工标注表覆盖成 nil，错过“直接买/立即入队”的条件；且日志和 `GuardCount` 在候选识别时就写入，没买成也算进当天额度。已改为 `ApplyMarks` 保留 guard 的 `marked="want"`；候选期额度只是预约，购买成功才打印“保护性收购成交”，购买失败/超时/报价陷阱会 `Trade.GuardRelease` 释放预约；原“保护性收货”候选打印移出发现路径。全套 **247项测试通过**。
- 在售库存不足：把绿/蓝入口小幅放宽（2026-12-21 07:10–07:15）：用户说明健康约500件在售，当前100多件（07:04存盘瞬间的1件不可代表实际）。07:05自动复盘先把绿装 `min_gap 3→2.0`、`min_profit 15银→5银`、`max_level 34→40`、`max_per_trade/max_per_item 30银→1金`、`capital.total 1g→760g`（按用户确认140颗正义宝珠×3g+现金口径），实测候选约4→26/29条；随后用户允许等级上限到55，已设 `max_level=55`。蓝装也轻放宽：Python/插件统一 `SWEEP_FRAC A/B/C 0.60/0.55/0.45→0.65/0.60/0.50`，`blue.snipe min_typ 10000→8000`，高级有风险蓝甲买入所需同款参照3→2。仍按验证/星级/流拍/预算检查；复算导出绿装29条，测试 **247项通过**，agent已重启、Core/Recommendations已重载恢复。目标库存节奏先150–200再到300–400–500，不把500当瞬时门槛。
- 保护性收购仍不执行的真因——流拍惩罚误杀（2026-12-21 08:03）：用户纠正此前9笔同名BUY是手动买的，不是自动保护。源码核对：`Verdict` 的保护分支 `if op.guard ... then return (T.Flop and T.Flop(op.name)) and "flop" or "buy" end`；而 `Trade.Flop` 对净流拍2/3次返回0.75/0.5，对≥4次返回0（Lua里0为真），所以历史有流拍的已挂货全部被判成“流拍多”不买，正好对应界面现象。已改为保护性收购仅受人工「不要」及购买前资金/数量约束，不再被历史流拍一票否决（正常加仓仍照旧受流拍惩罚）。全套 **247项测试通过**，部署重载。后续验证必须看到自动路径发出的“保护性收购成交”/自动保护专属记录，不能再拿同名同时刻手动BUY当归因。
- “囤够了”改成“同款仓位满”并改为动态单品上限（2026-12-21 08:22）：原标签容易被理解成总库存足够，实际是同一后缀单品 `have >= min(4, 1+近24h sold)`；既误导又会把高周转爆款卡在4件。界面改叫“同款仓位满”；`Trade.STOCK_CAP` 4→8，上限=`min(8,1+近24h售出数)`，没卖出仍只能留1件，卖得越快可备越多（最高8）。保护性收购仍不受该限制；普通加仓仍按真实成交控制单款集中。测试 **247项通过**，已部署重载。
- 蓝装/紫装纳入智能量化复盘与可执行覆盖（2026-12-22 00:45）：用户要求蓝紫装（蓝武/蓝甲/紫武/紫甲）与绿装同权进入策略 review。定时任务已改为每轮必须独立统计蓝武/蓝甲/紫武/紫甲的成交、日销、在售、净利、周转、预算占用与 `blueAuto`/参照/档位/流拍，不得只审绿装；`agent_policy` 的 skip/watch 仍对绿蓝紫通用，`approve` 现在也支持 `strategy=="BLUE"` 的蓝/紫装——仅放宽同款参照不足/自动门槛这一道，仍强制人工「不要」、`nobuy`、蓝装预算、各档单件上限和总额，且该支持已同步到契约与框架文档。测试 **247项通过**，已部署重载；下一轮 01:05 起报告必须附蓝紫独立量化段。
- 策略复盘扩成全栈八域（2026-12-22 00:49）：用户明确要求视野、扫描机制、定价策略、记账和分析策略、买入条件、内外挂交互方法、保护性收购、其他主动控价方案全部在研究与实验范围。`AGENT-CONTRACT.md` 新增 1.2 全栈研究清单与每域可实验项；定时任务同步要求每轮逐域给健康结论、挑最高杠杆的少量具体改进/实验，绿/蓝/紫同权，不得只看绿装或只批单品。还明确蓝紫 approve 的边界（放宽同款参照/自动门槛，不能绕人工不要、nobuy、蓝装预算/档位上限）。测试 **247项通过**，已部署 Core 并重载；01:05 起按新版执行。
- 常识与消息面列为独立必审域（2026-12-22 01:15）：用户要求不要把量化做成纯量化。`AGENT-CONTRACT.md` 新增 1.3：每轮必须查游戏机制/职业需求/等级段/节日活动/在线时段等常识，并主动用可用联网检索核对官方公告、补丁热修、新阶段/新服、经济与社区供需消息；来源须带日期和URL，区分已证实/常识推断/传闻/无新信号，写清事件→供需影响链→受影响品类→证伪指标，再转成有时间、价格上限和风险预算的小实验。明确本地 `market.sqlite.news` 当前为空时须如实说并尝试外部检索，不得编造消息。定时任务已更新，下轮01:35起报告必须含该独立章节。
- 旧禁止/偏好降为可挑战先验（2026-12-22 01:25）：用户明确“之前设的禁止或者偏好都可以无视和挑战，挣到钱才是硬道理”。契约与任务更新：旧人工“要/不要”、nobuy等是历史先验不是永久硬约束，Agent 须在有证据时主动挑战并记录旧设置→新判断→价格上限/有效期→盈亏。实现：`skip/watch` 可覆盖旧“要”（包括 guard）；`approve` 可覆盖旧“不要”、蓝紫 `nobuy`，但仍强制蓝装预算/各档单件与总额；旧“要”恢复仍按其它风险门槛，预算硬闸不可越。`Trade.Direct`/入队/候选过滤同步允许被approve恢复的旧“不要”和蓝紫/配方。测试 **247项通过**，部署重载。
- 骨火、奥金棒记为用户自用硬排除（2026-12-22 01:52–01:56）：用户明确这两件自用，不算可交易库存。给 `/fq keep` 增加 `ForeverQuantDB.selfUse` 持久硬排除表，`Verdict` 在智能覆盖之前检查并直接 skip，任何 approve/control/旧偏好挑战都不能再买卖/加仓/上架；当前保留的是 `{1168:true(骨火), 16206:true(奥金棒)}`，直到用户明确解除。游戏里执行 keep 后重载验证：两件不在 holdings；骨火已有 USED，奥金棒补记 `USED|16206|奥金棒` 完成自用销账；`marks` 两者写 no。另把奥金棒从 `config.toml [wave] mats` 与 `Scan.lua G.MATS` 移除并重导出 Recommendations，避免材料模块再碰它。`/fq keep` 补了账本名称回填（客户端未缓存中文名时仍能记自用）。测试 **247项通过**；定时任务同步写入“当前明确自用硬排除不可挑战”的例外。
- 蓝紫从静态 SKU 预审改向实时价格条件（2026-12-22 09:11）：用户质疑7绿+2蓝甲approve/3蓝武skip/1control只是名单预审、不看价格。新增 `price_rules`（`quant/agentpolicy.py` 校验导出，`Core.lua` 的 `ForeverQuantAgent.PriceRule` 每轮评估）：按 strategy=BLUE + 可选 armor/epic/careful/tier、min/max spd、min/max others，用实时 `target_unit_price`（当前同款中位/历史参照较低值）计算 `price<=floor(target*max_frac)`、`profit=floor(target*(1-cut))-price`、`profit/price>=min_net_roi`、可选 min_profit/max_unit_price，过期失效，仍强制蓝装预算。已把当前两个蓝甲 approve（紫罗兰巫师护腿、光辉盾牌）迁移为一条价格函数：B档非谨慎蓝甲、日销≥15、实时价≤target×75%、扣费净收益率≥20%、硬顶110g、同 expiry；静态蓝甲approve已移除，绿7/skip3/control1保留。`PoolCheap`/`Verdict` 都按函数实时决定；`approve` 降为例外。新增测试后全套 **253项通过**，已重新导出并部署 Core/Recommendations，agent重启重载。
- 规则分层纠偏 rule + adjustment + white/black list（2026-12-22 09:18）：用户指出不能把高价蓝甲也塞进通用价格函数，越贵越依赖非规则。最终三层：①通用 rule（现有价格/预算/流动性基线）；②adjustment `price_rules` 只覆盖便宜、同质、高流动蓝甲 B 档非谨慎甲，日销≥15、现价≤实时target×75%、净收益率≥20%、**硬价格带上限5g**、仍受蓝装预算；adjustment 必须带 `max_unit_price`（Python校验缺省拒绝），每轮实时重算；③white/black list：较贵 `紫罗兰巫师护腿`(286988)恢复单件白名单 approve，上限11g、短有效期、逐件证据（10.4g→28.39g，净16.57g ROI159%）；绿7 approve、蓝武3 skip、control1保留。`approve` 不是被废，而是回到高价/特殊个案的“非规则”层。测试 **253项通过**，策略重导出、游戏重载验证无Lua错误。
- 滞销装备手动低价 UI（2026-12-22 08:50–）：交易页新增 **「滞销降价」** 页签（`/fq low` 也可打开）。列出当前在手/在挂且近7天流拍≥2次且流拍多于成交的装备，以及已判“卖店/挂失败停”的货；按卖店优先、近7天流拍次数排序。行尾 **左键「设低价」** 弹出输入框（单位金，可带小数，如 `0.85`；也可填 `1 金`），**右键「恢复自动」** 撤销人工价。设价后清除该货的卖店/挂失败等拦截、绕过自动定价，按人工一口价上架；同一物品编号+全名跨流拍轮回保持。若当前有在挂：只把同编号同全名且挂价高于新价的挂单放进既有撤单队列，撤下并取回后按新价重挂（撤单押金照旧不退）；打开拍卖行才可立即撤，否则在挂保持原价、之后流拍回来按新价。底层 `Trade.Postable/PriceReady/CancelOne` 与 `ForeverQuantChar.KEYS`（按角色保存 `priceLow`）已接入；新增 `tests/test_clearance_ui.py` 5项（输入解析与边界、筛选/排序、跨流拍保持/恢复、分批撤单、mock加载）。只影响手动点过的货，不改自动买卖阈值；无人工操作时不会主动降价。
- **薄盘实验模式 v1（2026-12-22 09:50–）**：用稳定哈希 `djb2(item_id:全名)%100<50` 把约一半绿装后缀SKU分到实验组；对9:14全量扫描23,374个后缀SKU，实验组11,692个（50.0%），其余保持原逻辑作对照。`/fq thin on|off|reset|deep` 开/关/清阶梯状态/看每SKU档位；state存 `ForeverQuantDB.thin`（按角色）。实验组只在**美东EST 18:00–01:59**空盘收筹（`Trade.Postable`假、隐藏持仓，`Verdict`在总持仓+在挂≥2时拦加仓）；**02:00–17:59**高锚出货，一次只挂一件，由 `Thin.Price` 绕开跟最低价，按近7天自己正常实卖≥2笔的影子价（最近5笔中位，取较低中位）×(1.20+0.10×level) 挂，卖出 `level+1`、流拍 `-1`（夹在-2..3）；挂出后凭 awaiting+账本在挂锁第二件，SOLD/EXPIRED/CANCEL经 `LAdd` 事件回落。收盘前按当前挂单时长（绿装2h通常16:00后）禁止新挂，防止18点切换留旧锚。周中/周末各有独立窗口配置和成交/流拍计数（当前样本少，先同用18→02，按美东日，不按本机中国日）。人工低价 `lowByUI`/控价/旧fix/卖店停除外；`/fq thin off` 立即回基线。**UI（2026-12-22 10:05–）**：顶部第一行新增专用大页签 **「薄盘实验·开/关」**（`Go("thin")`，仍属倒卖场景），第1行腾挪三个场景页签宽度让位。页内8列：物品、阶段（空盘收筹/高锚在挂/停挂等窗/已清空等）、藏/挂、影子底、倍率、下一口/锚、售/流、提示；只列实验组（对照不外露），点击行仍搜同款；`/fq thin` 或 `/fq thin ui` 直接打开，顶部说明 `ShortStatus`，卖出/流拍后行内倍率、售/流实时更新。另修复 `Pricing.Anchor` 在 `h.anchor` 已有值时提前 return、重载后没建 `Trade.recipeById` 引起 `Slow/Behind→SellState` 报 nil 的旧问题。新增 `tests/test_thin_mode.py` 11项（半SKU哈希、美东日期窗口、实验门/对照/关、加仓闸、高锚阶梯与单挂、假数据不污染、专用UI渲染、重载recipe索引、影子只来自近7天真实成交、总格上限与退回正常生意、邮箱留存窗口）；与滞销UI 5项、角色分仓、既有Lua回归同跑（原有12条失败在改动前已存在，无新增失败）。
- **影子底口径纠错（2026-12-22 10:10–）**：用户指出10级左右绿装影子底被算到>1g，实际卖不掉。查当前46个实验仓：14个显示1g以上者 `Pricing.OwnSold/Fast` 全部 nil，`Thin.Estimate` 错误回退到 `Pricing.Anchor(h)`（旧 `h.anchor`/`h.target`），比如力量之乌木弯刀18400、孤狼之野性手套18700、能量之远古胫甲75600；那只是旧目标/旧记忆，并非成交证据。修正：新增 `Thin.ShadowFor(name)`，只读近 `shadowDays=7` 天（按 `r.sold`）自己正常卖出的记录，过滤 bad/fix/近过期，≥2笔取最近5笔的较低中位；彻底移除 Thin 对 `Pricing.Anchor/h.target/Pricing.OwnSold(无限期)/Fast` 的引用。无证据时 `base=0, ask=0`，UI阶段改「无实卖·走基线」；`Thin.Price` 返回 false，让原有 `PriceDecide` 接管，不自己开高锚。`Estimate` 不再回退任何目标价。新增测试覆盖旧anchor18400无成交→0、7天外旧卖出→0、单笔→0、两笔近7天→较低中位4000、下口1.2×=4800；全套9项通过。
- **还回正经生意的格子（2026-12-22 11:23–）**：① `SellState` 曾在收筹窗口把普通「上架背包里的货」按钮替换成「薄盘窗口：N件藏仓」长文本，和清空/扫描按钮文字叠在一起；已还原，实验状态只在薄盘实验页显示，按钮/可点击状态按原逻辑。② 实验仓自9:52的46件涨到109件（总持仓181，占60%+），确实挤占正常生意的背包/待上架格。新增 `maxItems=20` 总格硬上限：`Thin.Structural` 纯资格、`ShadowFor>0` 才算可占格；`SyncSlots` 按持仓顺序最多给20个有近期实卖证据的持仓打 `h.thinSlot=true`，其余证据不足或超额的打 `h.thinOverflow=true`，`EligibleHolding` 不再认，立即回原 `PriceDecide`/正常上架；`BuyBlocked` 总格满时不再为实验组买，`SlotsUsed`含在挂 awaiting 防止借出格；PLAYER_LOGIN 时也会 Sync。保存态11:23实测：102个结构合格持仓→保留20件/19种（其中1 SKU2件），12件 overflow + 70件无证据全部释放，实验仓不再占109格。状态栏改「单SKU2/总格20」。测试10项全过（含30件证据SKU只留20 slot、超格正常Postable不被薄盘窗口压、冷货不进实验页、普通SellState不含藏仓）。
- **实验压货留邮箱（2026-12-22 11:35–）**：用户问实验性压货能否留在邮箱不用拿。新增 `Thin.HoldInMail(h)`/`HoldMailName(name)`：仅对仍占实验格、有7天实卖证据且不在背包的持仓，在收筹窗（或收盘前按当前挂单时长计算的不新挂期，2h挂单=美东16:00起）不取信；`Scan.lua W.Pending` 不再为这些邮件出发、`W.TakeOne` 按 `GetInboxItem` 名字跳过 `AutoLootMailItem`。货款永远先 `TakeInboxMoney` 不受影响。到美东02:00出货窗 `HoldInMail` 转 false，`W.Pending` 重新计入，自动走去取；普通库存/超格退回的货从不等。已在背包里的货不能放回邮箱；邮箱仅50封且拍卖邮件30天到期，因此只作收筹期缓冲且实验总格封顶20，不长期囤。新增 `test_thin_mode`邮箱时间窗1项+`test_walk`实验邮件/正常邮件/货款/到窗取出1项；行走25项全过。
- **实验格择优——按总净差（2026-12-22 11:48–）**：用户指出 capacity 有限应优选总差价大的实验货。`SyncSlots` 不再按持仓先后，改为对每个结构合格、成本>0、近7天实卖影子>0 的候选算 `Thin.SlotScore = floor(ShadowFor*0.95) - cost`（每格预期绝对净赚，扣5%手续费；不是ROI）。高价但慢的ROI不改排序，预期的钱少就落选；成本未知/影子<=0/净差<=0一律退回正常生意。排序：先每个SKU只选分数最高的一件（同一SKU第二件只在有空位且未到target2时才补）；在挂 awaiting 先占格；同分按名字稳定。每当买入新持仓首次 Eligible、卖出/流拍/撤单触发 OnLedger 后重新排；最高分不进新买已被满格挡住，但现有候补循环时自动重选。测试新增1项（0成本/负净差/高成本落选，20个最高绝对净差入格，同SKU第二份低价高净差也不挤掉其他SKU的第一件，满格时用更优那件占同SKU格），共12项全过。11:35保存态重选：原槽按持仓顺序理论保底56,157c → 择优70,680c（+14,523c/+25.9%，假设都按影子价成交）；release 11件含证据；同时把`孤狼之超强护腕 cost0`这种无法算差价的从实验格移回正常生意。Next review应记录成交价、售出速度，用“绝对净差 × 可成交概率”进一步排序。
- **单SKU额度放开到8（2026-12-22 12:38–）**：用户认为SKU上限应多给、买断要果断，否决了单SKU1/先每SKU一件的摊薄。`target`默认2→8并迁移旧存盘 `c.target<8`→8；全仓仍20格硬顶。`SyncSlots` 去掉“每个SKU优先一件”的第一轮，直接按每件绝对净差从高到低选，同SKU高净差的第二件及更多件可连占多格（单SKU最多8，awaiting也按同SKU计数）；不再为了覆盖SKU数量强行摊薄。`BuyBlocked` 单SKU8件才拦，总格仍20；`ShortStatus`显示单SKU8/总格20。测试改为7件仍可加、8件才拦；同SKU新增50c高净差同款会连原100c的一起进格，挤掉原第20名。注意：这只是取消额度自缚，尚无“确认外部低价盘数量并一次扫光”的硬闸/批量触发器；先前承认的空盘验证缺口仍在，不应把当前高锚结果当空盘套利证据。
- **实验停用（2026-12-22 18:13）**：首个出货窗3小时结果不达标：22SKU有上架、53次挂、29次流拍、状态记5售但确认仅4售（敏捷斥候手套一笔系同名05:32老单16:47卖出，误计给实验锚；真实高锚=猎鹰55s/59s、自然斥候外套90s、能量吟游护腕72s；净≈2.1325g未扣押金）；18/22SKU零成交、总仓20格仍全占（18 awaiting+2待挂）。空盘约束未接、归因不纯，判定当前实现失败；已 `/fq thin off` 并重载确认 `thin.enabled=false`。旧高锚在挂不撤，到期按基线处理。

- **智能跟随模式（2026-12-24 08:42–）**：新增独立子插件 `forever-quant/addon/ForeverQuantFollow/`（安装到 `AddOns\ForeverQuantFollow`，标题“ForeverQuant 智能跟随”）。游戏中输入 `/fqfollow`（或 `/fqf`、`/智能跟随`，也可点插件小图标）打开面板；总开关默认关闭、各项默认为开，设置存 `ForeverQuantFollowDB`，默认开总开关后即生效。开关：自动恢复跟随、自动接任务、自动交任务、任务奖励自动选第一个、自动治疗战士、自动拾取；另有跟随对象输入（留空自动找队伍/raid/友方目标里的 WARRIOR，也可填战士名）、治疗阈值（50/60/65/70/75/80%循环）、`/fqfollow on|off|status|diag|follow on|off|accept|turnin|reward|loot|heal on|off|heal 65|spell 治疗波|leader 名字|target|now`。跟随只在非战斗/自己没在移动/距离>10码时每3秒补一次 `FollowUnit`，不抢手动操作；任务只在已经面对面打开的对话中选“可完成的交任务→可接任务”，`QUEST_DETAIL` 接受，`QUEST_COMPLETE` 在开启自动奖励时领第1项，Shift可临时跳过；拾取会设 `autoLootDefault=1` 并在 `LOOT_OPENED` 用 `LootSlot` 扫、`LOOT_BIND_CONFIRM` 用 `ConfirmLootSlot`。治疗采用安全按钮：插件找到低于阈值的战士，亮左上(0,84)琥珀色请求块并显示34px治疗图标；电脑端 `agent.py` 收到后按 `F13`（已加 `--heal-key`，默认 F13），由 `SecureActionButtonTemplate` 的 `type=spell/spell=治疗波/unit=战士` 施法；不是插件直接 CastSpell，战斗中不在插件里改安全属性。`Ctrl+F9` 在本萨满号被形态键占用，实测改用 F13并加登录后检测/重绑+保存绑定。实测客户端 API（`ForeverQuantFollowDB.diag`）：FollowUnit/AcceptQuest/CompleteQuest/GetQuestReward/IsQuestCompletable/C_GossipInfo.SelectAvailableQuest/SelectActiveQuest/LootSlot/ConfirmLootSlot 等存在；RunMacroText/IsSpellInRange 不存在（射程检查退化，由实际施法结果与范围距离处理）。面板加载截图验证；用户已启用总开关并关闭“自动奖励选第一个”，最后因WoW窗口在后台，最新自动诊断尚未落盘。旧测试全通过，新增治疗信号测试后 **267项通过**；当前分支原有8个自动交易未推送提交，尚未push本次代码。
- 智能跟随选人优先级（2026-12-24 09:04）：用户要求优先同小队战士。`ForeverQuantFollow` 的 `candidateUnits/findLeader` 改为分层：①普通队伍同队战士，或团队中与玩家同 subgroup 的战士；②团队其他小队战士；③友方目标（若不在队伍）。同层级内优先存活、再比距离；死亡会降到最后。手动填写的 `leader` 名字仍是明确指定、优先于自动选择。

- **跟随小地图图标与移除分解套利（2026-12-24 09:12–）**：① `ForeverQuantFollow` 新增小地图按钮 `ForeverQuantFollowMinimapButton`（默认在右下 -50°，可拖动保存角度；左键开关智能跟随面板，右键直接开关总开关，悬浮显示总开关和当前战士来源）。不再依赖可能不显示的“插件收纳菜单”小图标。② 按用户要求移除 ForeverQuant 的“分解套利”用户界面和触发逻辑：场景栏不再创建“分解套利”和“今天划算的/我常分解的”页签或刷新按钮，场景条重排为“蹲点钓鱼 / 倒卖套利 / 薄盘实验”；`/fq de`、`/fq watch`、`/fq demacro` 返回“已移除”；`StartAutoDE` 直接返回不再创建/绑定分解宏、不再亮分解信号；全量扫描不再调用 `LiveDE`/`ApplyWatchPrices`；小地图提示与帮助去掉相关项。PLAYER_LOGIN 清理旧版本可能留下的 `FQ分解` 宏，并且只解绑动作字符串等于 `MACRO FQ分解` 的旧键（不动 `ForeverQuantActionButton` 交易按键）；旧只读计算函数和 VIEWS 数据保留为无入口死代码，避免破坏历史测试。测试 **267项通过**。
- 智能跟随选人 Bug 修复（2026-12-24 09:18）：用户报告“自动跟随没实现”。根因是 findLeader 用 `local _, class = UnitClass and UnitClass(u)`，Lua 的 and 链只保留第一个返回值，导致 WARRIOR 永远判不出、leader 永远 nil。改为 pcall(UnitClass,u) 取第三个返回值职业 token；修后同小队/团队战士才会真正被选中并触发 FollowUnit。
- 智能跟随可选任意队友并修 secrecy 报错（2026-12-24 09:20）：用户要求不要强制战士，可自行选队友。`ForeverQuantFollow` 新增“选队友”按钮/弹出列表（同小队优先，列出队伍/raid/友方目标中最多12名队友及职业，点名字即设为指定跟随对象；仍可用文本框输入或“自动选”）。自动模式不再过滤 `WARRIOR`，改为同小队/同subgroup优先的最近存活队友，其他小队/目标次之。另：UnitHealth/UnitHealthMax 在12.x受限场景返回 secret number，原 `max<=0` 比较导致 tick 报错；现用 `issecretvalue` 守卫并尝试非保密的 `UnitHealthPercent`，保密时只显示提示不抛错，`UnitDistanceSquared` 同样守卫。
- 智能跟随实测补丁（2026-12-24 09:24）：重载后选人 Bug 修复生效，日志中 leaderUnit=party1、leaderName=Pricklii、leaderMode=同队·自动；用户实际点“选队友”选中 Pricklii 并写入 db.leader。随后 UnitHealth/Max secret 比较被守卫后，面板不再显示 tick出错，而显示“血量是游戏保密值，暂时不能判断治疗线（自动跟随不受影响）”；治疗在保密状态无法由 Lua 算阈值，需后续用不触碰保密值的方案，不应宣称自动治疗已可用。仅当血量非保密时可自动判断并走 F13 安全按钮。另增加日志/诊断 follow(at/count/method/err/target) 以便核实 FollowUnit 实际调用。
- 跟随改用外置 F14 宏触发 + 总闸默认关（2026-12-24 09:26）：用户报告“选是选中了但没有跟随”。原因是 FollowUnit 在无限客户端虽存在却被保护，直接 Lua 调用不产生移动。现改为：followTick 在非战斗/站定/目标>10码时生成并绑定宏“FQ跟随”= `/follow 队友名` 到 F14，亮左上(24,84)青色请求块0.55秒；agent.py 解码青色→按 F14；/follow 由游戏真实按键执行。`select teammates` 保留，任意职业，优先同小队。总闸 `db.enabled` 每次 ADDON_LOADED/重载强制 false，不恢复上次开启；必须手动点开关或 `/fqfollow on`；同时解决了上次重载后仍自动启用的问题。仍不宣称 FollowUnit 直调可用。测试新增青色信号解析后 **268项通过**。
- 自动跟随实测通过（2026-12-24 09:42）：默认总开关重载后为 off（SavedVariables enabled=false）。临时 /fqfollow on 后助手日志“收到智能跟随请求：已按 SHIFT+F8（/follow 宏）”，游戏画面实际显示“正在跟随 Pricklii Pear”。F14 方案被放弃，改为宏绑定 SHIFT-F8、助手用 tap_chord 按 SHIFT+F8；并修 `showFollowSignal` 前向声明缺失。测试后已 /fqfollow off 并 /reload，恢复默认关且游戏内跟随状态清除。自动治疗仍受血量保密值限制。
- 跟丢时自动小队呼叫（2026-12-24 09:47）：新增面板第7项开关 `autoCallBack`（默认开）、`/fqfollow call on|off`。跟随请求发出后1.2s检查：若目标仍远且存活而 GetUnitSpeed(player) 仍为0 → 记失败；连续2次失败才通过 SendChatMessage 向 PARTY/RAID 发“<目标名>，我跟不上了，回来一下”，45秒冷却，仅目标 UnitInParty/UnitInRaid 时才发。实测（助手暂停，选 Pricklii 55m）：09:46:44首次请求→09:46:45失败1→09:46:48失败2→小队频道真实发出 `[Pretty Pair]: Pricklii，我跟不上了，回来一下`，日志 `跟随失败 → 已通过小队呼叫 Pricklii`。测试后已 `/fqfollow off` + `/reload`，存档 enabled=false、autoCallBack=true，并重启助手。
- UI与自动交互/采集改造（2026-12-24 10:03）：面板顶部改成独立状态色字（●已启用绿色/○已停用灰色）+ 明确动作按钮（启用智能跟随/停用智能跟随），“最近状态（运行反馈）”只用于运行消息。新增三个复选开关 autoChest/autoQuestObj/autoGather（默认true，总开关仍默认false）及 /fqfollow chest|questobj|gather [on|off]。客户端没有 C_GameObjectInfo，改用 UnitName(softinteract) / 隐藏 GameTooltip(SetUnit、SetHyperlink、C_TooltipInfo.GetUnit) 读名字后分类：名字含箱→开箱；含矿/常见草药后缀→采集；其他交互物→任务物品。活 NPC 跳过；纯蓝信号(24,-108)→助手按 SHIFT+F10；F10原绑定 TOGGLEBAG3，故改用空闲 SHIFT-F10 并 SetBinding INTERACTTARGET，同时设置 SoftTargetInteract=3/Range30/Arc2，关总开关恢复原值。采集流程：检测到采药/采矿/剥皮等玩家施法 → gatherActive 暂停followTick → 小队发“我去X了，先脱队一下，采完自己跟上～”；施法结束/拾取窗关闭→发“X完了，我正在跟上～”并清零lastFollowTry恢复跟随；若采完后仍跟不上，callLeaderBack 90秒内改用“我采完跟不上了，回来接我一下”。已实测：SHIFT-F10绑定/INTERACTTARGET、CVar恢复、默认关；启用时附近活NPC未触发误按。尚无真实宝箱/草药节点近距离实测采集报备与真实拾取。测试 **269项通过**。
- 自动治疗修复（2026-12-24 10:30）：用户报告自动加血没有。根因1：UnitHealth/UnitHealthMax/UnitHealthPercent 都是 secret，不能比较（macro hp<70% 在客户端也不被支持，会报未知宏选项）。改用 C_CurveUtil.CreateColorCurve + Enum.LuaCurveType.Step + CreateColor，在点0返回粉红(1,.45,.45)、点 healPct/100 返回浅绿(.45,1,.45)，把 UnitHealthPercent(unit,true,curve) 的保密颜色经 GetRGBA/SetVertexColor 直接上屏到左上14x14色块；插件不读数值。助手 read_screen 只识别粉红 `heal_low` 才按治疗键，绿色不按；无目标/死亡/施法中隐藏。根因2：F13/F14 扩展键注入游戏不识别（F13按后 lastOk/lastFail 都是0，无施法事件）。改 HEAL_BINDING=SHIFT-F9、备用 ALT-F9，并改助手 --heal-key 默认 SHIFT+F9。实测：阈值临时95/恢复70，色块随血量颜色正确变化；助手日志出现“收到低血颜色信号：已按 SHIFT+F9”，用户确认“触发了”。
- 新规则：自动闪电链（2026-12-24 10:36）：新增复选框 autoChain（文字随蓝线更新，例如“蓝≥60%时补闪电链”）默认true；/fqfollow chain [on|off]、chainmana 60、chainspell 闪电链。SecureActionButtonTemplate ForeverQuantFollowChainButton（type=spell，unit=当前跟随队友token..“target”，如 party1target），绑定 SHIFT-F7（备用 SHIFT-F6），助手 --chain-key 默认 SHIFT+F7。触发条件：总开关+autoChain、自己未死未施法、leader存活、leader..target存在非死、UnitCanAttack(player,target)为真、UnitAffectingCombat(leader)为真、30码内。蓝量不能用 UnitPower 比较：用 UnitPowerPercent("player",0,false,颜色Step曲线)，0→暗蓝(.18,.25,.5)，chainManaPct/100→亮天蓝(.45,.85,1)；助手从左上(0,108)14x14色块只识别亮天蓝为chain_ready，每段0.6s脉冲只按一次Shift+F7。施放成功/失败由 UNIT_SPELLCAST_SUCCEEDED/FAILED 记录并按6s/4s冷却排下一次脉冲。助手日志将显示“收到蓝量充足信号：已按 SHIFT+F7 补闪电链”；单元测试271项通过。实际施放仍待真实活怪战斗确认。
- 地震术替换闪电链+拾取恢复（2026-12-24 10:46）：用户反馈闪电链没放出且拾取坏。定位：①亮天蓝色块实际RGB约(115,217,255)，边缘抗锯齿，原80%整块阈值太高导致助手从未识别；②助手信号分支用while(最多2s)+continue互相阻塞，一个持续亮着的低血/电系色块会饿死interact拾取。修改：默认chainSpell迁移“闪电链”→“地震术”(Earth Shock 8042，瞬发，图标Spell_Nature_EarthShock)，仍避免法师自身施法/引导时触发，不停止跟随；agent.py链色块检测改为|r-115|<=35 & |g-217|<=35 & b>230 且像素>=40；main loop四个信号改独立上升沿触发(不continue阻塞)，任何色块消失后重置active，交互F10可与其它信号同轮处理。重载后新UI显示“治疗 地震术”，已由我 /fqfollow on 临时开启；实机蓝量脉冲与地震术施放待用户拉活怪确认。271测试通过。

- 自动治疗纳入自己（2026-12-24 11:12）：新增独立“自疗”安全按钮（Shift+F6，备用Alt+F8）和位于(0,132)的独立保密血量色块；助手读自己的粉红色块按Shift+F6，读队友(0,84)按Shift+F9；自己低血优先，避免把自疗和队友治疗同时按。仍只在无其他施法/引导、未死亡时显示。日志实测11:12:52“收到自己低血颜色信号：已按 SHIFT+F6（自疗安全按钮）”，且11:12:59起地震术连续成功施放，当天共约80+次。272项测试通过。
- 老ForeverQuant卡顿与自动取信修复（2026-12-24 11:43）：① 实测`/fq perf 120`抓到最长帧2373ms：`Ledger.MailScan` 2411ms/12次、最大2334ms；原因是`MAIL_INBOX_UPDATE`在信箱关闭时也会因拍卖邮件到达/到期触发，仍同步扫91封缓存。改OnUpdate只有`MailFrame:IsShown()`才做MailScan，关箱保留mailAt待开箱。② 小号自动取信自动被关掉：当前`F10=TOGGLEBAG3`，没有INTERACTTARGET，老走路按F10只会开关背包。把`SHIFT+F10`用SetBinding+SaveBindings绑定为INTERACTTARGET，并让agent.ps1给agent.py传`--interact-key SHIFT+F10`，Walker互动改用tap_chord支持组合键（F10背包保留）。重载后验证`AFTER INTERACTTARGET`；11:45用真实SHIFT+F10打开拍卖行，自动上架出现“已开始拍卖”“FQ已上架 雄鹰之射手军帽 挂1g56s 买39s”，随后状态`WALK true idle false 61 nil`（自动取信已重开并等待出发）。
- 小号完整营业闭环复核（2026-12-24 11:47–11:49）：手动 `/fq walk go` 后，助手11:47:32收到走路指令，沿录制路线走到信箱并发送cmd6=SHIFT+F10；11:47:39信箱成功打开并连续取信（聊天刷出“你获得了物品：智力之柳木手套…”等，背包大幅增加）。耗时约1分10秒取完并自动走回拍卖师，11:49拍卖行重新打开，继续自动上架（“FQ已上架 智力之猎户护腕 挂84s 买24s”），金币从707金59银94铜升到723金50银49铜。自动取信/自动买/自动扫货/自动上架全部由老ForeverQuant在电脑端助手配合下运行。
