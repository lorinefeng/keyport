"""核对界面多语言：三种语言各自完整、互不混用。

词条表在 poc/native/KeyPortStrings.swift，由界面代码里的 L() 查表。这里检查：
1. 源码里每个 L("…") 的键在词条表里都有繁體中文和 English；表里没有未被使用的键。
2. 键不重复；三种语言都不为空；繁體译文里没有简体字；占位符 %d、%@ 的数量与键一致。
3. 状态里保存的中文原文（页面名、筛选值、状态值）也都在表里。
4. 故意不翻译的文案列在 untranslated 里：报错、长说明和给 Agent 的提示词保持中文。
5. 界面代码里没有把 L() 用在比较上，也没有把译文存进状态字段。
6. 视图里每一处中文字符串都有归属：在 L() 里、在 untranslated 里、是状态标识，或是不显示的内容。
   新增界面文案时如果忘了包 L()，这里会报错。
"""
import ctypes
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
NATIVE = ROOT / "poc/native"
VIEWS = ["Desktop.swift", "Release.swift", "GenerationDashboard.swift", "UsageDashboard.swift",
         "ProvisioningPanel.swift", "ResourceBuilderGuide.swift", "KeyPortTheme.swift"]
LITERAL = r'"((?:[^"\\\n]|\\.)*)"'

core = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
core.CFStringCreateWithCString.restype = ctypes.c_void_p
core.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
core.CFStringCreateMutableCopy.restype = ctypes.c_void_p
core.CFStringCreateMutableCopy.argtypes = [ctypes.c_void_p, ctypes.c_long, ctypes.c_void_p]
core.CFStringTransform.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_bool]
core.CFStringTransform.restype = ctypes.c_bool
core.CFStringGetCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
core.CFStringGetLength.argtypes = [ctypes.c_void_p]
core.CFStringGetLength.restype = ctypes.c_long


def to_traditional(text):
    """用系统自带的 ICU 变换把简体字转成繁體字，不依赖第三方库。"""
    source = core.CFStringCreateWithCString(None, text.encode("utf-8"), 0x08000100)
    mutable = core.CFStringCreateMutableCopy(None, 0, source)
    if not core.CFStringTransform(mutable, None, core.CFStringCreateWithCString(None, b"Hans-Hant", 0x08000100), False):
        raise RuntimeError("系统无法执行简繁变换")
    size = (core.CFStringGetLength(mutable) + 1) * 4
    buffer = ctypes.create_string_buffer(size)
    if not core.CFStringGetCString(mutable, buffer, size, 0x08000100):
        raise RuntimeError("系统无法读取变换结果")
    return buffer.value.decode("utf-8")


def placeholders(text):
    return sorted(re.findall(r"%[d@]", text))


CJK = re.compile(r"[一-鿿]")
# 写在源码里但不显示给用户的内容：文件名、样张色名（只用到色值）、已废弃页面的旧名称。
NOT_SHOWN = {"KeyPort 资源配置", "KeyPort-诊断.json", "调用记录",
             "海盐蓝", "云雾白", "贝壳灰", "森雾青", "亚麻米", "苔灰绿", "雾玫粉", "珍珠白", "暮灰棕",
             "晴空蓝", "柔雏黄", "云纱白", "星灰", "爱马仕橙", "极致黑"}


def template(value):
    r"""把字符串插值 \(...) 换成 %@，得到与词条表同形的键。"""
    out, index = "", 0
    while index < len(value):
        if value.startswith("\\(", index):
            depth, end = 0, index + 1
            while end < len(value):
                if value[end] == "(":
                    depth += 1
                elif value[end] == ")":
                    depth -= 1
                    if depth == 0:
                        break
                end += 1
            out += "%@"
            index = end + 1
            continue
        out += value[index]
        index += 1
    return out


def scan(text):
    """找出源码里的字符串字面量，并标出它是否在 L(...) 里面。注释不计入。"""
    literals, stack, index, line = [], [], 0, 1
    while index < len(text):
        if text[index] == "\n":
            line += 1
            index += 1
        elif text.startswith("//", index):
            end = text.find("\n", index)
            index = len(text) if end < 0 else end
        elif text.startswith("/*", index):
            end = text.find("*/", index + 2)
            index = len(text) if end < 0 else end + 2
        elif text[index] == '"':
            end, parts, depth = index + 1, [], 0
            while end < len(text) and text[end] != "\n":
                if depth == 0 and text[end] == '"':
                    break
                if text[end] == "\\" and end + 1 < len(text):
                    if text[end + 1] == "(":
                        depth += 1
                    parts.append(text[end:end + 2])
                    end += 2
                    continue
                if depth > 0:
                    # 插值内部：括号配对，嵌套的字符串整体跳过。
                    if text[end] == "(":
                        depth += 1
                    elif text[end] == ")":
                        depth -= 1
                    elif text[end] == '"':
                        end += 1
                        while end < len(text) and text[end] != '"':
                            end += 2 if text[end] == "\\" else 1
                parts.append(text[end])
                end += 1
            literals.append({"value": "".join(parts), "line": line, "inL": any(inside for _, inside in stack)})
            index = end + 1
        elif text[index] == "(":
            stack.append((line, False))
            index += 1
        elif text[index] == ")":
            if stack:
                stack.pop()
            index += 1
        else:
            word = re.match(r"[A-Za-z_][A-Za-z0-9_]*", text[index:])
            if not word:
                index += 1
                continue
            end = index + len(word.group(0))
            while end < len(text) and text[end] in " \t":
                end += 1
            if word.group(0) == "L" and end < len(text) and text[end] == "(":
                stack.append((line, True))
                index = end + 1
            else:
                index += len(word.group(0))
    return literals


def main():
    source = (NATIVE / "KeyPortStrings.swift").read_text()
    entries = re.findall(r'\(key:"((?:[^"\\]|\\.)*)",traditional:"((?:[^"\\]|\\.)*)",english:"((?:[^"\\]|\\.)*)"\)', source)
    table = {}
    problems = []
    for key, traditional, english in entries:
        key, traditional, english = (value.replace('\\"', '"') for value in (key, traditional, english))
        if key in table:
            problems.append(f"词条重复：{key}")
        table[key] = (traditional, english)
        if not traditional.strip() or not english.strip():
            problems.append(f"词条缺少译文：{key}")
        if to_traditional(traditional) != traditional:
            simplified = "".join(sorted({c for c in traditional if to_traditional(c) != c}))
            problems.append(f"繁體译文里有简体字 {simplified}：{key} -> {traditional}")
        if re.search(r"[一-鿿]", english):
            problems.append(f"English 译文里有中文：{key} -> {english}")
        if placeholders(key) != placeholders(traditional) or placeholders(key) != placeholders(english):
            problems.append(f"占位符数量不一致：{key} / {traditional} / {english}")
    untranslated = set(re.findall(r'"((?:[^"\\\n]|\\.)*)"', source.split("static let untranslated: Set<String> = [", 1)[1].split("]", 1)[0]))
    singular = dict(re.findall(r'"((?:[^"\\\n]|\\.)*)":"((?:[^"\\\n]|\\.)*)"', source.split("static let singular: [String:String] = [", 1)[1].split("]", 1)[0]))

    used = set()
    for name in VIEWS:
        text = (NATIVE / name).read_text()
        used.update(re.findall(r'L\(' + LITERAL, text))
        for number, line in enumerate(text.split("\n"), 1):
            if re.search(r"[=!]=\s*L\(|case\s+L\(", line):
                problems.append(f"{name}:{number} 用译文做比较，应使用中文原文")
            if re.search(r"\b(?:note|problem|message|taskError|error|archiveFeedback|resourceTransferStatus|rowTest\[[^\]]*\])\s*=\s*[^=]*\bL\(", line):
                problems.append(f"{name}:{number} 把译文存进了状态字段，切换语言后不会更新")

    # 状态里保存、显示时用 L(变量) 翻译的中文原文。
    state_keys = {
        "资源", "生成状态与资产", "Agent 接入", "授权", "用量统计", "设置",
        "全部", "已授权", "未授权", "今天", "昨天", "指定日期", "全部日期",
        "刷新", "刷新中", "已刷新", "正在测试连接…", "连接成功", "连接失败", "已保存", "已查询原任务", "已导出诊断",
        "正在准备导出…", "正在读取资源配置…", "正在导入资源…", "已导入 %@ 条资源",
        "已卸载 KeyPort 接入", "已卸载 KeyPort 接入，保留用户的同名 MCP 配置",
        "没有待恢复的记录", "没有可归档的已结束记录", "已恢复 %@ 条记录", "已归档 %@ 条记录",
        "后台服务未启用", "后台服务待系统允许", "后台已启用，等待连接", "后台组件不可用",
        "系统尚未识别后台服务", "后台服务暂不可用", "网关已连接", "正在连接网关", "网关暂未连接",
        "已开始", "成功", "已提交", "已拦截", "失败或结果未知", "历史用量汇总",
        "正在检查更新", "正在下载更新", "正在验证并解包", "正在重新启动", "已是最新版本", "下载已取消",
        "更新已下载，编辑结束后重启", "更新已下载，调用完成后重启", "可更新至 %@",
        "已保存并授权", "已保存。调用前可在此设置授权范围。", "凭证已更新。直接授权需重新设置。",
        "地址可达（HTTP %@）", "地址可达，凭证未确认（HTTP %@）", "地址可达，上游返回 HTTP %@",
        "连接成功，查询到 %@ 个模型", "地址可达，尚未确认 API",
        "已通过 MCP 本机试用 · 回执 %@", "已通过 CLI 本机试用 · 回执 %@",
        "资源配置已导出，可在其他设备导入。",
        "请选择列表中的资源图标",
        "图像", "语音", "音乐", "搜索", "命令行",
        "折叠 %@", "展开 %@",
    }
    # 源码里是通用模板（「已通过 \(entryPoint) 本机试用」），运行时生成 MCP 和 CLI 两个具体键。
    state_templates = {"已通过 %@ 本机试用 · 回执 %@": ["已通过 MCP 本机试用 · 回执 %@", "已通过 CLI 本机试用 · 回执 %@"]}
    # 网关写死、桌面端用 L(变量) 显示在编辑页的界面文案：每项操作的输入说明（input）和计费说明（cost）。
    # 来源只有三处：descriptor() 里的操作文案，以及 Resources.swift 和 Manifest.swift 里 "cost":"…" 的值。
    # 报错文案（throw Failure / try require）和字段描述（description）不在此列。插值按 %@ 模板核对。
    resources = (NATIVE / "Resources.swift").read_text()
    descriptor = resources[resources.index("func descriptor("):resources.index("func schema(")]
    gateway_texts = set()
    for value in re.findall(r'"((?:[^"\\\n]|\\.)*)"', descriptor):
        if CJK.search(value) or re.fullmatch(r"[A-Za-z]+, [0-9]+…[0-9]+", value):
            gateway_texts.add(template(value))
    for name in ("Resources.swift", "Manifest.swift"):
        for value in re.findall(r'"cost":"((?:[^"\\\n]|\\.)*)"', (NATIVE / name).read_text()):
            # 计费说明在网关里可能带数字（输出上限 512 Token），显示时按 %@ 模板查表。
            gateway_texts.add(re.sub(r"[0-9]+(?:\\.[0-9]+)?", "%@", template(value)))
    for key in sorted(used | state_keys | gateway_texts):
        if key not in table:
            problems.append(f"缺少词条：{key}")
    for key in sorted(set(table) - used - state_keys - gateway_texts):
        problems.append(f"词条表里有未被使用的键：{key}")
    for key in sorted(untranslated & set(table)):
        problems.append(f"同时出现在词条表和 untranslated 里：{key}")

    # 英文单数表：键必须在词条表里，译文里不能有中文，占位符与键一致，且只用于确实带数量的词条。
    for key, english in singular.items():
        if key not in table:
            problems.append(f"单数表里的键不在词条表里：{key}")
        if re.search(r"[一-鿿]", english):
            problems.append(f"单数译文里有中文：{key} -> {english}")
        if placeholders(key) != placeholders(english):
            problems.append(f"单数译文占位符不一致：{key} / {english}")
        if not re.search(r"%[d@]", key):
            problems.append(f"单数表里的键不带数量占位符：{key}")

    # 简繁共用字不算译文：繁體译文与简体原文相同的词条至少要有一个字在简繁变换后不同。
    # 繁體译文与简体原文相同的短词是合法的（如「今天」「全部」）。整句都相同才算漏译。
    identical = [key for key, (traditional, _) in table.items() if traditional == key and re.search(r"[一-鿿]", key)]
    missed = [key for key in identical
              if len(key) > 6 and to_traditional(key) == key
              and not re.search(r"[A-Za-z%0-9]", key) and not re.fullmatch(r"[一-鿿]{2}", key)]
    if missed:
        problems.append(f"繁體译文与简体原文整句相同，疑似漏译：{missed}")

    # 6. 视图里每一处中文字符串都要有归属：在 L() 里、在 untranslated 里、是状态标识，或是不显示的内容。
    for name in VIEWS:
        for literal in scan((NATIVE / name).read_text()):
            if not CJK.search(literal["value"]):
                continue
            key = literal["value"] if literal["inL"] else template(literal["value"])
            if literal["inL"] or key in untranslated or key in state_keys or key in NOT_SHOWN:
                continue
            if key in state_templates and all(item in table for item in state_templates[key]):
                continue
            problems.append(f"{name}:{literal['line']} 未归类的中文文案：{key}")

    print(f"词条 {len(table)} 条，源码使用 {len(used)} 个键，状态原文 {len(state_keys)} 个键，untranslated {len(untranslated)} 条，单数 {len(singular)} 条")
    if problems:
        print("\n".join("  " + problem for problem in problems))
        raise SystemExit(f"{len(problems)} 项多语言问题")


if __name__ == "__main__":
    main()
