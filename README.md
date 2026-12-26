# leetcode-cn.el

在 Emacs 里写 [leetcode.cn](https://leetcode.cn) 题目的客户端：浏览题目列表、看题面、
拉模板写代码、本地运行样例、提交判题，解答按文件保存在本地目录里。

本项目是 [leetcode.el](https://github.com/kaiwk/leetcode.el)（作者 Wang Kai）针对
leetcode.cn 的**独立重新实现**：不 `require` 上游、不调用上游任何函数、不改动上游
文件。详见 [LICENSE](LICENSE) 中的说明。

要求 Emacs 27.1 及以上（内置 `sqlite` 模块可选，仅用于某些浏览器 cookie 路径），
以及 `transient`。

## 入口

`M-x leetcode-cn` 与 `C-c l` 都进 **dispatch 仪表盘**（`*leetcode-cn-dispatch*`），
它是一个独立的只读 buffer（不是 transient 弹窗），顶部是两行纯 ASCII 摘要：

```
leetcode.cn
===========

登录：<用户名> | cookie：浏览器
今日：<题号>. <标题> (<难度>) [已做/未做] | 进度：已做 N/总数

题目
  [P] 问题列表   [a] 每日一题
  [H] 登录状态

登录
  [L] 重新读取 cookie
  [C] 手工 cookie 文件

其他
  [g] 刷新摘要   [q] 退出
```

- 面板不用框线/emoji，宽度固定、不折行，窄窗口下也不会错位。
- 每项都是可点击按钮：`RET` 激活，或按方括号里的大写/小写键。
- 摘要取数失败时降级为 `?`，不影响打开。
- `进度` 只在已加载题目列表后才有数字（从内存里的列表统计），否则显示 `?`。
- 在 dispatch 里 `g` 重新取数重绘，`?` 打开操作菜单，`q` 退出。

dispatch 键位：`P` 问题列表、`a` 每日一题、`H` 登录状态、`L` 重读 cookie、
`C` 手工 cookie 文件、`g` 刷新摘要、`?` 菜单、`q` 退出。
（不绑 `h`：evil normal state 下 `h` 是左移，刻意让给 evil。）

## 安装

```elisp
(add-to-list 'load-path "/path/to/leetcode-cn")
(require 'leetcode-cn)
(global-set-key (kbd "C-c l") #'leetcode-cn-dispatch)
```

`C-c l` 与 `M-x leetcode-cn` 都是总入口（进 dispatch 仪表盘），也可以直接调：

| 命令 | 作用 |
| --- | --- |
| `M-x leetcode-cn` / `C-c l` | 打开 dispatch 仪表盘 |
| `M-x leetcode-cn-list-problems` | 直接打开题目列表 |
| `M-x leetcode-cn-daily` | 打开每日一题 |
| `M-x leetcode-cn-menu` | 当前缓冲区的上下文菜单 |

> 本包不会修改你的 `init.el`，上面几行需要你自己加。

## 登录 / Cookie

判题接口需要登录态（`LEETCODE_SESSION` + `csrftoken`），本包**不存密码**，只从本地
浏览器里读已有的 cookie。两种方式：

**方式一：自动从浏览器提取（推荐）**

```elisp
(setq leetcode-cn-cookie-script "/path/to/leetcode-cn-cookie.py")
```

脚本用 Python 3 解密 Chromium 系的加密 cookie（Chromium / Google Chrome / Edge /
Brave 等），产出单行 `LEETCODE_SESSION=xxx;csrftoken=yyy` 交给 Emacs。前提是你在
浏览器里已经登录过 leetcode.cn。

**方式二：手写 cookie 文件**

```elisp
(setq leetcode-cn-cookie-file "~/.emacs.d/leetcode-cn-cookies")
```

文件内容：

```
LEETCODE_SESSION=eyJhbGciOi...
csrftoken=l0tpzzB7PUx25pOBX5MhzYstP5NxBfv2
```

```sh
chmod 600 ~/.emacs.d/leetcode-cn-cookies
```

**验证与排错**

- 打开 dispatch 即可看到 `登录：<用户名> | cookie：<来源>` 摘要；`H`（`leetcode-cn-status`）查看更详细的状态。
- `L`（`leetcode-cn-clear-cookie-cache`）清掉内存缓存后重新读取。
- 自动提取失败时会以非零状态退出并在 stderr 说明原因，Emacs 侧只显示一眼摘要；
  需要细节时手动跑一遍脚本：

  ```sh
  python3 leetcode-cn-cookie.py
  ```

  Chromium 系在 Linux 上默认用 `peanuts` 作为加密口令（未启用系统密钥环时）；
  如果提示解密失败，可显式指定：

  ```sh
  LEETCODE_CN_OSCRYPT_PASSWORD=你的口令 python3 leetcode-cn-cookie.py
  ```

## 配置

```elisp
(setq leetcode-cn-directory "~/leetcode-cn")      ; 解答代码根目录
(setq leetcode-cn-prefer-language "python3")      ; 默认语言
(setq leetcode-cn-prefer-chinese t)               ; 优先中文题面
(setq leetcode-cn-per-page 100)                   ; 每页题目数
(setq leetcode-cn-python-command "python3")       ; 提取 cookie 用的解释器
```

**解答文件命名**：`<leetcode-cn-directory>/<题号>-<slug>.<扩展名>`，例如
`~/leetcode-cn/1-two-sum.py`。所有语言共用同一根目录，靠扩展名区分；同一题的不同
语言是不同文件，互不覆盖。

**默认语言从哪来**：leetcode.cn 网站没有「首选语言」这类站点设置（GraphQL 的
`userStatus` 里没有对应字段，设置页也没有该项），所以只能本地配置
`leetcode-cn-prefer-language`。包内默认是 `python3`；个人想用别的语言，在
`init.el` 里 `(setq leetcode-cn-prefer-language "rust")` 覆盖即可。
变量名带 `-cn-` 前缀，与上游 leetcode.el 的 `leetcode-prefer-language` 互不影响。

**切换语言会不会丢代码**：在解题缓冲区按 `C` 切语言时，如果当前缓冲区有**未保存的
改动**，会明确提示“将丢弃它（已保存到文件的内容不受影响）”并要求确认；取消则完全
保持原状。已保存到文件的内容永远不会被别的语言覆盖。

## 按键

### dispatch 仪表盘（`*leetcode-cn-dispatch*`）

| 键 | 命令 | 说明 |
| --- | --- | --- |
| `RET` | `push-button` | 激活光标处按钮 |
| `P` | `leetcode-cn-list-problems` | 问题列表 |
| `a` | `leetcode-cn-daily` | 每日一题 |
| `H` | `leetcode-cn-status` | 登录状态 |
| `L` | `leetcode-cn-clear-cookie-cache` | 重读 cookie |
| `C` | `leetcode-cn-open-cookie-file` | 手工 cookie 文件 |
| `g` | `leetcode-cn-dispatch-refresh` | 刷新摘要 |
| `?` | `leetcode-cn-menu` | 操作菜单（dispatch 里回落到本页） |
| `q` | `quit-window` | 关闭窗口 |

### 题目列表（`*leetcode-cn*`）

| 键 | 命令 | 说明 |
| --- | --- | --- |
| `RET` / `c` | `leetcode-cn-solve-current-problem` | 拉模板开始写 |
| `o` | `leetcode-cn-show-current-problem` | 打开题面 |
| `O` | `leetcode-cn-view-current-problem` | 在新窗口显示题面 |
| `b` | `leetcode-cn-open-in-browser` | 用浏览器打开 |
| `C` | `leetcode-cn-set-language` | 切换语言 |
| `t` | `leetcode-cn-set-filter-tag` | 按标签筛选（服务端） |
| `d` | `leetcode-cn-set-filter-difficulty` | 按难度筛选（服务端） |
| `s` / `/` | `leetcode-cn-set-filter-regex` | 按正则筛选 |
| `r` / `D` | `leetcode-cn-reset-filters` | 清空所有筛选并刷新 |
| `T` | `leetcode-cn-toggle-tags` | 显示/隐藏标签列 |
| `M` | `leetcode-cn-toggle-translation` | 中英文切换 |
| `g` | `leetcode-cn-refresh` | 刷新（下一页） |
| `G` | `leetcode-cn-refresh-force` | 强制刷新（重拉） |
| `y` | `leetcode-cn-daily` | 每日一题 |
| `H` | `leetcode-cn-status` | 登录状态 |
| `L` | `leetcode-cn-clear-cookie-cache` | 清 cookie 缓存 |
| `h` | `leetcode-cn-menu` | 列表上下文菜单 |
| `?` | `leetcode-cn-help` | 帮助 |
| `q` | `leetcode-cn-quit` | 退出 |

### 题面缓冲区（`*leetcode-cn-detail-<id>*`）

| 键 | 命令 | 说明 |
| --- | --- | --- |
| `c` | `leetcode-cn-solve-detail-problem` | 为本题打开解题布局 |
| `b` | `leetcode-cn-browse-detail-problem` | 浏览器打开 |
| `h` | `leetcode-cn-menu` | 题面上下文菜单 |
| `q` | `quit-window` | 关闭 |

### 解题缓冲区（代码 / 测试用例 / 判题结果）

代码缓冲区沿用语言自身的 major mode（`python-mode` / `rust-mode` …），本包只在
其上挂 `leetcode-cn-mode` 这个 minor mode，键位统一是 `C-c C-` 前缀：

| 键 | 命令 | 说明 |
| --- | --- | --- |
| `C-c C-t` | `leetcode-cn-run-tests` | 用题目样例运行（不提交） |
| `C-c C-s` | `leetcode-cn-submit` | 提交判题 |
| `C-c C-l` | `leetcode-cn-set-language` | 切换语言 |
| `C-c C-r` | `leetcode-cn-restore-layout` | 恢复四窗口解题布局 |
| `C-c C-h` | `leetcode-cn-menu` | 解题上下文菜单 |
| `C-c C-?` | `leetcode-cn-help` | 帮助 |
| `C-c C-o` | `leetcode-cn-open-in-browser` | 浏览器打开 |
| `C-c C-n` | `leetcode-cn-list-problems` | 回到题目列表 |
| `C-c C-y` | `leetcode-cn-daily` | 每日一题 |
| `C-c C-q` | `leetcode-cn-quit` | 退出 |
| `h` | `leetcode-cn-menu` | 同 `C-c C-h`（evil normal 下） |
| `C-x C-s` | `save-buffer` | 保存到解答文件 |

运行与提交的结果显示在 `*leetcode-cn-result-<id>*` 里，包含状态、耗时、内存占用、
输入输出对比、错误信息与标准输出；测试用例在 `*leetcode-cn-testcases-<id>*`。

### 上下文菜单（`h` / `C-c C-h`）

`leetcode-cn-menu` 按当前缓冲区类型分派到三个 transient 前缀：
`leetcode-cn-menu-problems`（列表）、`leetcode-cn-menu-solve`（解题）、
`leetcode-cn-menu-detail`（题面）；无法判断时回落到 dispatch。
每个菜单只列该上下文里真正可用的命令，不出现按了没反应的键。

## 可选配置

`leetcode-cn--lang-extensions` 与 `leetcode-cn--lang-modes` 是内部常量，决定语言
slug 对应的扩展名与 major mode；新增语言时改这两个表即可，文件命名与语法高亮都会
跟着变。

## 已知限制

- 只支持 leetcode.cn；leetcode.com 的接口结构不同。
- cookie 自动提取只覆盖 Chromium 系浏览器（Linux 路径），Firefox 的 cookie 库
  （`sqlite`）需自行导出后用「方式二」。
- 判题接口有个字段（`expected_lang`）总是返回 `cpp`，这是服务端行为，不影响结果。

## 与上游 leetcode.el 的差异

- 域名、GraphQL 查询、筛选参数、判题接口全部按 leetcode.cn 的实际结构重写
  （上游 `problemsetQuestionList` 在本站不可用，需改用 V2 版本）。
- 解答一律按文件保存，不依赖内存状态。
- 用 `transient` 上下文菜单替代上游的命令前缀，按键表见上。
- 总入口是独立 buffer 渲染的 dispatch 仪表盘（纯 ASCII 摘要 + 可点击按钮），
  不是弹窗菜单。
- 依赖收紧：不使用 `s`、`aio`、`log4e`。

## 许可

GPL-3.0-or-later，见 [LICENSE](LICENSE)。
