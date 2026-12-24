#!/usr/bin/env python3
"""统一的电脑端程序：钓鱼、分解、扫货（狙击买入）、上架、行情分析，一个程序全包。

所有功能都在游戏里开关，这里只管"看信号、按键"：
  左上角主信号块   品红 = 分解（隔几秒按一次）；蓝色 = 买入/上架（按一次）。颜色里带着该按哪个键。
  钓鱼请求块       黄色 = 请钓鱼。游戏里 /fq fish 开关。
  走路指令块       绿里带蓝 = 请按住前进 / 转向键，或按一次互动键（去信箱取信，游戏里 /fq walk）。块一灭就全部松开。
  状态块           绿 = 正常；红 = 背包满；橙 = 角色死亡。钓鱼时看不到它超过 8 秒 = 掉线/读条，停手。
  数据条           插件偶尔在信号块右边闪几秒的一条彩色格子 = 它在往电脑传数据（像素通道，见 wire.py），读到就存进行情分析的收件箱。
另外会顺带启动行情分析（~/forever-quant 的 python3 -m quant auto），游戏里扫描存盘后自动分析。

用法：./agent.sh            一直开着就行，Ctrl+C 退出。只在魔兽窗口处于前台时按键。
      ./agent.sh --cast-key 0 --interact-key F10     钓鱼用的两个键（默认就是这两个）
"""
import argparse
import os
import random
import subprocess
import sys
import time

import numpy as np

import fisher
import vision

KEYS = ["F8", "F7", "F6", "F5", "F11", "F12", "F9"]     # 和插件里的 DE_KEYS 顺序一致
FISHING_SUPPORTED = sys.platform != "win32"             # Windows 版只移植交易；听声钓鱼不在 Windows 上运行
log = fisher.log


def read_screen():
    """读左上角一小片，返回按键请求、钓鱼/走路/跟随/治疗信号与保护状态。"""
    out = {"press": None, "fish": False, "guard": None, "walk": 0, "heal": False, "heal_low": False, "chain_ready": False, "follow": False, "interact": False}
    try:
        x, y, w, h = vision.win_rect()
        img = vision.grab(x, y, 40, 170 if sys.platform == "darwin" else 130)      # macOS 窗口有标题栏，信号块靠下一点
    except (Exception, SystemExit):          # 游戏没开时找不到窗口，不能因此让常驻程序退出
        return out
    r, g, b = img[:, :, 0], img[:, :, 1], img[:, :, 2]
    for kind, hit in (("slow", (r > 243) & (b > 243) & (g < 225)), ("fast", (r < 12) & (b > 243) & (g < 225))):
        pos = vision.solid_block(hit)                    # 必须是一整块纯色方块，防止把风景认成信号
        if pos is None:
            continue
        block = g[pos[0]:pos[0] + 10, pos[1]:pos[1] + 10]
        if int(block.max()) - int(block.min()) > 6:
            continue
        idx = int(round(float(np.median(block)) / 30.0))
        if 1 <= idx <= len(KEYS):
            out["press"] = (KEYS[idx - 1], kind)
            break
    out["fish"] = vision.solid_block((r > 243) & (g > 243) & (b < 12)) is not None
    pos = vision.solid_block((r < 12) & (g > 243) & (b > 18) & (b < 222))          # 走路指令：蓝色通道 = 指令号 x 30
    if pos is not None:
        block = b[pos[0]:pos[0] + 10, pos[1]:pos[1] + 10]
        if int(block.max()) - int(block.min()) <= 6:
            idx = int(round(float(np.median(block)) / 30.0))
            out["walk"] = idx if 1 <= idx <= 7 else 0
    pos = vision.solid_block((r > 243) & (g > 190) & (g < 235) & (b < 20))     # 智能跟随·治疗请求：琥珀色纯块
    if pos is not None:
        block = g[pos[0]:pos[0] + 10, pos[1]:pos[1] + 10]
        if int(block.max()) - int(block.min()) <= 6:
            out["heal"] = True
    # 智能跟随·低血信号：插件把游戏保密血量曲线送进左上的 14x14 色块；低血=粉红。只看颜色，不读数值。
    out["heal_low"] = vision.solid_block((r > 200) & (g > 40) & (g < 200) & (b > 40) & (b < 200)
                                         & (r - g > 60) & (r - b > 60) & (abs(g - b) < 30)) is not None
    pos = vision.solid_block((r < 12) & (g > 243) & (b > 243))                  # 智能跟随·跟随请求：青色纯块
    if pos is not None:
        block = g[pos[0]:pos[0] + 10, pos[1]:pos[1] + 10]
        if int(block.max()) - int(block.min()) <= 6:
            out["follow"] = True
    pos = vision.solid_block((r < 12) & (g < 12) & (b > 243))                  # 自动交互（开箱/任务物品/采集）：纯蓝色块
    if pos is not None:
        block = b[pos[0]:pos[0] + 10, pos[1]:pos[1] + 10]
        if int(block.max()) - int(block.min()) <= 6:
            out["interact"] = True
    # 智能跟随·闪电链：左上 (0,108) 的 14x14 法力曲线色块；蓝量够=亮天蓝，低蓝=暗蓝（助手不按）。
    region = img[108:122, 0:14]
    if region.shape[0] == 14 and region.shape[1] == 14:
        rr, gg, bb = region[:, :, 0], region[:, :, 1], region[:, :, 2]
        chain_mask = (rr > 70) & (rr < 190) & (gg > 160) & (gg < 250) & (bb > 220)
        out["chain_ready"] = int(chain_mask.sum()) >= int(chain_mask.size * 0.8)
    for name, m in (("ok", (g > 243) & (r < 12) & (b < 12)), ("full", (r > 243) & (g < 12) & (b < 12)),
                    ("dead", (r > 243) & (g > 116) & (g < 140) & (b < 12))):
        if vision.solid_block(m) is not None:
            out["guard"] = name
            break
    return out


def tap_chord(kb, combo):
    """按组合键（如 SHIFT+F9）。按住/松开都在 finally，不会留下粘键。"""
    parts = [p.strip() for p in str(combo or "").split("+") if p.strip()]
    if not parts:
        return
    key = parts[-1]
    names = {"ctrl": "ctrl", "shift": "shift", "alt": "alt"} if sys.platform == "win32" else {
        "ctrl": "Control_L", "shift": "Shift_L", "alt": "Alt_L"}
    mods = [names.get(p.lower(), p) for p in parts[:-1]]
    try:
        for m in mods:
            kb.key_down(m)
        kb.tap(key)
    finally:
        for m in reversed(mods):
            kb.key_up(m)


class Walker:
    """去信箱取信的那段路：插件算好该往哪走，用色块说"按住哪个键"，这里只管按住 / 松开。
    色块一灭、窗口一失焦，立刻全部松开。Linux 用 XTEST，Windows 用 SendInput，都走 Keyboard 的按下/松开接口；macOS 不做。"""
    # 方向键：这个号的 A / D 是横移，转身是左右方向键（2026-11-19 实测 + 玩家确认）
    HOLD = {1: ("Up",), 2: ("Left",), 3: ("Right",), 4: ("Up", "Left"), 5: ("Up", "Right")}
    MAX_SEC = 240                                 # 插件自己 3 分钟就会停；这里再留一道，免得色块卡住时一直按着

    def __init__(self, kb, interact_key):
        self.kb, self.interact, self.down, self.last, self.since, self.locked = kb, interact_key, set(), 0, None, False

    def _send(self, key, press):
        if press:
            self.kb.key_down(key)
        else:
            self.kb.key_up(key)

    def release_all(self):
        for k in list(self.down):
            self._send(k, False)
        self.down.clear()

    def clear_stuck(self, hold=0.03):
        """把方向键各点一下（按下 30 毫秒再松开）。2026-12-06 角色原地向左转了几个小时：最后一段指令是 左 → 右 → 结束，
        松开键的那一下游戏没收到（窗口失焦时松开、或者按下松开挨得太近被吞了），游戏里就一直当左键按着，而我们这边以为早松了。
        再点一下，游戏就会收到一次完整的按下和松开。每段路走完、窗口重新回到前台时都做一次；多走的那一点点可以忽略。"""
        for k in ("Left", "Right", "Up"):
            self._send(k, True)
            time.sleep(hold)
            self._send(k, False)
            time.sleep(0.03)

    def apply(self, cmd):
        """cmd：0 = 没有指令。返回 True 表示这一轮归走路管（主循环别的事先不做）。"""
        if sys.platform == "darwin":
            return False
        if not cmd:
            if self.down or self.since:
                self.release_all()
                if self.since:
                    if getattr(self, "seen", ""):
                        log("走路指令序列" + self.seen)
                        self.seen = ""
                    log(f"走路指令结束，按键已松开（这一段 {time.time() - self.since:.0f} 秒）")
                    time.sleep(0.05)
                    self.clear_stuck()
            self.last, self.since, self.locked = 0, None, False
            return False
        if self.since is None:
            self.since = time.time()
            log("收到走路指令（去信箱取信 / 回拍卖师）")
        if self.locked or time.time() - self.since > self.MAX_SEC:
            if not self.locked:
                self.locked = True
                self.release_all()
                log("走路指令亮了超过 4 分钟，不正常：松开按键，等它灭了再说")
            return True
        if cmd != self.last:                      # 行车记录：指令每变一次记一笔，走错了拿它和插件那边的记录对
            self.seen = getattr(self, "seen", "") + f" {time.time() - self.since:.1f}:{cmd}"
            if len(self.seen) > 160:
                log("走路指令序列" + self.seen)
                self.seen = ""
        if cmd == 7:                              # 插件的看门狗：没在走路，人却一直在转——把方向键各点一下
            if self.last != 7:
                self.release_all()
                self.clear_stuck(0.15)
                log("插件报告角色在原地转：方向键各点了一下")
            self.last = cmd
            return True
        want = set(self.HOLD.get(cmd, ()))
        for k in self.down - want:
            self._send(k, False)
        for k in want - self.down:
            self._send(k, True)
        self.down = want
        if cmd == 6 and self.last != 6:           # 互动键：色块每亮一次按一下
            self.kb.tap(self.interact)
        self.last = cmd
        return True


class Analysis:
    """行情分析子进程（forever-quant 的 quant auto）。挂了会自动重启。"""

    def __init__(self, enabled):
        here = os.path.dirname(os.path.abspath(__file__))
        self.dir = os.path.join(here, "forever-quant")              # 仓库里自带的那份；老的装法放在 ~/forever-quant
        if not os.path.isdir(self.dir):
            self.dir = os.path.expanduser("~/forever-quant")
        self.enabled = enabled and os.path.isdir(self.dir)
        self.proc, self.next_try = None, 0
        self.log_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "logs", "analysis.log")

    def tick(self):
        if not self.enabled or (self.proc and self.proc.poll() is None) or time.time() < self.next_try:
            return
        self.next_try = time.time() + 30
        out = open(self.log_path, "a", encoding="utf-8")
        env = dict(os.environ, PYTHONUTF8="1", PYTHONIOENCODING="utf-8")
        try:
            self.proc = subprocess.Popen([sys.executable, "-u", "-m", "quant", "auto"], cwd=self.dir,
                                         stdout=out, stderr=subprocess.STDOUT, env=env)
        finally:
            out.close()                              # 子进程已继承写端；父进程不用一直握着
        log(f"行情分析已启动（输出在 {self.log_path}）")

    def stop(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()


class Fishing:
    """听声钓鱼，每次调用 step() 钓一竿。"""

    def __init__(self, kb, args):
        self.kb, self.args, self.meter = kb, args, None
        self.casts = self.bites = self.misses = 0
        self.started = None
        self.missing_since = None
        self.next_break = time.time() + random.uniform(8, 20) * 60

    def begin(self):
        if self.meter is None:
            self.meter = fisher.AudioMeter(fisher.default_sink_name())
        self.casts = self.bites = self.misses = 0
        self.started = time.time()
        self.next_break = time.time() + random.uniform(8, 20) * 60
        log(f"开始钓鱼：抛竿={self.args.cast_key} 互动={self.args.interact_key}")

    def end(self, why):
        if self.started:
            mins = (time.time() - self.started) / 60
            log(f"钓鱼结束（{why}）：{mins:.0f} 分钟，{self.casts} 竿，咬钩 {self.bites} 次"
                + (f"，平均每小时 {self.bites / mins * 60:.0f} 条" if mins >= 1 else ""))
        self.started = None

    def blocked(self, scr):
        """返回不能钓的原因，可以钓返回 None。"""
        if scr["guard"] == "full":
            return "背包满了"
        if scr["guard"] == "dead":
            return "角色死亡"
        if scr["guard"] is None:
            self.missing_since = self.missing_since or time.time()
            if time.time() - self.missing_since > 8:
                return "看不到状态块（掉线、读条或回到了登录界面）"
            return "wait"
        self.missing_since = None
        return None

    def poll(self):
        """等咬钩的时候约每半秒被问一次：顺手处理动作键信号（在线心跳、扔垃圾鱼），再回答"还要不要钓"。
        以前等咬钩时不看这个信号，一竿最长 30 秒，心跳只亮 3 秒，基本都错过，游戏里就显示"没连上"。"""
        scr = read_screen()
        p = scr["press"]
        if p and p[1] == "fast" and time.time() - getattr(self, "last_fast", 0) > 1.5:
            self.kb.tap(p[0])
            self.last_fast = time.time()
        return not scr["fish"]

    def step(self):
        a = self.args
        if time.time() > self.next_break:
            rest = random.uniform(20, 90)
            log(f"休息 {rest:.0f} 秒")
            time.sleep(rest)
            self.next_break = time.time() + random.uniform(8, 20) * 60
            return
        self.casts += 1
        log(f"第 {self.casts} 竿（已钓 {self.bites}）")
        self.kb.tap(a.cast_key)
        if fisher.wait_bite(self.meter, self.kb, a, should_stop=self.poll):
            self.bites += 1
            self.misses = 0
            time.sleep(random.uniform(0.25, 0.75))
            self.kb.tap(a.interact_key)
            time.sleep(random.uniform(1.2, 2.8))
        else:
            self.misses += 1
            log("  没等到咬钩，重抛")
            time.sleep(random.uniform(0.5, 1.5))
            if self.misses >= 8:
                log("  连续 8 竿没咬钩，歇 60 秒。检查站位、声音、鱼竿。")
                time.sleep(60)
                self.misses = 0


def main():
    ap = argparse.ArgumentParser(description="WoW 助手：钓鱼 / 分解 / 买入 / 上架 / 行情分析，一个程序")
    ap.add_argument("--cast-key", default="0", help="钓鱼技能的按键 (默认 0)")
    ap.add_argument("--interact-key", default="F10", help="'与目标互动'的按键 (默认 F10)")
    ap.add_argument("--heal-key", default="SHIFT+F9", help="安全治疗按钮的按键，必须和插件绑定一致 (默认 SHIFT+F9)")
    ap.add_argument("--follow-key", default="SHIFT+F8", help="插件 /follow 宏的按键，必须和插件绑定一致 (默认 SHIFT+F8)")
    ap.add_argument("--follow-interact-key", default="SHIFT+F10", help="智能跟随自动交互键（与插件的 SHIFT-F10 一致）")
    ap.add_argument("--chain-key", default="SHIFT+F7", help="自动闪电链安全按钮的按键，必须和插件绑定一致 (默认 SHIFT+F7)")
    ap.add_argument("--de-interval", type=float, default=4.6, help="自动分解两次按键的平均间隔秒数 (默认 4.6)")
    ap.add_argument("--no-analysis", action="store_true", help="不启动行情分析")
    ap.add_argument("--no-fishing", action="store_true", help="不处理钓鱼信号（Windows 默认）")
    ap.add_argument("--ratio", type=float, default=3.0)
    mac = sys.platform == "darwin"      # macOS 经 BlackHole 采到的音量量纲小得多；60/300 是独立钓鱼脚本在真机上校出来的
    ap.add_argument("--min-rms", type=float, default=60 if mac else 700)
    ap.add_argument("--max-rms", type=float, default=300 if mac else 1800)
    ap.add_argument("--hits", type=int, default=2)
    ap.add_argument("--settle", type=float, default=2.5)
    ap.add_argument("--timeout", type=float, default=30)
    ap.add_argument("--debug", action="store_true")
    args = ap.parse_args()

    log_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "logs")
    os.makedirs(log_dir, exist_ok=True)
    fisher.LOG_FILE = open(os.path.join(log_dir, time.strftime("agent-%Y%m%d.log")), "a", encoding="utf-8")
    fisher.LOG_FILE.write(f"\n===== {time.strftime('%Y-%m-%d %H:%M:%S')} 启动 =====\n")

    kb = fisher.Keyboard()
    fishing_enabled = FISHING_SUPPORTED and not args.no_fishing
    fishing = Fishing(kb, args) if fishing_enabled else None
    walker = Walker(kb, args.interact_key)
    analysis = Analysis(not args.no_analysis)
    if sys.platform != "darwin" and os.path.isdir(analysis.dir):
        # 像素通道：插件把扫到的行情画成数据条，这里读走，不用等重载界面。单独一个线程。
        # Linux 直接读 X11 窗口内容；Windows 只在魔兽处于前台时用 GDI 截屏（见 wire.Reader.grab）。
        import wire
        wire.Reader(os.path.join(analysis.dir, "data", "wire"), log).start()
    log("agent 已启动：分解 / 买入 / 上架 / 走路 / 跟随治疗请求 / 行情分析已就绪。Ctrl+C 退出。")
    if sys.platform == "win32":
        log("Windows 交易端：未移植听声钓鱼，游戏里请勿开启「自动钓鱼」。")
    elif not fishing_enabled:
        log("已加 --no-fishing：忽略游戏里的钓鱼请求。")
    de_active, de_presses, fast_total, fish_on, fish_block_said, heal_active, follow_active, interact_active, interact_total, chain_active, chain_total = False, 0, 0, False, None, False, False, False, 0, False, 0
    try:
        while True:
            analysis.tick()
            if not kb.wow_focused():
                if walker.down or walker.since:
                    walker.lost_focus = True     # 走到一半窗口没了：这时发的"松开"游戏收不到，回来要补一次
                walker.release_all()             # 窗口不在前台：走到一半也立刻松开
                time.sleep(0.5)
                continue
            if getattr(walker, "lost_focus", False):
                walker.lost_focus = False
                walker.clear_stuck()
                log("窗口回到前台：上次走到一半失焦，方向键各点了一下，防止游戏里还当它按着")
            scr = read_screen()

            # 0) 走路（去信箱取信）：按住插件说的键，别的先不管；指令变得快，所以这一段查得勤
            if walker.apply(scr["walk"]):
                time.sleep(0.02)
                continue

            # 0.4) 智能跟随的跟随请求：按 follow_key（默认 Shift+F8）执行插件生成的 /follow 宏（直调 FollowUnit 被拦）
            if scr.get("follow"):
                if not follow_active:
                    tap_chord(kb, args.follow_key)
                    follow_active = True
                    log(f"收到智能跟随请求：已按 {args.follow_key}（/follow 宏）")
                t0 = time.time()
                while time.time() - t0 < 2.0:
                    if not read_screen().get("follow"):
                        break
                    time.sleep(0.03)
                continue
            follow_active = False

            # 0.45) 智能跟随的自动交互：按 follow_interact_key（默认 SHIFT+F10）使用游戏内置的“与目标互动”
            if scr.get("interact"):
                if not interact_active:
                    tap_chord(kb, args.follow_interact_key)
                    interact_active = True
                    interact_total += 1
                    if interact_total == 1 or interact_total % 20 == 0:
                        log(f"收到自动交互请求：已按 {args.follow_interact_key} 共 {interact_total} 次")
                t0 = time.time()
                while time.time() - t0 < 2.0:
                    if not read_screen().get("interact"):
                        break
                    time.sleep(0.03)
                continue
            interact_active = False

            # 0.5) 智能跟随的低血信号：色块由游戏安全曲线按血量变成粉红时才按；变绿/隐藏后可再按
            if scr.get("heal_low"):
                if not heal_active:
                    tap_chord(kb, args.heal_key)
                    heal_active = True
                    log(f"收到低血颜色信号：已按 {args.heal_key}（安全施法按钮）")
                t0 = time.time()
                while time.time() - t0 < 2.0:
                    if not read_screen().get("heal_low"):
                        break
                    time.sleep(0.03)
                continue
            heal_active = False

            # 0.6) 智能跟随的蓝量充足信号：灭掉暗蓝/绿色后，每段亮天蓝脉冲只按一次安全按钮
            if scr.get("chain_ready"):
                if not chain_active:
                    tap_chord(kb, args.chain_key)
                    chain_active = True
                    chain_total += 1
                    if chain_total == 1 or chain_total % 20 == 0:
                        log(f"收到蓝量充足信号：已按 {args.chain_key} 补闪电链（第 {chain_total} 次）")
                t0 = time.time()
                while time.time() - t0 < 2.0:
                    if not read_screen().get("chain_ready"):
                        break
                    time.sleep(0.03)
                continue
            chain_active = False

            # 1) 买入 / 上架：按一次，等信号消失
            if scr["press"] and scr["press"][1] == "fast":
                key = scr["press"][0]
                kb.tap(key)                      # 买入要抢时间：看到信号就按，不另外等
                fast_total += 1
                # 这个键也是每分钟一次的在线心跳，所以不逐条记日志，只在第一次和每 30 次报一下
                if fast_total == 1 or fast_total % 30 == 0:
                    log(f"动作键 {key} 已按 {fast_total} 次（买入 / 上架 / 在线心跳共用）")
                t0 = time.time()
                while time.time() - t0 < 3:
                    p = read_screen()["press"]
                    if not p or p[1] != "fast":
                        break
                    time.sleep(0.05)
                continue

            # 2) 分解：信号亮着就隔几秒按一次
            if scr["press"]:
                key = scr["press"][0]
                if not de_active:
                    de_active, de_presses = True, 0
                    log(f"收到分解信号，开始按 {key}")
                    time.sleep(random.uniform(0.6, 1.2))
                    continue
                kb.tap(key)
                de_presses += 1
                if de_presses % 10 == 0:
                    log(f"分解已按 {de_presses} 次")
                time.sleep(max(3.8, random.gauss(args.de_interval, 0.35)))
                continue
            if de_active:
                de_active = False
                log(f"分解信号消失，停止。这一轮按了 {de_presses} 次")

            # 3) 钓鱼（Windows 交易端不处理；Linux/macOS 保留原功能）
            if fishing_enabled and scr["fish"]:
                if not fish_on:
                    fish_on, fish_block_said = True, None
                    fishing.begin()
                why = fishing.blocked(scr)
                if why == "wait":
                    time.sleep(1)
                elif why:
                    if fish_block_said != why:
                        fish_block_said = why
                        log(f"钓鱼暂停：{why}")
                    time.sleep(2)
                else:
                    fish_block_said = None
                    fishing.step()
                continue
            if fish_on:
                fish_on = False
                fishing.end("游戏里关掉了")
            time.sleep(0.1)
    except KeyboardInterrupt:
        print()
        if fish_on and fishing:
            fishing.end("手动退出")
        log("已退出")
    finally:
        walker.release_all()
        analysis.stop()
        if fishing and fishing.meter:
            fishing.meter.close()


if __name__ == "__main__":
    main()
