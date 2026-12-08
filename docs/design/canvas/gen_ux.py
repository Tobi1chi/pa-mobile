#!/usr/bin/env python3
"""Generate user-journey diagram artboards for the pa-mobile canvas."""
import json, os, sys

OUT = sys.argv[1]
STROKE = '#8A8378'
FONT = "Inter,'PingFang SC','Noto Sans SC',system-ui,sans-serif"


class Board:
    def __init__(self, w, h):
        self.w, self.h = w, h
        self.bands, self.arrows, self.cards, self.labels = [], [], [], []
        self.mid = 0

    # ---- arrows -------------------------------------------------------
    def _svg(self, left, top, w, h, path, head, name):
        style = (f"position:absolute;left:{left}px;top:{top}px;width:{w}px;height:{h}px;overflow:visible;"
                 f"fill:none;stroke:{STROKE};stroke-width:2;stroke-linecap:round;stroke-linejoin:round")
        if name:
            aria = f'role="img" aria-label="{name}"'
        else:
            aria = 'aria-hidden="true"'
        if head:
            self.mid += 1
            mid = f"dc-arrow-head-filled-{self.mid}"
            defs = (f'<defs><marker id="{mid}" orient="auto" markerWidth="5" markerHeight="5" refX="2" refY="2" overflow="visible">'
                    f'<path d="M0 0 L4 2 L0 4 Z" fill="{STROKE}" stroke="none" style="stroke: none; fill: {STROKE}; fill: context-stroke"/></marker></defs>')
            p = f'<path d="{path}" marker-end="url(#{mid})"></path>'
        else:
            defs = ''
            p = f'<path d="{path}"></path>'
        self.arrows.append(f'<svg {aria} width="{w}" height="{h}" viewBox="0 0 {w} {h}" preserveAspectRatio="none" style="{style}">{defs}{p}</svg>')

    def ah(self, x1, x2, y, head=True, point='right', name=None):
        """Horizontal segment between x1<x2. point = direction of travel."""
        n = x2 - x1
        hh = 4 if head else 0
        path = f"M 0 4 L {n - hh} 4" if point == 'right' else f"M {n} 4 L {hh} 4"
        self._svg(x1, y - 4, n, 8, path, head, name)

    def av(self, x, y1, y2, head=True, point='down', name=None):
        n = y2 - y1
        hh = 4 if head else 0
        path = f"M 4 0 L 4 {n - hh}" if point == 'down' else f"M 4 {n} L 4 {hh}"
        self._svg(x - 4, y1, 8, n, path, head, name)

    # ---- elements -----------------------------------------------------
    def card(self, left, top, w, h, html, bg='#FFFFFF', border='#DDD8CC', align='left', diamond=False, radius=14):
        base = (f"position:absolute;left:{left}px;top:{top}px;width:{w}px;height:{h}px;box-sizing:border-box;"
                f"display:flex;align-items:center;font-size:15px;line-height:22px;color:#22211F;")
        if diamond:
            style = base + (f"padding:8px;justify-content:center;text-align:center;background:{bg};"
                            "clip-path:polygon(50% 0, 100% 50%, 50% 100%, 0 50%);font-weight:600")
        else:
            style = base + (f"padding:10px 14px;justify-content:{'center' if align == 'center' else 'flex-start'};"
                            f"text-align:{align};background:{bg};border:1px solid {border};border-radius:{radius}px")
        self.cards.append(f'<div style="{style}"><span>{html}</span></div>')

    def label(self, left, top, w, text):
        self.labels.append(f'<div style="position:absolute;left:{left}px;top:{top}px;width:{w}px;text-align:center;'
                           f'font-size:13px;line-height:16px;color:#6B6A65">{text}</div>')

    def text(self, left, top, w, html, size=15, color='#6B6A65', weight=400, lh=22):
        self.labels.append(f'<div style="position:absolute;left:{left}px;top:{top}px;width:{w}px;font-size:{size}px;'
                           f'line-height:{lh}px;color:{color};font-weight:{weight}">{html}</div>')

    def band(self, left, top, w, h, bg):
        self.bands.append(f'<div style="position:absolute;left:{left}px;top:{top}px;width:{w}px;height:{h}px;'
                          f'background:{bg};border-radius:18px"></div>')

    def render(self, title):
        root = (f"position:relative;width:{self.w}px;height:{self.h}px;background:#FBFAF7;font-family:{FONT};overflow:hidden")
        body = '\n'.join(self.bands + self.arrows + self.cards + self.labels)
        return f'''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>{title}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
<link rel="preconnect" href="https://fonts.googleapis.com">
<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&amp;display=swap" rel="stylesheet">
<style>
body{{margin:0}}
</style>
</helmet>
<div style="{root}">
{body}
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{{"$preview":{{"width":{self.w},"height":{self.h}}}}}'>
class Component extends DCLogic {{
  renderVals() {{ return {{}}; }}
}}
</script>
</body>
</html>
'''


def focus(t):
    return f'<br><span style="color:#3E4BD0">焦点：{t}</span>'


TIER = {
    4: ('#FDE7E4', '#E9B8B0'),
    3: ('#FFF0DB', '#F1D3A6'),
    2: ('#ECEEFF', '#C9CEF5'),
    1: ('#E7F5EC', '#B9DEC6'),
    0: ('#F1F0EC', '#DDD8CC'),
    'L': ('#FCE8F1', '#EDBCD2'),
}


def tag(n):
    bg, bd = TIER[n]
    word = '想你' if n == 'L' else f'{n} 档'
    return f'<span style="color:#22211F;background:{bg};border:1px solid {bd};border-radius:6px;padding:0 6px;font-size:13px">{word}</span>'


boards = {}

# =====================================================================
# J0 decision: which tier
# =====================================================================
b = Board(1912, 1472)
b.text(64, 64, 1200, '她怎么决定用哪种方式找你', size=26, color='#22211F', weight=600, lh=32)
b.text(64, 100, 1200, '她主动的那 60% 都从这里过。上半是为事找你：档位越高越打扰，只有真急、真要你定的事才往上走。下半是为你找你：她想你了。', size=15)

# event -> D1
b.ah(280, 359, 340, name='从「一件事发生了」到「需要你拍板，或马上知道？」')
# D1 yes -> D3
b.ah(600, 719, 340, name='从「需要你拍板，或马上知道？」到「多久内必须处理？」，如果是')
# D3 -> L3
b.ah(960, 1119, 340, name='从「多久内必须处理？」到「3 叫你」，如果一小时内')
# D3 -> L4 (bent)
b.av(840, 190, 276, head=False)
b.ah(840, 1119, 190, name='从「多久内必须处理？」到「4 打给你」，如果几分钟内')
# D3 -> L2 (bent)
b.av(840, 404, 490, head=False)
b.ah(840, 1119, 490, name='从「多久内必须处理？」到「2 轻敲」，如果今天内')
# D1 no -> D2 (bent)
b.av(480, 404, 640, head=False)
b.ah(480, 719, 640, name='从「需要你拍板，或马上知道？」到「以后值得提一句？」，如果否')
# D2 yes -> L1
b.ah(960, 1119, 640, name='从「以后值得提一句？」到「1 攒着说」，如果是')
# D2 no -> L0 (bent)
b.av(840, 704, 790, head=False)
b.ah(840, 1119, 790, name='从「以后值得提一句？」到「0 默默做」，如果否')
# tiers 4..1 -> thread (many to one)
for y in (190, 340, 490, 640):
    b.ah(1440, 1504, y, head=False)
b.av(1504, 190, 640, head=False)
b.ah(1504, 1567, 415, name='从 1 到 4 档汇入「同一条对话线」')

b.card(64, 284, 216, 112, '<b>一件事发生了</b><br>新邮件、日历、IM 消息、她自己办完的事')
b.card(360, 276, 240, 128, '需要你拍板，<br>或马上知道？', bg='#E8EAFB', diamond=True)
b.card(720, 276, 240, 128, '多久内<br>必须处理？', bg='#E8EAFB', diamond=True)
b.card(720, 576, 240, 128, '以后值得<br>提一句？', bg='#E8EAFB', diamond=True)

tiers = [
    (4, 140, '<b>4 打给你</b><br>全屏来电，接起来直接说。例：航班取消，要你马上选一班'),
    (3, 290, '<b>3 叫你</b><br>响铃通知带按钮，锁屏上就能处理。例：邮件等你同意'),
    (2, 440, '<b>2 轻敲</b><br>静默通知、小组件里的一行字。例：高铁查到了'),
    (1, 590, '<b>1 攒着说</b><br>见面时她先开口，或放进早晚报。例：报名审核过了'),
    (0, 740, '<b>0 默默做</b><br>记进「她做了什么」，不进对话线。例：归档了 30 封通知邮件'),
]
for n, top, html in tiers:
    bg, bd = TIER[n]
    b.card(1120, top, 320, 100, html, bg=bg, border=bd)
b.card(1568, 315, 280, 200, '<b>同一条对话线</b><br>1 到 4 档最后都落在这里：她见面时说的、通知里你回的话、通话摘要。随时可以接着聊。', bg='#22211F', border='#22211F')
# white text for thread card
b.cards[-1] = b.cards[-1].replace('color:#22211F;', 'color:#FFFFFF;', 1)

b.label(648, 312, 24, '是')
b.label(492, 514, 24, '否')
b.label(1004, 312, 72, '一小时内')
b.label(944, 162, 72, '几分钟内')
b.label(952, 462, 56, '今天内')
b.label(1028, 612, 24, '是')
b.label(968, 762, 24, '否')

# ---- social line: she misses you ----
b.band(64, 880, 1784, 336, '#FDF5F8')
b.text(88, 896, 600, '另一条线：不为事，为你', size=13, color='#9B4A6E', weight=600, lh=16)
b.ah(280, 359, 1000, name='从「她想你了」到「你现在方便吗？」')
b.ah(600, 1119, 1000, name='从「你现在方便吗？」到「想你来电」，如果方便')
b.av(480, 1064, 1150, head=False)
b.ah(480, 1119, 1150, name='从「你现在方便吗？」到「改成 1 档」，如果不方便')
b.card(64, 944, 216, 112, '<b>她想你了</b><br>没什么事，就是想跟你说说话', bg='#FFFFFF', border='#EDBCD2')
b.card(360, 936, 240, 128, '你现在<br>方便吗？', bg='#F8DDE9', diamond=True)
b.card(1120, 950, 320, 100, '<b>想你来电</b><br>柔和的铃声和画面，一听就知道不是急事。不接就算了', bg=TIER['L'][0], border=TIER['L'][1])
b.card(1120, 1100, 320, 100, '<b>改成 1 档</b><br>留一句「今天想你了」，下次见面她先说', bg=TIER[1][0], border=TIER[1][1])
b.card(1568, 960, 256, 176, '<b>怎么算「方便」</b><br>日历空着、不在睡觉、手机刚用过、这几天没拒接过她。被拒多了她就少打，聊得久她就多打。')
b.label(840, 972, 40, '方便')
b.label(492, 1099, 48, '不方便')

b.band(64, 1248, 1784, 160, '#F1EFE9')
b.text(88, 1260, 300, '调档规则', size=13, color='#6B6A65', weight=600, lh=16)
b.card(88, 1296, 546, 96, '<b>你的状态会调档</b><br>睡觉、开会、勿扰时：3 档降为 2 档；4 档只放行你设过的人和事')
b.card(682, 1296, 546, 96, '<b>你教过她的，优先于默认</b><br>在任何一档回一句「这类以后攒着说」，同类事以后都走 1 档')
b.card(1276, 1296, 546, 96, '<b>iPhone 的限制</b><br>免费签名收不到推送、不能来电：2 到 4 档和想你来电，在 iPhone 上改走飞书等 IM')
boards['UxTiers.dc.html'] = (b, '一件事怎么决定用哪一档')


# =====================================================================
# journey helper: a row of steps
# =====================================================================
def journey(title, sub, steps, branch=None, extra_w=0):
    n = len(steps)
    w = 64 + n * 256 + (n - 1) * 80 + 64
    has_branch = branch is not None
    h = 592 if has_branch else 376
    jb = Board(w + extra_w, h)
    jb.text(64, 64, w - 128, title, size=26, color='#22211F', weight=600, lh=32)
    jb.text(64, 104, w - 128, sub, size=15)
    top, ch = 168, 144
    cy = top + ch // 2
    for i in range(1, n):
        left = 64 + i * 336
        jb.ah(left - 80, left - 1, cy, name=f'从第 {i} 步到第 {i + 1} 步')
    for i, step in enumerate(steps):
        html, bg = step[0], step[1]
        bdr = TIER[step[2]][1] if len(step) > 2 else '#DDD8CC'
        jb.card(64 + i * 336, top, 256, ch, html, bg=bg, border=bdr)
    if has_branch:
        col, label, html, to_col = branch
        cx = 64 + col * 336 + 128
        jb.av(cx, top + ch, 391, name=f'从第 {col + 1} 步往下到分支，{label}')
        jb.label(cx + 12, (top + ch + 392) // 2 - 8, 16 * len(label) // 1, label)
        jb.card(64 + col * 336, 392, 256, 136, html, bg='#FFFFFF')
        if to_col is not None:
            bx = 64 + col * 336 + 256
            tx = 64 + to_col * 336 + 128
            jb.ah(bx, tx, 460, head=False)
            jb.av(tx, top + ch + 1, 460, point='up', name=f'从分支回到第 {to_col + 1} 步')
    return jb


W = '#FFFFFF'
# J1 morning
j1 = journey(
    '时刻 1 · 早上第一次见面',
    f'{tag(2)} 叫你来，{tag(1)} 见面时她先开口。没有首页、没有弹窗：打开就是她在跟你说话。',
    [
        ('<b>7:40 拿起手机</b><br>锁屏上一条静默通知：「早报好了，2 件事要你看」。不响铃。' + focus('通知那一行'), TIER[2][0], 2),
        ('<b>点开，直接进对话线</b><br>她先开口：「早。两件事：Luma 的回信等你点头；高铁查到了。」' + focus('她说的第一句'), TIER[1][0], 1),
        ('<b>处理钉在顶部的事</b><br>「等你 · 回 Luma 的邮件」钉在顶部，点同意。处理完就消失。' + focus('钉住的卡片'), W),
        ('<b>回一句</b><br>「票先别买，开完会再说。」她：「好，11 点再问你。」' + focus('输入框'), W),
        ('<b>放下手机</b><br>顶部只剩一行状态：「在盯 3 点 12 那班的余票」。' + focus('没有，可以走了'), W),
    ])
boards['UxMorning.dc.html'] = (j1, '时刻 1 · 早上见面')

# J2 it calls you (tier 3)
j2 = journey(
    '时刻 2 · 她叫你',
    f'{tag(3)} App 没开，在锁屏上处理完。大多数审批应该停在这一层，不用进 App。',
    [
        ('<b>开会中，手机震一下</b><br>锁屏通知：「这封邮件等你同意 · 28 分钟内」，带同意 / 不同意 / 看全文。' + focus('通知标题'), TIER[3][0], 3),
        ('<b>下拉展开</b><br>在通知里看到收件人和正文前三行，够判断就不用进 App。' + focus('正文'), W),
        ('<b>点同意</b><br>解锁确认后发出，通知变成「已发送」，几秒后自己消失。' + focus('按钮'), W),
        ('<b>对话线里留痕</b><br>下次打开能看到：「Luma 的回信已发出（你在锁屏上同意的）」。' + focus('无，事后可查'), W),
    ],
    branch=(1, '要细看', '<b>点看全文</b><br>打开 App 直接进审批详情，看完点同意，回到原来的地方。', 2))
boards['UxNudge.dc.html'] = (j2, '时刻 2 · 她叫你')

# J3 it phones you (tier 4)
j3 = journey(
    '时刻 3 · 她打给你',
    f'{tag(4)} 只给真急、只有你能定的事。打电话是最像「半生体」的一刻，也最容易用滥。',
    [
        ('<b>18:20 航班取消</b><br>她判断：离起飞 3 小时，只有你能选，等不了，所以打给你。' + focus('她在后台判断'), W),
        ('<b>全屏来电</b><br>「猫猫：航班取消了，要你选一班。」接听 / 稍后。' + focus('来电那句话'), TIER[4][0], 4),
        ('<b>接起来，她先说清</b><br>「CA1234 取消了。今晚 21:05 还是明早 7:30？」你：「明早。」' + focus('她的声音和字幕'), W),
        ('<b>挂断，她去办</b><br>对话线里出现通话摘要和改签进度。' + focus('进度'), W),
        ('<b>要补差价，回到 3 档</b><br>钱的事要你点头：锁屏审批「补 320 元差价」。' + focus('审批'), TIER[3][0], 3),
    ],
    branch=(1, '没接', '<b>没接 / 点稍后</b><br>降成 3 档：响铃通知，同时在对话线顶部钉住，5 分钟后再打一次。', None))
boards['UxCall.dc.html'] = (j3, '时刻 3 · 她打给你')

# J4 you reach it (one to many)
b = Board(1532, 736)
b.text(64, 64, 1400, '时刻 4 · 你找她', size=26, color='#22211F', weight=600, lh=32)
b.text(64, 104, 1400, '你主动的那 40%。三个入口都要「几秒说完、马上回到原来的事」，不要求你进 App 待着。', size=15)
# step1 -> bus -> entries
b.ah(320, 384, 420, head=False)
b.av(384, 236, 604, head=False)
for y, nm in ((236, '打字'), (420, '分享'), (604, '说话')):
    b.ah(384, 447, y, name=f'从「想到一件事」到「{nm}」')
# entries -> bus2 -> step3
for y in (236, 420, 604):
    b.ah(748, 812, y, head=False)
b.av(812, 236, 604, head=False)
b.ah(812, 875, 420, name='从三个入口汇到「她确认收到并说怎么办」')
b.ah(1132, 1211, 420, name='从「她确认收到」到「回到原来在做的事」')
b.card(64, 348, 256, 144, '<b>想到一件事</b><br>走路、刷手机、开会间隙，随时。' + focus('你自己的事'))
b.card(448, 168, 300, 136, '<b>打字</b><br>打开 App 就是对话线，输入框在拇指下：「明早提醒我交报销」')
b.card(448, 352, 300, 136, '<b>分享</b><br>在别的 App 看到一家餐厅，分享给猫猫，选「记住 / 稍后提醒 / 帮我处理」，可加备注')
b.card(448, 536, 300, 136, '<b>说话</b><br>输入框右边的语音键，直接通话，边走边说')
b.card(876, 348, 256, 144, '<b>她确认收到，说怎么办</b><br>「好，明早 9 点提醒你。」能马上办的就开始办。' + focus('她的回答'))
b.card(1212, 348, 256, 144, '<b>回到原来在做的事</b><br>后续进展她按档位来找你，你不用盯着。' + focus('没有'))
boards['UxReach.dc.html'] = (b, '时刻 4 · 你找她')

j5 = journey(
    '时刻 5 · 她想你了',
    f'{tag("L")} 没有事务，只是想跟你说说话。不接不重打，也不让你有负担。',
    [
        ('<b>周三 20:30，你刚到家</b><br>日历空着，手机刚解锁过，这周还没聊过天。她想你了。' + focus('她在判断'), W),
        ('<b>柔和来电</b><br>不是急事那种响铃：轻一点的铃声，画面上她在挥手：「有空聊两句吗？」' + focus('她的样子'), TIER['L'][0], 'L'),
        ('<b>接起来，像朋友打电话</b><br>「今天帮你挡了 4 个推销电话。对了，你说想去的那家店周六有位子。」' + focus('她的声音'), W),
        ('<b>聊着聊着顺手办事</b><br>你说「那就订周六晚上」，她按档位接着办，要付定金就回到 3 档。' + focus('没有'), W),
        ('<b>通话摘要进对话线</b><br>「20:30 聊了 6 分钟：订了周六晚上的位子。」' + focus('无，事后可查'), W),
    ],
    branch=(1, '没接', '<b>没接也没关系</b><br>不重打，只留一句：「没事，就是想你了。」被拒多了她会少打。', None))
boards['UxMissYou.dc.html'] = (j5, '时刻 5 · 她想你了')

os.makedirs(OUT, exist_ok=True)
meta = {}
for fn, (bd, title) in boards.items():
    open(os.path.join(OUT, fn), 'w').write(bd.render(title))
    meta[fn] = {'w': bd.w, 'h': bd.h, 'title': title}
json.dump(meta, open(os.path.join(OUT, '_meta.json'), 'w'), ensure_ascii=False)
print(json.dumps(meta, ensure_ascii=False, indent=1))
