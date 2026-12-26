# AGENTS.md — 在 ~/work/leetcode-cn/ 中工作时的注意事项

本目录是一个**独立的 Emacs 包**：`leetcode-cn.el`，用于浏览 / 阅读 / 解答 leetcode.cn（力扣中国站）。
本文件供 AI agent 在本目录工作前阅读，用于避免重复踩坑。

> **重要设计约束**：本包**不依赖**上游 `leetcode` 包（`~/.emacs.d/elpa/leetcode-*/leetcode.el`）。
> 上游只作为**参考实现**阅读，代码全部独立实现，不 `require`、不调用上游任何函数。
> cn 站的 GraphQL schema 与 .com 差异巨大（见第 4 节），照搬上游必然失败。

---

## 0. 目录结构与文件职责

```
~/work/leetcode-cn/
├── leetcode-cn.el          ← 主实现（约 1400 行），唯一需要编辑的源文件
├── leetcode-cn-cookie.py   ← Cookie 提取脚本（Python 3，仅标准库）
├── LICENSE                 ← GPL-3.0-or-later（含上游 Wang Kai 的署名）
├── .gitignore
├── test/                   ← 离线单元测试
└── AGENTS.md               ← 本文件
```

- 运行时产物：`*.elc`（可随时 `rm -f *.elc` 重建）、`*leetcode-cn*` 等缓冲区。
- 用户**不**加载本包的 `.elc`；用户自己的 `~/.emacs.d/init.el` 由用户自行配置。
  **禁止修改 `~/.emacs.d/init.el`**（用户明确要求）。

---

## 1. 环境（实测事实，勿臆测）

| 项 | 值 |
|---|---|
| OS | Ubuntu 24.04.5 LTS (Noble)，X11，DISPLAY=:1 |
| Emacs | **29.3**，GUI daemon 运行中 |
| Python | **只有 python3**（3.12），**没有 python2** |
| openssl | 3.0.13（CLI 可用，脚本用 subprocess 调它做 AES 解密） |
| sqlite3 | CLI + Emacs 内置 `sqlite` 模块均可用 |
| 浏览器 | Chromium 是 **snap** 包 → profile 在 `~/snap/chromium/common/chromium/Default/` |

**py3 环境没有 `cryptography` / `pycryptodome`**，所以 Cookie 解密**必须**走 `openssl` 命令行，不要引入第三方库。

---

## 2. 编译与自检

```bash
cd ~/work/leetcode-cn
rm -f *.elc
emacs -Q --batch -L . -f batch-byte-compile leetcode-cn.el
```

**验收标准**：零 error。允许出现且**仅允许**出现以下一类 warning：

```
Warning: the function ‘leetcode-cn-xxx’ is not known to be defined.
```

这是 keymap 定义早于 defun 造成的**前向引用**，无害。其他任何 warning（未使用变量、free variable、stray declare、无效 read syntax）都必须修掉。

常用交互式自检：

```bash
emacs -Q --batch -L . -l leetcode-cn.el --eval '(message "%s" (leetcode-cn-login-p))'
```

---

## 3. Cookie 提取（`leetcode-cn-cookie.py`）

### 3.1 输出契约（Elisp 侧依赖，勿改格式）

脚本向 **stdout** 打印一行，形如：

```
LEETCODE_SESSION=xxx;csrftoken=yyy
```

- 分隔符是 `;`，键值用 `=` 连接，**不含空格**。
- 失败：**stderr** 输出中文原因，**退出码非 0**。
- 缺 python3：退出码 **2**，stderr 给出安装命令。

Elisp 侧 `leetcode-cn--read-cookie-from-browser` 用正则
`` \`\([A-Za-z0-9_.-]+\)=\(.*\)\' `` 解析，并且**必须**在命令后追加 `2>/dev/null`
—— 因为 `call-process-shell-command` 会把子进程 **stderr 合并进 stdout**，
不重定向就会把错误信息当成 cookie 解析。

### 3.2 Chromium 系解密算法（已验证）

```
key = PBKDF2-HMAC-SHA1(password, "saltysalt", iterations=1, dklen=16)
IV  = b" " * 16
AES-128-CBC + PKCS7 填充
```

**Chrome 130+ 的 v10 密文布局**（重要）：

```
[0:32]  = sha256(host_key)   ← 用来校验并必须剥掉
[32:]   = 真正的 cookie 值
```

不剥 32 字节前缀，解出来就是一堆二进制垃圾。

**主密码（key password）优先级**：

1. 环境变量 `LEETCODE_CN_OSCRYPT_PASSWORD`
2. `Local State` 的 os_crypt 配置 + `secret-tool` 读 keyring
3. 兜底 `"peanuts"`

本机 gnome-keyring 里**没有 chromium 条目**，所以实际走的是兜底 `"peanuts"`。

### 3.3 覆盖的浏览器

Chromium 系（遍历所有 Profile）：snap Chromium、`~/.config/chromium`、google-chrome、edge、brave、vivaldi、opera
Firefox：`~/.mozilla/firefox/*/cookies.sqlite`（明文）
最后还有手工文件兜底（`leetcode-cn-cookie-file`，默认 `~/.leetcode-cn-cookies`）。

> **本机的 leetcode.cn 登录态在 snap Chromium**（`~/snap/chromium/common/chromium/Default/Cookies`）。
> `~/.config/google-chrome/Default/Cookies` 里有 `.leetcode.cn` 的行，但**已失效**，别被它骗了。

### 3.4 已修过的两个 bug（不要改回去）

1. **`sqlite3` 的 `text_factory=bytes` + bytes 形式的 LIKE 参数 → 查出 0 行。**
   LIKE 参数必须传 **str**，即使 `text_factory` 是 bytes。
2. **版本守卫必须放在文件最前面。**
   脚本顶部有 py2 可解析的守卫（`sys.version_info[0] < 3` → 退出码 2 + 中文提示）。
   因此**绝对不能**在文件开头加 `from __future__ import annotations`
   —— 它必须出现在所有语句之前，加了守卫就失效。

---

## 4. leetcode.cn GraphQL schema（全部为实测结论）

> cn 站**关闭了 introspection**（`__type` / `__schema` 一律失败），
> 所以下面每一条都是靠实际发请求试出来的。改动查询前先读这一节。

### 4.1 查询相关的硬性要求

| 项 | 事实 |
|---|---|
| `globalData.userStatus` | **没有 `userId` 字段** |
| 每日一题 | `activeDailyCodingChallengeQuestion`（.com 的写法）**在 cn 不存在**，必须用 `todayRecord { date question { ... } }` |
| 题目列表 | 必须用 **`problemsetQuestionListV2`**。旧的 `problemsetQuestionList` 返回 `QuestionLightNode`，**没有 `questionFrontendId`**，不可用 |
| `filters` 的类型 | **`QuestionFilterInput`**（不是 `QuestionListFilterInput`） |
| filter 子对象 | 每个都必须带 **`operator: "IS"`** |
| `categorySlug` | **必填**，值为 `"all-code-essentials"`（传 nil 会失败） |
| 排序 | `{sortField: "CUSTOM", sortOrder: "ASCENDING"}` |

filter 的完整形状：

```graphql
filters: {
  filterCombineType: "ALL",
  statusFilter:     { questionStatuses: [], operator: "IS" },
  difficultyFilter: { difficulties: ["EASY"], operator: "IS" },
  topicFilter:      { topicSlugs: ["array"], operator: "IS" },
  ...
}
```

### 4.2 字段陷阱（**最容易踩**）

| 上下文 | 字段 | 说明 |
|---|---|---|
| 列表 `topicTags`（`CommonTagNode`） | `nameTranslated` | 中文标签名 |
| 详情 `question.topicTags`（`TopicTagNode`） | **`translatedName`** | 两处**字段名是反的**，写错直接报错 |
| `difficulty` | 列表返回 `EASY`/`MEDIUM`/`HARD`；`todayRecord` 返回 `Easy`/`Medium`/`Hard` | **必须**过 `leetcode-cn--normalize-difficulty` |
| `acRate` | **0~1 的小数** | 显示前必须 `* 100` |
| `status` | `SOLVED` / `TO_DO` | |
| `hints` | 类型 `[String]` | 只能写裸字段，**不能**加子选择集 |
| cn 独有 | `translatedContent`、`translatedTitle`、`nameTranslated`、`translatedName` | 中文内容来源 |

---

## 5. 判题接口（运行 / 提交）

### 5.1 三个端点

```
POST /problems/{titleSlug}/interpret_solution/     → { "interpret_id": "runcode_..." }   运行
POST /problems/{titleSlug}/submit/                 → { "submission_id": "..." }          提交
GET  /submissions/detail/{id}/check/               → 判题结果（轮询）                    查询
```

### 5.2 请求体

`interpret_solution`（**已验证可用**）：

```json
{
  "lang": "python3",
  "question_id": "1",          // 注意：字符串，不是数字
  "typed_code": "...",
  "data_input": "[2,7,11,15]\n9",
  "judge_type": "small"
}
```

`submit`：**只有** `lang` / `question_id` / `typed_code` 三个字段，**不要**带 `data_input` 和 `judge_type`。

### 5.3 请求头

`x-csrftoken` 是**必须**的，否则被拒。值取 cookie 里的 `csrftoken`。
另外带上 `Content-Type: application/json`、`Cookie`、`User-Agent`、`Referer`。

> `csrftoken` 由 `/graphql/` 的响应种下，`Domain=.leetcode.cn`。

### 5.4 结果字段

| 字段 | 说明 |
|---|---|
| `status_code` | **10 = 通过**，11 解答错误，14 超时，15 运行时错误，16 编译错误 |
| `run_success` | bool |
| `code_answer` / `expected_code_answer` | **字符串数组**（每行一个），要过 `--json-array->list` |
| `status_runtime` | 形如 `"0 ms"` |
| `memory` | 字节数，显示时 `/ 1024.0` 转 MB |
| `std_output_list` | 标准输出行数组 |
| `runtime_error` / `compile_error` / `full_*` | 错误文本 |

轮询终止条件：响应里**出现 `status_code`**。
`state` 为 `PENDING` / `STARTED` 时继续等；`leetcode-cn--poll-check` 最多 40 次、每次 1 秒。

> 实测坑：响应里 `expected_lang` 是 `cpp`，与你提交的 `python3` 不一致。
> 这是 cn 端 `expected_*` 字段的固有行为，**不影响判题结果**，不要为此加校验。

---

## 6. 渲染与 UI 的硬性教训

1. **`shr-use-fonts` 必须绑成 `nil`**。
   否则 shr 按像素宽度排版；在无字体环境（batch / 无 GUI）宽度算出来 ≈ 0，
   结果是**每行只显示一个字符**。
2. **先解析 HTML 成 DOM，`erase-buffer`，再 `shr-insert-document`**。
   `shr-insert-document` 是 **insert** 语义，不先清空的话原始 HTML 会留在输出前面。
3. `shr-width` 绑 `(max 60 (min 100 (window-width)))`。
4. `tabulated-list-format` 的条目是 `(NAME WIDTH SORT :right-align ...)`。
   **`:right-align` 不接受值**，写成 `:right-align t` 会错位。
5. `alist-get` 的**第三个参数是 TEST，不是 DEFAULT**。
   取中文难度必须用 `(cdr (assoc k alist))`，用 `alist-get` 会静默返回 nil。

---

## 7. 编辑 `leetcode-cn.el` 的工作方式（血泪教训）

- **不要**用大段文本替换（`str.replace`）改代码。本项目里出现过**多次静默 no-op**：
  anchor 里一个空白字符不匹配，替换就不生效，而且不报错。
  - 典型事故：`(require 'shr)` 那次替换静默失败，导致 `void-function shr-insert-document`；
    `topicTags` 的 `nameTranslated`/`translatedName` 交叉修改也失败过一次。
  - **正确做法**：用**行号 + 断言**定位，或在 `replace` 之后 `assert old in s` /
    `assert s.count(a) == 1`，改完立刻 `grep` 回读确认。
- 每次改完**必须**重新字节编译并检查 warning（见第 2 节）。
- 改完 schema/接口相关代码后，用 `emacs --batch` 发一次真实请求验证，不要只看编译通过。

---

## 8. 键位约定

`*leetcode-cn*` 列表缓冲（magit 风格，`h` 弹菜单）：

| 键 | 命令 | 说明 |
|---|---|---|
| `h` | `leetcode-cn-menu` | 打开 transient 菜单（上游没绑 `h`，这里沿用 magit 习惯） |
| `?` | `leetcode-cn-help` | 帮助 |
| `RET` / `o` | `leetcode-cn-show-current-problem` | 看题面 |
| `O` | `leetcode-cn-view-current-problem` | 切到题面缓冲区 |
| `b` | `leetcode-cn-open-in-browser` | 浏览器打开 |
| `c` | `leetcode-cn-solve-current-problem` | 开始解题 |
| `C` | `leetcode-cn-set-language` | 切语言 |
| `s` | `leetcode-cn-submit` | 提交 |
| `r` | `leetcode-cn-run-tests` | 运行 |
| `t` / `T` | 标签过滤 / 标签列开关 | |
| `d` / `D` | 难度过滤 / 重置过滤 | |
| `g` / `G` | 加载更多 / 强制刷新 | |
| `/` | 正则过滤 | |
| `y` | `leetcode-cn-daily` | 每日一题 |
| `M` | `leetcode-cn-toggle-translation` | 中英切换 |
| `H` | `leetcode-cn-status` | 登录状态 |
| `L` | `leetcode-cn-clear-cookie-cache` | 清 cookie 缓存 |
| `q` | `leetcode-cn-quit` | 退出 |

`leetcode-cn-dispatch` 预留给 `C-c l`。

---

## 9. 自检清单（提交改动前逐项过）

```bash
cd ~/work/leetcode-cn
rm -f *.elc && emacs -Q --batch -L . -f batch-byte-compile leetcode-cn.el   # 只允许前向引用 warning
python3 -I -S -c 'import ast,sys; ast.parse(open("leetcode-cn-cookie.py").read())'  # 脚本语法
python3 leetcode-cn-cookie.py                                                # 应打印 LEETCODE_SESSION=..;csrftoken=..
```

功能自检（`emacs -Q --batch -L . -l leetcode-cn.el --eval '...'`）：

- `(leetcode-cn-login-p)` → `t`
- `(leetcode-cn--fetch-problems)` → 总数 4479 左右
- `(leetcode-cn--fetch-daily)` → 返回当天题目
- `(leetcode-cn--fetch-detail "two-sum")` → `:snippets` 20 个语言
- 运行 `two-sum` 的正确答案 → `status_code` = **10**

---

## 10. 与用户交互时的执行纪律

本仓库的改动需要大量「读代码 → 改 → 编译 → 实测」循环。AI 助手在此过程中
必须遵守：

1. **不要在句子中间停下等用户回话。**
   输出「现在去看 X」「下一步将做 Y」这类过渡句时，必须**同行或紧接着**
   发起工具调用。只输出一句计划而不附带任何工具调用，会让对话把控制权
   交还用户，表现为「对话中断」。
2. **一次失败要连续重试，不要中断。**
   命令报错（超时、字段名不对、参数缺漏）时，先读源码/实测定位，然后
   立刻发起下一次调用。连续失败 3 次以上才向用户说明并征求方向。
3. **只在三种情况下停**：
   - 任务全部完成，需要汇报结果；
   - 存在必须由用户决定的分支（用 `ask_user`）；
   - 真正的阻塞（如需要用户授权改 `~/.emacs.d/init.el`）。
4. **实测优先于推理。** 不要用「应该是」「我怀疑」代替一次 `emacs --batch`
   或 `emacsclient --eval` 验证。
