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
3. 只做买卖的话，不需要配置听声钓鱼的钓鱼按键、自动拾取或音乐环境音。**若要用上游新版「去取信/自动取信走路」**：按键设置里把「与目标互动」绑到 `F10`（绑定名是 `INTERACTTARGET`），方向键保持默认的 `Up / Left / Right` 控制前进和转向；站在拍卖师跟前开着拍卖行执行 `/fq walk rec`，按上游步骤手动走到信箱并打开它录路线。不打算用走路就不用开 `/fq walk on`。
   - 本机实测发现 `SoftTargetInteract` 默认是 `1`（只对手柄启用），F10 会找不到信箱/拍卖师；而这个客户端把 `/console SoftTargetInteract 3` 拒绝了（提示只读或受保护）。插件现在会在 `/fq walk on` 和每次出发前自动检查：低于 `2` 就用 `C_CVar.SetCVar` 设为 `3`，并在聊天框说明；设置失败就不出发并提示去游戏「选项 → 控制」开启与目标互动/软目标。`/fq walk debug` 可查看当前值、位置朝向和 `softinteract`/`target` 状态。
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
