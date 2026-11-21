"""程序插件单独装（没有 ForeverQuantData）或只有仓库自带的示例数据时，插件要能加载、每个页签都能打开。
用法（在 forever-quant 目录下）： ../.venv/bin/python tests/lua_nodata_test.py"""
import sys

src = open("tests/lua_ledger_test.py", encoding="utf-8").read()
MARK = 'L.execute(open("addon/ForeverQuantData/Recommendations.lua"'
head = src[:src.index(MARK)]              # 借用账本测试搭好的假游戏环境
TABS = ("gear", "blue", "recipe", "ledger", "tod", "biz", "watch", "de", "fish")
ok = True
for label, data in (("没有数据插件", None), ("仓库自带的示例数据", "addon/ForeverQuantData/Recommendations.default.lua")):
    env = {}
    exec(head, env)
    L = env["L"]
    L.execute("GetRealZoneText = GetRealZoneText or function() return '测试区' end; GetSubZoneText = GetSubZoneText or function() return '' end")
    if data:
        L.execute(open(data, encoding="utf-8").read())
    try:
        L.execute(open("addon/ForeverQuant/Core.lua", encoding="utf-8").read())
        for t in TABS:
            L.execute("ForeverQuantDebugGo('%s')" % t)
        if env["L"].eval("ForeverQuantDebugBlue.Armor") is not None:
            L.execute("ForeverQuantDB.blueKind = 'armor'; ForeverQuantDebugGo('blue')")
        print("  通过  " + label + "：加载、逐个页签打开都不报错")
    except Exception as e:
        ok = False
        print("  失败  " + label + "： " + str(e)[:400])
print("全部通过" if ok else "有失败项")
sys.exit(0 if ok else 1)
