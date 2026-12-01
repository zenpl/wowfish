"""配方要求的专业等级：从 DungeonsForeverProf 插件的数据里读（玩家 2026-12-01 提醒的：别的插件里有数据）。
  Data/Recipes/<专业>.lua   法术号 -> learnedAt（学这个配方要的专业等级）
  Data/Sources.lua          learningRoutes：法术号 -> teachingItemID（教这个法术的配方物品）
两张表一接就是 {配方物品号: 专业等级}。文件读不到就返回空表，调用方退回按价格猜。"""
import os
import re
from pathlib import Path

_BLOCK = re.compile(r"^      \[(\d+)\] = \{")


def _dir(cfg):
    return Path(os.path.expanduser(cfg["addon"]["addons_dir"])) / "DungeonsForeverProf" / "Data"


def learned_at(text):
    """一个专业文件 -> {法术号: learnedAt}。"""
    out, cur = {}, None
    for line in text.splitlines():
        m = _BLOCK.match(line)
        if m:
            cur = int(m.group(1))
            continue
        m = re.match(r"^        learnedAt = (\d+)", line)
        if m and cur:
            out[cur] = int(m.group(1))
    return out


def teaching_items(text):
    """Sources.lua -> {配方物品号: 法术号}。只认 learningRoutes 那一段里 kind = "item" 的路线。"""
    out, cur = {}, None
    start = text.find("    learningRoutes = {")
    if start < 0:
        return out
    end = text.find("\n    },\n", start)
    for line in text[start:end if end > 0 else None].splitlines():
        m = _BLOCK.match(line)
        if m:
            cur = int(m.group(1))
            continue
        if cur:
            for iid in re.findall(r"teachingItemID = (\d+)", line):
                out[int(iid)] = cur
    return out


def recipe_skill(cfg):
    """{配方物品号: 要的专业等级}。"""
    d = _dir(cfg)
    try:
        teach = teaching_items((d / "Sources.lua").read_text(encoding="utf-8", errors="ignore"))
        skill = {}
        for p in sorted((d / "Recipes").glob("*.lua")):
            if p.name != "Index.lua":
                skill.update(learned_at(p.read_text(encoding="utf-8", errors="ignore")))
    except OSError:
        return {}
    return {iid: skill[sp] for iid, sp in teach.items() if sp in skill}
