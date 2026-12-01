"""quant/profdb.py：从 DungeonsForeverProf 的数据里接出 配方物品 -> 专业等级。"""
import unittest
from quant import profdb

RECIPES = """    recipes = {
      [17573] = {
        green = 320,
        learnedAt = 285,
        spellID = 17573,
      },
      [17574] = {
        learnedAt = 290,
      },
"""
SOURCES = """    drops = {
      [13493] = {
        { teachingItemID = 999 },
      },
    },
    learningRoutes = {
      [17573] = {
        routes = {
          { kind = "item", routeKey = "item:13493", teachingItemID = 13493 },
        },
      },
    },
    vendorOffers = {
    },
"""


class ProfDbTest(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(profdb.learned_at(RECIPES), {17573: 285, 17574: 290})
        self.assertEqual(profdb.teaching_items(SOURCES), {13493: 17573})

    def test_missing_addon_gives_empty(self):
        self.assertEqual(profdb.recipe_skill({"addon": {"addons_dir": "/nonexistent/AddOns"}}), {})
