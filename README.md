# leetcode-cn.el

在 Emacs 里写 [leetcode.cn](https://leetcode.cn) 题目的客户端：浏览题目列表、看题面、
拉模板写代码、本地运行样例、提交判题，解答按文件保存在本地目录里。

本项目是 [leetcode.el](https://github.com/kaiwk/leetcode.el)（作者 Wang Kai）针对
leetcode.cn 的**独立重新实现**：不 `require` 上游、不调用上游任何函数、不改动上游
文件。详见 [LICENSE](LICENSE) 中的说明。

要求 Emacs 27.1 及以上（内置 `sqlite` 模块可选，仅用于某些浏览器 cookie 路径），
以及 `transient`。

## 安装

```elisp
(add-to-list 'load-path "/path/to/leetcode-cn")
(require 'leetcode-cn)
(global-set-key (kbd "C-c l") #'leetcode-cn-dispatch)
```

`C-c l` 是总入口，按下后弹出菜单。也可以直接调：

| 命令 | 作用 |
| --- | --- |
| `M-x leetcode-cn` | 打开题目列表 |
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

- `H`（`leetcode-cn-status`）查看当前登录状态、用户名、cookie 来源。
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

**切换语言会不会丢代码**：在解题缓冲区按 `C` 切语言时，如果当前缓冲区有**未保存的
改动**，会明确提示“将丢弃它（已保存到文件的内容不受影响）”并要求确认；取消则完全
保持原状。已保存到文件的内容永远不会被别的语言覆盖。

## 按键

### 题目列表

| 键 | 命令 | 说明 |
| --- | --- | --- |
| `RET` / `o` | `leetcode-cn-view-current-problem` | 查看题面 |
| `O` | `leetcode-cn-show-detail` | 在新窗口显示题面 |
| `b` | `leetcode-cn-open-in-browser` | 用浏览器打开 |
| `c` | `leetcode-cn-solve-current-problem` | 拉模板开始写 |
| `t` | `leetcode-cn-filter-tag` | 按标签筛选（服务端） |
| `d` | `leetcode-cn-filter-difficulty` | 按难度筛选（服务端） |
| `/` | `leetcode-cn-filter-regex` | 按正则筛选 |
| `D` | `leetcode-cn-reset-filter` | 清空所有筛选 |
| `T` | `leetcode-cn-toggle-tags` | 显示/隐藏标签列 |
| `M` | `leetcode-cn-toggle-chinese` | 中英文切换 |
| `g` | `leetcode-cn-refresh` | 加载下一页（追加） |
| `G` | `leetcode-cn-reload` | 从第一页重新加载 |
| `y` | `leetcode-cn-daily` | 每日一题 |
| `H` | `leetcode-cn-status` | 登录状态 |
| `L` | `leetcode-cn-clear-cookie-cache` | 清 cookie 缓存 |
| `h` | `leetcode-cn-menu` | 菜单 |
| `?` | `leetcode-cn-help` | 帮助 |
| `q` | `leetcode-cn-quit` | 退出 |

### 解题缓冲区

| 键 | 命令 | 说明 |
| --- | --- | --- |
| `r` | `leetcode-cn-run-tests` | 用题目样例运行（不提交） |
| `s` | `leetcode-cn-submit` | 提交判题 |
| `C` | `leetcode-cn-set-language` | 切换语言 |
| `C-x C-s` | `save-buffer` | 保存到解答文件 |
| `O` | `leetcode-cn-show-detail` | 显示题面 |
| `b` | `leetcode-cn-open-in-browser` | 浏览器打开 |
| `h` | `leetcode-cn-menu` | 菜单 |

运行与提交的结果显示在 `*leetcode-cn-result-<id>*` 里，包含状态、耗时、内存占用、
输入输出对比、错误信息与标准输出。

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
- 用 `transient` 菜单替代上游的命令前缀，按键表见上。
- 依赖收紧：不使用 `s`、`aio`、`log4e`。

## 许可

GPL-3.0-or-later，见 [LICENSE](LICENSE)。
