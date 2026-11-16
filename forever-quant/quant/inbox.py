"""像素通道的收件箱：游戏插件不等重载、直接画在屏幕上送出来的消息（传输见 ~/wow-fisher/wire.py），agent 读到后存成
data/wire/ 下的一个个文件，这里按类型分发给各自的处理函数。

新加一种消息只要两步，传输不用动：
  游戏里   ForeverQuantWire.Send("类型", 正文)
  这里     @handler("类型")
           def _(db, cfg, msg): ...        # msg.body 正文，msg.seq 流水号，msg.sent_at 游戏里的发送时间；返回一句话说明做了什么

处理完的文件删掉；没人认领的类型留在原地（等以后有人登记），处理函数出错的改名成 .bad 留着查。
"""
import time
from pathlib import Path

INBOX = Path(__file__).resolve().parent.parent / "data" / "wire"
HANDLERS = {}


class Message:
    """文件第一行是 "类型|流水号|发送时间"，后面是正文。"""

    def __init__(self, text):
        head, _, self.body = text.partition("\n")
        f = head.split("|")
        self.kind = f[0]
        self.seq = int(f[1]) if len(f) > 1 and f[1].isdigit() else 0
        self.sent_at = int(f[2]) if len(f) > 2 and f[2].isdigit() else 0


def handler(kind):
    def reg(fn):
        HANDLERS[kind] = fn
        return fn
    return reg


def process(db, cfg, inbox=INBOX):
    """处理收件箱里现有的文件。返回 [(类型, 处理函数说的那句话)]。"""
    out = []
    box = Path(inbox)
    for p in sorted(box.glob("*.txt")) if box.is_dir() else []:
        msg = Message(p.read_text(encoding="utf-8", errors="replace"))
        fn = HANDLERS.get(msg.kind)
        if not fn:
            continue
        try:
            out.append((msg.kind, fn(db, cfg, msg)))
            p.unlink()
        except Exception as e:
            p.rename(p.with_suffix(".bad"))
            out.append((msg.kind, f"处理出错，文件留作 {p.with_suffix('.bad').name}：{e}"))
    return out


@handler("TEST")
def _test(db, cfg, msg):
    lag = int(time.time()) - msg.sent_at if msg.sent_at else None
    return f"测试消息 #{msg.seq} 收到，{len(msg.body.encode())} 字节" + (f"，从游戏里发出到这里处理 {lag} 秒" if lag is not None else "")
