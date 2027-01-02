"""Normalization must expand, never rewrite: numbers, signs, negation and
relations survive; nothing is dropped unless citations are explicitly enabled."""

from __future__ import annotations

import re

import pytest

from lectern.config import PROJECT_ROOT
from lectern.normalize import normalize

OPTS = {"unicode_cleanup": True, "hyphenation": True, "greek": True, "math_symbols": True, "units": True,
        "scientific_notation": True, "abbreviations": True, "citations": False, "pronunciations": True}
DICT = PROJECT_ROOT / "config/pronunciations.toml"


def n(text, **over):
    return normalize(text, {**OPTS, **over}, DICT)


@pytest.mark.parametrize("src, expected", [
    ("Neurons fired at 40 Hz (p < 0.05).", "Neurons fired at 40 Hz (p less than 0.05)."),
    ("p<0.001", "p less than 0.001"),
    ("a learning rate of 3 × 10^-4", "a learning rate of 3 times 10 to the minus 4"),
    ("a learning rate of 3×10⁻⁴", "a learning rate of 3 times 10 to the minus 4"),
    ("lr = 1e-3", "lr equals 1 times 10 to the minus 3"),
    ("dendrites 5 μm apart", "dendrites 5 micrometers apart"),
    ("a 1 µm bead", "a 1 micrometer bead"),
    ("at 37 °C", "at 37 degrees Celsius"),
    ("α-synuclein and θ oscillations", "alpha-synuclein and theta oscillations"),
    ("ΔF/F increased", "Delta F/F increased"),
    ("x ≤ y and y ≥ z", "x less than or equal to y and y greater than or equal to z"),
    ("12 ± 3 ms", "12 plus or minus 3 ms"),
    ("a gain of −3 dB", "a gain of minus 3 dB"),
    ("bins of 10–20 ms", "bins of 10 to 20 ms"),
    ("R² = 0.91", "R squared equals 0.91"),
    ("as shown in Fig. 3B", "as shown in Figure 3B"),
    ("see Eq. (4)", "see Equation (4)"),
    ("Smith et al. (2020) showed", "Smith et al (2020) showed"),
    ("models, e.g., PPO and SAC", "models, for example, P P O and SAC"),
    ("electro- physiology", "electro-physiology"),
    ("pre- and post-synaptic", "pre- and post-synaptic"),
    ("ﬁring rates", "firing rates"),
    ("soft­hyphen", "softhyphen"),
    ("We used MuJoCo for GABAergic models", "We used Mu-Jo-Co for gabba-ergic models"),
])
def test_rules(src, expected):
    assert n(src) == expected


@pytest.mark.parametrize("src, expected", [
    # a hyphen between two numbers is a range when one of them has a sign or a unit
    ("between 20%-30% of cells", "between 20% to 30% of cells"),
    ("a 2-3% rise, or 1.5%-2.5%", "a 2 to 3% rise, or 1.5% to 2.5%"),
    ("20%–30% of cells", "20% to 30% of cells"),
    ("at 10 °C-20 °C, or 10-20°C", "at 10 degrees Celsius to 20 degrees Celsius, or 10 to 20 degrees Celsius"),
    ("turned by 45°-90°", "turned by 45 degrees to 90 degrees"),
    ("5 μm-10 μm apart", "5 micrometers to 10 micrometers apart"),
    ("costs $20-$30, €5-€10 or $1,200-1,500", "costs $20 to $30, €5 to €10 or $1,200 to 1,500"),
    ("20€-30€ and US$5-US$10", "20€ to 30€ and US$5 to US$10"),
    # of numbers below zero too
    ("from -10%-5%", "from minus 10% to 5%"),
    ("between -10°C--5°C", "between minus 10 degrees Celsius to minus 5 degrees Celsius"),
    ("(efficiency = 20%-30%)", "(efficiency equals 20% to 30%)"),
])
def test_ranges_with_a_hyphen(src, expected):
    assert n(src) == expected


@pytest.mark.parametrize("src, expected", [
    ("between -10 and 5, or -3%", "between minus 10 and 5, or minus 3%"),
    ("5 - 3 = 2", "5 - 3 equals 2"),
    ("5-3 = 2", "5-3 equals 2"),
    ("x − 3%", "x minus 3%"),
    ("on 2020-10-05, in 2019-2020, 10-20-2020", "on 2020-10-05, in 2019-2020, 10-20-2020"),
    ("pp. 20-30, pages 110-120, Figs. 3-5", "pp. 20-30, pages 110-120, Figures 3-5"),
    ("call 555-1234 or +1-858-555-0123", "call 555-1234 or +1-858-555-0123"),
    ("10-20 Hz in a 5-10-year plan", "10-20 Hz in a 5-10-year plan"),
    ("SARS-CoV-2, GPT-4, COVID-19 and IL-6", "SARS-CoV-2, GPT-4, COVID-19 and IL-6"),
    ("lr = 1e-3", "lr equals 1 times 10 to the minus 3"),
])
def test_hyphens_that_are_no_range(src, expected):
    assert n(src) == expected


@pytest.mark.parametrize("src, expected", [
    ("8%-3%=5%", "8%minus 3%=5%"), ("margin = 8%-3%", "margin equals 8%minus 3%"),
    ("10%+8%-3%", "10%+8%minus 3%"), ("30%-10%-5%", "30%minus 10%minus 5%"),
])
def test_a_formula_of_percentages_keeps_its_minus(src, expected):
    assert n(src) == expected


def test_negation_and_numbers_preserved():
    src = "Inhibition did not increase firing (n = 12, 3.5% of cells; ~40 trials)."
    out = n(src)
    assert "not increase" in out
    for number in ("12", "3.5%", "40"):
        assert number in out
    assert "approximately 40" in out


def test_no_words_dropped_without_citations():
    src = "Grid cells (Hafting et al., 2005) tile space [12]."
    out = n(src)
    words = set(re.findall(r"[A-Za-z]+", src)) - {"al"}
    assert words <= set(re.findall(r"[A-Za-z]+", out))


def test_citations_only_when_enabled():
    src = "Grid cells (Hafting et al., 2005; Moser and Moser, 2008) tile space [12, 14–16]."
    assert n(src, citations=True) == "Grid cells tile space."
    # parentheticals that are not citations are kept
    keep = "Firing rates (in Hz, 2005 trials) rose."
    assert n(keep, citations=True) == keep


def test_plain_text_unchanged():
    src = "Reinforcement learning agents explored the environment."
    assert n(src) == src


@pytest.mark.parametrize("src, expected", [
    ("误差±3", "误差正负3"),
    ("α波", "α波"),
    ("水温是37°C。", "水温是37摄氏度。"),
    ("水温是37 °C的时候，也就是37℃。", "水温是37 摄氏度的时候，也就是37摄氏度。"),
    ("华氏100°F，转动30°。", "华氏100华氏度，转动30度。"),
    ("每周读10–20小时", "每周读10到20小时"),
    ("大约占全部的10%–20%，白天气温20°C~25°C", "大约占全部的10%到20%，白天气温20摄氏度到25摄氏度"),
    ("当5≤x时", "当5小于等于x时"),
    ("只有当x ≥ 5并且y≠3时", "只有当x 大于等于 5并且y不等于3时"),
    ("圆周率π≈3.14", "圆周率π约等于3.14"),
    ("面积＝3×4，再÷2", "面积等于3乘以4，再除以2"),
    ("当n = 12时，从A→B，趋于∞", "当n 等于 12时，从A到B，趋于无穷大"),
    ("结果显著（p<0.05）", "结果显著（p小于0.05）"),
    # a minus is a sign where nothing stands before it, else a subtraction
    ("气温是−3度", "气温是负3度"),
    ("夜间最低温度（−3 °C，-5 °C）", "夜间最低温度（负3 摄氏度，负5 摄氏度）"),
    ("算式5−3和x − 1，利润＝收入−成本", "算式5减3和x 减 1，利润等于收入减成本"),
    # what has no set reading in the list stays as it is written
    ("结果大约是3×10^-4，也就是3e-4", "结果大约是3乘以10^-4，也就是3e-4"),
    ("有的书上写作10⁻⁴或10^−4，面积是5 m²", "有的书上写作10⁻⁴或10^−4，面积是5 m²"),
    ("神经元间距5 μm，电阻3 kΩ，见图Fig. 3，等等 e.g. 如此", "神经元间距5 μm，电阻3 kΩ，见图Fig. 3，等等 e.g. 如此"),
    ("歼-20和2019-2020年", "歼-20和2019-2020年"),
    ("他住在××路", "他住在××路"),
    # a range below zero, and signs after a word
    ("气温−5～−3°C，夜里-10～-5度，从2～-1度", "气温负5到负3摄氏度，夜里负10到负5度，从2到负1度"),
    ("温度降到-5度，最低为-10度", "温度降到负5度，最低为负10度"),
    ("极限是−∞，也就是-∞", "极限是负无穷大，也就是负无穷大"),
    # after a word the hyphen of a range is a minus only when the range is of something that can be below zero
    ("歼-20～30架，见图-3～5，第-1～3层，周一-3～5点", "歼-20到30架，见图-3到5，第-1到3层，周一-3到5点"),
    ("误差-5%～3%，电位-70～30 mV，水温-2～4℃，湖面-3.5～0.5度", "误差负5%到3%，电位负70到30 mV，水温负2到4摄氏度，湖面负3.5到0.5度"),
    ("冷库-5°C～3，下午-3～5点", "冷库负5摄氏度到3，下午-3到5点"),
    ("夜里-10～5，白天0～8，山顶-20～3，昨晚 -4～2", "夜里负10到5，白天0到8，山顶负20到3，昨晚 负4到2"),
    ("气温在-10～5之间，误差在-5～5以内，得分从-3～3，最低-10～5", "气温在负10到5之间，误差在负5到5以内，得分从负3到3，最低负10到5"),
    ("温度自-5～5，误差约-5～5，最高 -4～2", "温度自负5到5，误差约负5到5，最高 负4到2"),
    ("现在-3～5点，从-3～5月，合约-20～30手", "现在-3到5点，从-3到5月，合约-20到30手"),
    # × is a times sign beside a number, a letter or a bracket, and between measures or Chinese numerals, else it is as
    # written: a cross, or a name left out
    ("长×宽×高，某×先生，答错画×", "长乘以宽乘以高，某×先生，答错画×"),
    ("面积等于长 × 宽，两×三，速度×时间，底×高÷二", "面积等于长 乘以 宽，两乘以三，速度乘以时间，底乘以高除以二"),
    ("他住在十×路，张×三，高×先生", "他住在十×路，张×三，高×先生"),
    ("房间是三米×四米，两米×三米×一米的箱子", "房间是三米乘以四米，两米乘以三米乘以一米的箱子"),
    ("三十厘米 × 四十厘米，一点五米×两米，3米×四米", "三十厘米 乘以 四十厘米，一点五米乘以两米，3米乘以四米"),
    ("十里×村，毫米×某，打了三个×两个√", "十里×村，毫米×某，打了三个×两个√"),
    ("面积是3×高，体积是(甲)×2，写作a×b", "面积是3乘以高，体积是(甲)乘以2，写作a乘以b"),
    # a hyphen between two numbers with a sign or a unit is a range
    ("大约20%-30%，也可能是5-10%", "大约20%到30%，也可能是5到10%"),
    ("气温10°C-20°C，水深3-5米，长10米-20米", "气温10摄氏度到20摄氏度，水深3到5米，长10米到20米"),
    ("票价20-30元，奖金20万-30万元，定价¥20-¥30", "票价20到30元，奖金20万到30万元，定价¥20到¥30"),
    ("夜里-10-5度，山上-10--5度，10度～20度", "夜里负10到5度，山上负10到负5度，10度到20度"),
    ("利润率：8%-3%=5%，利润率＝8%-3%", "利润率：8%-3%等于5%，利润率等于8%-3%"),
    ("2026-01-05，2019-2020年，第20-30页，电话010-12345678", "2026-01-05，2019-2020年，第20-30页，电话010-12345678"),
    ("周一3-5点，2019-2020年度，3-5人", "周一3-5点，2019-2020年度，3-5人"),
    # one number below zero, right after a word
    ("气温在-3度左右，最低-3度", "气温在负3度左右，最低负3度"),
    ("同比-5%，噪声-3分贝，海拔-3米，电位-70 mV", "同比负5%，噪声负3分贝，海拔负3米，电位负70 mV"),
    ("最低-3，最高-1.5。气温-3到5度", "最低负3，最高负1.5。气温负3到5度"),
    ("歼-20，东风-41，神舟-5号，图-3", "歼-20，东风-41，神舟-5号，图-3"),
    ("从-3号，现在-3点，在-3楼，宽-3米", "从-3号，现在-3点，在-3楼，宽-3米"),
    # a short line of numbers
    ("3.5–4.5米", "3.5到4.5米"),
    ("12 ± 3 度，10 20 30", "12 正负 3 度，10 20 30"),
    ("长3–5 cm", "长3到5 cm"),
])
def test_chinese_text_gets_chinese_readings(src, expected):
    out = n(src)
    assert out == expected
    assert set(re.findall(r"[A-Za-z]", out)) <= set(re.findall(r"[A-Za-z]", src))


def test_what_counts_as_chinese_text():
    """At least half of the Han characters and words are Han. Numbers are in no language."""
    assert n("Beijing (北京) rose by 12 ± 3 °C.") == "Beijing (北京) rose by 12 plus or minus 3 degrees Celsius."
    assert n("误差 ab ±3") == "误差 ab 正负3"                          # 2 of 4
    assert n("误差 ab cd ±3") == "误差 ab cd 正负3"                    # 2 of 4: the number doesn't count
    assert n("误差 ab cd ef ±3") == "误差 ab cd ef plus or minus 3"    # 2 of 5
    assert n("±3 °C") == "plus or minus 3 degrees Celsius"
    assert n("気温は±3 です。水温は低い。") == "気温は plus or minus 3 です。水温は低い。"   # Japanese isn't Chinese
    assert n("他买了优の良品，误差±3") == "他买了优の良品，误差正负3"                  # a brand's one kana changes nothing
    assert normalize("±3 °C", OPTS, DICT, chinese=True) == "正负3 摄氏度"   # a piece of a Chinese paragraph


def test_chinese_readings_follow_the_same_switches():
    assert n("误差±3°C", math_symbols=False) == "误差±3摄氏度"
    assert n("误差±3°C", units=False) == "误差正负3°C"


def test_the_pronunciation_list_still_applies_to_chinese_text():
    assert n("我们使用 PyTorch 训练模型") == "我们使用 Pie-Torch 训练模型"
