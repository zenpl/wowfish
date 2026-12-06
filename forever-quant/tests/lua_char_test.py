"""角色分仓（Core.lua 的 ForeverQuantChar）：库存按角色分开，别的共用。"""
import lupa, os
src = open(os.path.join(os.path.dirname(__file__), '..', 'addon', 'ForeverQuant', 'Core.lua'), encoding='utf8').read()
i = src.index('ForeverQuantChar = {'); j = src.index('local ev = CreateFrame("Frame")', i)
L = lupa.LuaRuntime()
L.execute('GUID="Player-1-ROYAL"; function UnitGUID() return GUID end function UnitName() return (GUID:gsub("Player%-1%-","")) end function GetRealmName() return "" end; BAG={}; time=os.time; function print(...) end')
L.execute(src[i:j])
L.execute('ForeverQuantTradeInBags=function(h) return BAG[h.name] end')
L.execute('''ForeverQuantDB={charNow="Royal-",holdings={{name="a"},{name="b"},{name="mine"}},goods={on=true,budget=5,mats={x=true},lots={{id=1}},hoard={[12811]={want=66}}},known={k=1}}
local D,C=ForeverQuantDB,ForeverQuantChar
BAG.mine=true
C.Login()
assert(D.charNow=="Player-1-ROYAL" and #D.holdings==3)          -- 按名字记的不作数；第一次先算当前角色的
C.Command("new")
assert(D.charNow=="Player-1-ROYAL" and #D.holdings==1 and D.holdings[1].name=="mine")
assert(next(D.goods.hoard)==nil and #D.goods.lots==0 and D.goods.on==true and D.goods.mats.x)
assert(#D.chars["?"].holdings==2 and D.chars["?"].goods.hoard[12811].want==66 and D.known.k==1)
C.Command("new")                                                -- 再打一次不能把旧数据盖掉
assert(#D.chars["?"].holdings==2 and #D.holdings==1)
D.chars["?"].holdings[2].t=os.time()-600; D.chars["?"].holdings[1].t=os.time()-86400
C.Command("mine","1")
assert(#D.holdings==2 and D.holdings[1].name=="b" and #D.chars["?"].holdings==1)
table.insert(D.chars["?"].holdings, table.remove(D.holdings,1))
D.holdings[#D.holdings+1]={name="new"}
GUID="Player-1-MAIN"; C.Login()
assert(D.charNow=="Player-1-MAIN" and #D.holdings==0 and D.chars["?"] and #D.chars["Player-1-ROYAL"].holdings==2)
D.holdings[1]={name="fresh"}
D.goods.hoard[7078]={max=10000,want=100,got=3,cost=300}; D.goods.hoard[12811]={max=80000,want=10,got=1,cost=5}
D.goods.lots[1]={id=7078}
local g0=D.chars["?"].goods.hoard[12811].got or 0
C.Command("take")
assert(D.goods.hoard[7078].want==100 and D.goods.hoard[12811].max==80000 and D.goods.hoard[12811].got==g0+1 and #D.goods.lots==2)
D.goods.hoard[7078]=nil; D.goods.hoard[12811].want=66; table.remove(D.goods.lots,1)
assert(#D.holdings==3 and D.goods.hoard[12811].want==66 and D.chars["?"]==nil and #D.goods.lots==1)
C.Command("take")
GUID="Player-1-ROYAL"; C.Login()
assert(#D.holdings==2 and D.holdings[2].name=="new" and next(D.goods.hoard)==nil)
assert(#D.chars["Player-1-MAIN"].holdings==3)
GUID="Player-1-THIRD"; C.Login()
assert(#D.holdings==0 and D.goods.on==true)
C.Command("take","nobody"); assert(#D.holdings==0)
local who=D.charNames["Player-1-MAIN"]; local had=#D.chars["Player-1-MAIN"].holdings
C.Command("take",string.lower(who))
assert(had==3 and #D.holdings==3 and #D.chars["Player-1-MAIN"].holdings==0 and D.goods.hoard[12811].want==66)
assert(next(D.chars["Player-1-MAIN"].goods.hoard)==nil and D.chars["Player-1-MAIN"].goods.on==true)
C.Command()
''')
print('角色分仓：全部通过')
