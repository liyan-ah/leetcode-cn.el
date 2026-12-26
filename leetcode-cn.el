;;; leetcode-cn.el --- LeetCode China (leetcode.cn) client  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  leetcode-cn.el contributors
;;               2021-2026  Wang Kai <emacs@kaiser.wang> (original leetcode.el)

;; Author: leetcode-cn.el contributors
;; Maintainer: leetcode-cn.el contributors
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1") (transient "0.3.0"))
;; Keywords: tools, convenience
;; URL: https://leetcode.cn

;; This file is NOT part of GNU Emacs.

;;; License:

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; 一个访问 leetcode.cn（力扣中国站）的 Emacs 客户端。
;;
;; 本包是 leetcode.el (https://github.com/kenoss/leetcode-emacs) 针对
;; leetcode.cn 的移植版。上游只支持 leetcode.com；两者 GraphQL schema
;; 有 6 处实质差异，本包全部适配（详见 `leetcode-cn--graphql' 附近注释）。
;;
;; 与上游的关系：上游把域名硬编码在 defconst 里（leetcode.el:289-290），
;; 无法通过 defcustom 覆盖，因此本包以 `leetcode-cn-' 前缀独立实现。
;; 两者可以同时安装，互不干扰。
;;
;; 登录态获取：leetcode.cn 的 `csrftoken' 只在 /graphql/ 响应中下发，
;; 需要真实浏览器会话。本包通过 `leetcode-cn-cookie.py' 从本机浏览器的
;; cookie 数据库直接读取（支持 Firefox 明文与 Chromium/Chrome 的
;; v10/v11 AES 加密），也支持手工写入 cookie 文件。
;;
;; 快速开始：
;;
;;   (add-to-list 'load-path "~/work/leetcode-cn")
;;   (require 'leetcode-cn)
;;   (global-set-key (kbd "C-c l") #'leetcode-cn-dispatch)
;;
;; 然后 M-x leetcode-cn 进入仪表盘（dispatch），在列表中按 `h' 唤出上下文菜单。

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'url)
(require 'tabulated-list)
(require 'subr-x)
(require 'transient)
(require 'shr)

;;; --------------------------------------------------------------------
;;; 可自定义项
;;; --------------------------------------------------------------------

(defgroup leetcode-cn nil
  "LeetCode China (leetcode.cn) client."
  :group 'tools
  :prefix "leetcode-cn-")

(defconst leetcode-cn--lang-extensions
  '(("cpp" . "cpp") ("java" . "java") ("python3" . "py") ("python" . "py")
    ("c" . "c") ("csharp" . "cs") ("javascript" . "js") ("typescript" . "ts")
    ("golang" . "go") ("rust" . "rs") ("kotlin" . "kt") ("swift" . "swift")
    ("ruby" . "rb") ("php" . "php") ("scala" . "scala") ("dart" . "dart")
    ("elixir" . "ex") ("erlang" . "erl") ("racket" . "rkt")
    ("cangjie" . "cj"))
  "语言 slug 到文件扩展名的映射。")

(defcustom leetcode-cn-prefer-language "python3"
  "默认使用的编程语言 slug。
可选值见 `leetcode-cn-lang-suffixes' 的 key，例如 python3、cpp、rust。"
  :type 'string
  :group 'leetcode-cn)

(defcustom leetcode-cn-prefer-chinese t
  "是否优先显示中文题面与标题。
leetcode.cn 同时提供 `translatedTitle'/`translatedContent'（中文）与
`title'/`content'（英文）。非 nil 时优先中文，缺失则回退英文。
可在列表中用 `M' 键切换。"
  :type 'boolean
  :group 'leetcode-cn)

(defcustom leetcode-cn-directory "~/leetcode-cn"
  "解答代码的根目录。
解题缓冲区会与 `<根目录>/<题号>-<slug>.<扩展名>' 关联（见
`leetcode-cn-solution-file'），`C-x C-s' 即保存到此文件。
所有语言共用同一根目录，不同语言靠扩展名区分。"
  :type 'directory
  :group 'leetcode-cn)

(defun leetcode-cn-solution-file (id slug lang)
  "返回题目 ID/SLUG 在 LANG 下的解答文件路径。
文件名形如 `1-two-sum.py'，放在 `leetcode-cn-directory' 下。"
  (let* ((ext (or (cdr (assoc lang leetcode-cn--lang-extensions)) "txt"))
         (name (format "%s-%s.%s" id slug ext)))
    (expand-file-name name (expand-file-name leetcode-cn-directory))))

(defun leetcode-cn--ensure-directory ()
  "确保 `leetcode-cn-directory' 存在。"
  (let ((dir (expand-file-name leetcode-cn-directory)))
    (unless (file-directory-p dir)
      (make-directory dir t))
    dir))

(defcustom leetcode-cn-per-page 100
  "题目列表每次加载的条目数。"
  :type 'integer
  :group 'leetcode-cn)

(defcustom leetcode-cn-python-command "python3"
  "用于提取浏览器 cookie 的 Python 3 可执行文件。
留空或指向不存在的程序时，本包会依次尝试 python3、python 与常见绝对路径。
只在需要读取浏览器 cookie 时才会用到 Python；若你使用
`leetcode-cn-cookie-file'，可以不装 Python。"
  :type 'string
  :group 'leetcode-cn)

(defcustom leetcode-cn-cookie-script
  (expand-file-name "leetcode-cn-cookie.py"
                    (file-name-directory
                     (or load-file-name buffer-file-name default-directory)))
  "cookie 提取脚本的路径。"
  :type 'file
  :group 'leetcode-cn)

(defcustom leetcode-cn-cookie-file
  (expand-file-name "leetcode-cn-cookies" user-emacs-directory)
  "手工 cookie 文件路径。
若此文件存在，则优先使用它，不调用 Python 脚本。
文件内容应为单行或多行 `NAME=VALUE'，例如：

    LEETCODE_SESSION=eyJhbGciOi...
    csrftoken=l0tpzzB7PUx25pOBX5MhzYstP5NxBfv2

也可以用分号分隔：`LEETCODE_SESSION=xxx; csrftoken=yyy'。
注意把文件权限设为 600。"
  :type 'file
  :group 'leetcode-cn)

;;; --------------------------------------------------------------------
;;; 常量：域名与端点
;;; --------------------------------------------------------------------

(defconst leetcode-cn--domain "leetcode.cn")
(defconst leetcode-cn--url-base "https://leetcode.cn")
(defconst leetcode-cn--url-graphql (concat leetcode-cn--url-base "/graphql/"))
(defconst leetcode-cn--url-login (concat leetcode-cn--url-base "/accounts/login/"))

(defconst leetcode-cn--cookie-csrftoken "csrftoken")
(defconst leetcode-cn--cookie-session "LEETCODE_SESSION")

(defconst leetcode-cn--user-agent
  "Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0"
  "请求使用的 User-Agent。")

(defconst leetcode-cn--lang-suffixes
  '(("c" . ".c") ("cpp" . ".cpp") ("csharp" . ".cs")
    ("dart" . ".dart") ("elixir" . ".ex") ("erlang" . ".erl")
    ("golang" . ".go") ("java" . ".java") ("javascript" . ".js")
    ("kotlin" . ".kt") ("php" . ".php") ("python" . ".py")
    ("python3" . ".py") ("racket" . ".rkt") ("ruby" . ".rb")
    ("rust" . ".rs") ("scala" . ".scala") ("swift" . ".swift")
    ("typescript" . ".ts") ("mysql" . ".sql") ("mssql" . ".sql")
    ("oraclesql" . ".sql"))
  "语言 slug 到文件后缀的映射（实测 leetcode.cn 与 .com 一致）。")

(defconst leetcode-cn--all-difficulties '("Easy" "Medium" "Hard"))

(defconst leetcode-cn--difficulty-zh
  '(("Easy" . "简单") ("Medium" . "中等") ("Hard" . "困难"))
  "难度中文名。")

;;; --------------------------------------------------------------------
;;; 数据结构
;;; --------------------------------------------------------------------

(cl-defstruct leetcode-cn-snippet
  "代码模板。"
  lang lang-slug code)

(cl-defstruct leetcode-cn-problem
  "一道题目。
:id         题号（字符串，前端题号）
:title      题目标题
:title-slug URL slug
:difficulty Easy/Medium/Hard
:paid-only  是否付费
:tags       标签列表
:content    题面 HTML
:snippets   代码模板列表
:testcases  示例测试用例"
  status id title title-slug difficulty paid-only
  tags content snippets testcases ac-rate)

(cl-defstruct leetcode-cn-problems
  "题目列表。"
  total has-more problems)

(defvar leetcode-cn--user nil
  "当前登录用户信息 alist，nil 表示未登录。")

(defvar leetcode-cn--problems (make-leetcode-cn-problems)
  "当前题目列表。")

(defvar leetcode-cn--filter-tag nil
  "按标签过滤。")
(defvar leetcode-cn--filter-difficulty nil
  "按难度过滤：easy/medium/hard 或 nil。")
(defvar leetcode-cn--filter-regex nil
  "按正则过滤题名。")

(defconst leetcode-cn--buffer-name "*leetcode-cn*")
(defconst leetcode-cn--ok-mark "✓")

(defface leetcode-cn-easy-face
  '((t (:foreground "#5CB85C")))
  "难度「简单」的颜色。"
  :group 'leetcode-cn)

(defface leetcode-cn-medium-face
  '((t (:foreground "#F0AD4E")))
  "难度「中等」的颜色。"
  :group 'leetcode-cn)

(defface leetcode-cn-hard-face
  '((t (:foreground "#D9534E")))
  "难度「困难」的颜色。"
  :group 'leetcode-cn)

(defface leetcode-cn-ok-face
  '((t (:foreground "#5CB85C")))
  "已通过标记的颜色。"
  :group 'leetcode-cn)

(defface leetcode-cn-paid-face
  '((t (:foreground "gold")))
  "付费题标记的颜色。"
  :group 'leetcode-cn)

;;; --------------------------------------------------------------------
;;; Cookie 层
;;; --------------------------------------------------------------------
;;
;; 设计要点：
;;   1. 手工 cookie 文件优先（无需 Python，便于离线/受限环境）。
;;   2. 否则调用 python3 脚本从浏览器读取。
;;   3. 找不到 python3 时必须给出**明确可操作**的中文提示，而不是
;;      抛出 "Searching for program: No such file or directory"。
;;   4. 脚本的 stderr 原样回显给用户，便于排错。

(defun leetcode-cn--executable-p (cmd)
  "CMD 是否是可执行的绝对路径或 PATH 中的程序。"
  (and (stringp cmd)
       (not (string-empty-p cmd))
       (if (file-name-absolute-p cmd)
           (file-executable-p cmd)
         (executable-find cmd))))

(defun leetcode-cn--python3-candidates ()
  "候选的 Python 3 命令列表。"
  (delete-dups
   (delq nil
         (list leetcode-cn-python-command
               "python3" "python"
               "/usr/bin/python3" "/usr/local/bin/python3"
               "/opt/homebrew/bin/python3"))))

(defun leetcode-cn--python3-version (cmd)
  "返回 CMD 的主版本号（整数）；失败返回 nil。"
  (when (leetcode-cn--executable-p cmd)
    (ignore-errors
      (let ((out (string-trim
                  (shell-command-to-string
                   (format "%s -c 'import sys;print(sys.version_info[0])' 2>/dev/null"
                           (shell-quote-argument cmd))))))
        (when (string-match "\\`\\([0-9]+\\)\\'" out)
          (string-to-number (match-string 1 out)))))))

(defun leetcode-cn--find-python3 ()
  "找到可用的 Python 3 命令，找不到返回 nil。"
  (cl-find-if (lambda (cmd) (eql 3 (leetcode-cn--python3-version cmd)))
              (leetcode-cn--python3-candidates)))

(defun leetcode-cn--python3-missing-error ()
  "报告「找不到 python3」并给出可操作的补救办法。"
  (user-error
   "未找到可用的 python3，无法读取浏览器登录状态。

本功能需要 Python 3 来解密浏览器 cookie。请任选一种方式解决：

  1. 安装 Python 3（推荐）：
       sudo apt install python3        ; Debian/Ubuntu
       sudo dnf install python3        ; Fedora
       brew install python3            ; macOS
     然后 M-x leetcode-cn 重试。

  2. 不装 Python，手工提供 cookie：
     在浏览器登录 https://leetcode.cn 后，用开发者工具
     (F12 → Application/存储 → Cookie) 复制以下两项，
     写入文件 %s ：

         LEETCODE_SESSION=<值>
         csrftoken=<值>

     然后执行 chmod 600 该文件。

  3. 若 python3 装在非标准位置，设置变量：
       (setq leetcode-cn-python-command \"/your/path/to/python3\")"
   leetcode-cn-cookie-file))

(defun leetcode-cn--parse-cookie-string (str)
  "把 \"a=1; b=2\" 或 \"a=1\\nb=2\" 解析成 alist。
只接受 HTTP header 中合法的 cookie 名，避免把脚本的诊断输出
（如 \"[info] ...\"）误当成 cookie。"
  (let (result)
    (dolist (pair (split-string (or str "") "[;&\n\r]+" t "[ \t]+"))
      (when (string-match "\\`\\([A-Za-z0-9_.-]+\\)=\\(.*\\)\\'" pair)
        (push (cons (match-string 1 pair) (match-string 2 pair)) result)))
    (nreverse result)))

(defun leetcode-cn--read-cookie-file ()
  "读取 `leetcode-cn-cookie-file'，返回 alist 或 nil。"
  (when (file-readable-p leetcode-cn-cookie-file)
    (with-temp-buffer
      (insert-file-contents leetcode-cn-cookie-file)
      (let ((alist (leetcode-cn--parse-cookie-string (buffer-string))))
        (when (assoc leetcode-cn--cookie-session alist)
          alist)))))

(defun leetcode-cn--read-cookie-from-browser ()
  "调用 python3 脚本从浏览器读取 cookie，返回 alist 或 nil。"
  (let ((py (leetcode-cn--find-python3)))
    (unless py (leetcode-cn--python3-missing-error))
    (unless (file-readable-p leetcode-cn-cookie-script)
      (user-error "找不到 cookie 脚本：%s" leetcode-cn-cookie-script))
    (with-temp-buffer
      ;; 注意：call-process-shell-command 会把子进程 stderr 一并送进
      ;; 当前 buffer，因此必须显式 2>/dev/null，否则脚本的诊断信息
      ;; 会被误当成 cookie 键值。
      (let* ((cmd (format "%s %s --domain %s 2>/dev/null"
                          (shell-quote-argument py)
                          (shell-quote-argument leetcode-cn-cookie-script)
                          leetcode-cn--domain))
             (code (call-process-shell-command cmd nil t nil))
             (out (buffer-string)))
        (unless (eql code 0)
          (user-error
           "读取浏览器 cookie 失败（退出码 %s）：\n%s\n\n请确认已在浏览器登录 https://%s"
           code (string-trim out) leetcode-cn--domain))
        (leetcode-cn--parse-cookie-string out)))))

(defvar leetcode-cn--cookie-cache nil
  "缓存的 cookie alist。")

(defun leetcode-cn--cookies (&optional force)
  "获取 cookie alist。
先读 `leetcode-cn-cookie-file'，再回退到浏览器。FORCE 时忽略缓存。"
  (or (and (not force) leetcode-cn--cookie-cache)
      (setq leetcode-cn--cookie-cache
            (or (leetcode-cn--read-cookie-file)
                (leetcode-cn--read-cookie-from-browser)))))

(defun leetcode-cn--cookie-get (key &optional force)
  "取指定 cookie 值。"
  (cdr (assoc key (leetcode-cn--cookies force))))

(defun leetcode-cn--clear-cookie-cache ()
  "清除 cookie 缓存，下次请求时重新读取。"
  (interactive)
  (setq leetcode-cn--cookie-cache nil)
  (message "leetcode-cn: cookie 缓存已清除"))

;;; --------------------------------------------------------------------
;;; HTTP / GraphQL 层
;;; --------------------------------------------------------------------

(defun leetcode-cn--cookie-header ()
  "构造 Cookie 请求头。"
  (let ((session (leetcode-cn--cookie-get leetcode-cn--cookie-session))
        (csrf (leetcode-cn--cookie-get leetcode-cn--cookie-csrftoken)))
    (string-join
     (delq nil
           (list (and session (format "%s=%s"
                                      leetcode-cn--cookie-session session))
                 (and csrf (format "%s=%s"
                                   leetcode-cn--cookie-csrftoken csrf))))
     "; ")))

(defun leetcode-cn--graphql (query &optional variables operation-name)
  "向 leetcode.cn 发送 GraphQL 请求，返回解析后的 JSON alist。
QUERY 为查询字符串，VARIABLES 为 alist，OPERATION-NAME 为操作名。"
  (let* ((payload (json-encode
                   (append
                    `(("query" . ,query))
                    (and variables `(("variables" . ,variables)))
                    (and operation-name `(("operationName" . ,operation-name))))))
         (url-request-method "POST")
         (url-request-extra-headers
          `(("Content-Type" . "application/json")
            ("User-Agent" . ,leetcode-cn--user-agent)
            ("Referer" . ,(concat leetcode-cn--url-base "/problemset/"))
            ("x-csrftoken" . ,(or (leetcode-cn--cookie-get
                                   leetcode-cn--cookie-csrftoken)
                                  ""))
            ("Cookie" . ,(leetcode-cn--cookie-header))))
         (url-request-data (encode-coding-string payload 'utf-8)))
    (with-current-buffer
        (url-retrieve-synchronously leetcode-cn--url-graphql t t 30)
      (unwind-protect
          (progn
            (goto-char (point-min))
            (unless (search-forward "\n\n" nil t)
              (error "leetcode-cn: 响应缺少 HTTP 头"))
            (let* ((body (decode-coding-string
                          (buffer-substring-no-properties (point) (point-max))
                          'utf-8))
                   (json (json-parse-string body :object-type 'alist
                                            :array-type 'list
                                            :null-object nil
                                            :false-object nil)))
              (when-let ((errors (alist-get 'errors json)))
                (error "leetcode-cn GraphQL 错误：%s"
                       (alist-get 'message (car errors))))
              (alist-get 'data json)))
        (kill-buffer (current-buffer))))))

(defun leetcode-cn--query-global-data ()
  "查询登录状态。
注意：leetcode.cn 的 userStatus 没有 userId 字段，而 leetcode.com 有。
若照搬 .com 的查询会直接报错，故此处只取存在的字段。"
  (leetcode-cn--graphql
   "query globalData { userStatus { isSignedIn username isPremium } }"))

(defun leetcode-cn-login-p ()
  "是否已登录。"
  (interactive)
  (let* ((data (leetcode-cn--query-global-data))
         (status (alist-get 'userStatus data)))
    (setq leetcode-cn--user status)
    (and status (eq t (alist-get 'isSignedIn status)))))

(defun leetcode-cn--require-login ()
  "若未登录则报错。"
  (unless (leetcode-cn-login-p)
    (user-error "尚未登录 leetcode.cn。请先在浏览器登录 https://%s，然后 M-x leetcode-cn-clear-cookie-cache"
                leetcode-cn--domain)))

;;; --------------------------------------------------------------------
;;; 题目列表
;;; --------------------------------------------------------------------

(defconst leetcode-cn--category-slug "all-code-essentials"
  "题库分类。leetcode.cn 的 V2 列表接口必须传此值。
实测：传 nil 会报错或返回空。")

(defconst leetcode-cn--list-query
  "query problemsetQuestionListV2($categorySlug: String, $limit: Int, $skip: Int, $filters: QuestionFilterInput, $searchKeyword: String, $sortBy: QuestionSortByInput) {
  problemsetQuestionListV2(
    categorySlug: $categorySlug
    limit: $limit
    skip: $skip
    filters: $filters
    searchKeyword: $searchKeyword
    sortBy: $sortBy
  ) {
    totalLength
    finishedLength
    hasMore
    questions {
      questionFrontendId
      titleSlug
      title
      translatedTitle
      difficulty
      status
      paidOnly
      acRate
      topicTags { slug name nameTranslated }
    }
  }
}"
  "题目列表查询。

与 leetcode.com 的差异（均已实测）：
  * filters 的类型是 QuestionFilterInput，不是 QuestionListFilterInput；
  * filters 内除 filterCombineType 外的每个过滤器都需要 operator 字段，
    且标签过滤的键名是 topicSlugs（不是 slugs/slug/tagSlugs）；
  * categorySlug 不能为 nil，必须是 \"all-code-essentials\"；
  * topicTags 的中文字段是 nameTranslated，不是 translatedName；
  * difficulty 返回全大写（EASY/MEDIUM/HARD），而 todayRecord 返回
    首字母大写（Easy/Medium/Hard），故统一用 `leetcode-cn--normalize-difficulty'；
  * 非 V2 的 problemsetQuestionList 返回的 QuestionLightNode 不含
    questionFrontendId，不可用，故只用 V2。")

(defconst leetcode-cn--sort-by
  '((sortField . "CUSTOM") (sortOrder . "ASCENDING"))
  "排序参数，与网页端一致。")

(defun leetcode-cn--build-filters ()
  "构造 filters 对象。
leetcode.cn 要求 filterCombineType 必填，且各过滤器的 operator 必填。"
  (append
   `((filterCombineType . "ALL"))
   ;; 状态过滤：空数组表示不过滤
   `((statusFilter . ((questionStatuses . [])
                      (operator . "IS"))))
   ;; 难度过滤
   `((difficultyFilter . ((difficulties . ,(if leetcode-cn--filter-difficulty
                                              (vector (upcase leetcode-cn--filter-difficulty))
                                            []))
                          (operator . "IS"))))
   ;; 标签过滤
   `((topicFilter . ((topicSlugs . ,(if leetcode-cn--filter-tag
                                       (vector leetcode-cn--filter-tag)
                                     []))
                     (operator . "IS"))))))

(defun leetcode-cn--list-variables (skip)
  "构造列表查询变量。SKIP 为偏移量。"
  `((categorySlug . ,leetcode-cn--category-slug)
    (limit . ,leetcode-cn-per-page)
    (skip . ,skip)
    (filters . ,(leetcode-cn--build-filters))
    (searchKeyword . "")
    (sortBy . ,leetcode-cn--sort-by)))

(defun leetcode-cn--normalize-difficulty (s)
  "把难度字符串统一成 Easy/Medium/Hard。
列表接口返回 EASY，每日一题返回 Easy，必须归一否则着色会失效。"
  (when (and s (stringp s))
    (let ((lower (downcase s)))
      (cond ((string= lower "easy") "Easy")
            ((string= lower "medium") "Medium")
            ((string= lower "hard") "Hard")
            (t s)))))

(defun leetcode-cn--json-array->list (v)
  "把 json-parse-string 返回的 vector 转成 list（若已是 list 则原样返回）。"
  (cond ((vectorp v) (append v nil))
        ((listp v) v)
        (t nil)))

(defun leetcode-cn--fetch-problems (&optional skip)
  "拉取一页题目，返回 `leetcode-cn-problems'。
SKIP 为偏移量，默认 0。"
  (let* ((data (leetcode-cn--graphql leetcode-cn--list-query
                                    (leetcode-cn--list-variables (or skip 0))
                                    "problemsetQuestionListV2"))
         (lst (alist-get 'problemsetQuestionListV2 data)))
    (unless lst
      (user-error "leetcode-cn: 列表接口返回空数据"))
    (make-leetcode-cn-problems
     :total (or (alist-get 'totalLength lst) 0)
     :has-more (eq t (alist-get 'hasMore lst))
     :problems
     (mapcar
      (lambda (q)
        (make-leetcode-cn-problem
         :id (alist-get 'questionFrontendId q)
         :title (if leetcode-cn-prefer-chinese
                    (or (alist-get 'translatedTitle q)
                        (alist-get 'title q))
                  (alist-get 'title q))
         :title-slug (alist-get 'titleSlug q)
         :difficulty (leetcode-cn--normalize-difficulty
                      (alist-get 'difficulty q))
         :status (alist-get 'status q)
         :paid-only (eq t (alist-get 'paidOnly q))
         :ac-rate (alist-get 'acRate q)
         ;; 关键：列表接口的 tags 必须保留 slug，不能只存显示名。
         ;; 服务端按标签过滤时 topicSlugs 要的是英文 slug（如 "array"），
         ;; 传中文名（"数组"）服务端不报错但会静默过滤失效。
         ;; 这里与详情接口统一成 (SLUG . 显示名) 的 cons。
         :tags (mapcar (lambda (tag)
                         (cons (alist-get 'slug tag)
                               (if leetcode-cn-prefer-chinese
                                   (or (alist-get 'nameTranslated tag)
                                       (alist-get 'name tag))
                                 (alist-get 'name tag))))
                       (leetcode-cn--json-array->list
                        (alist-get 'topicTags q)))))
      (leetcode-cn--json-array->list (alist-get 'questions lst))))))

;;; --------------------------------------------------------------------
;;; transient 菜单（magit 风格）
;;; --------------------------------------------------------------------

(transient-define-prefix leetcode-cn-menu-problems ()
  "题目列表里的操作菜单（`h'）。
只列列表里真正可用的项，不出现「运行 / 提交」这类需要代码缓冲区的死键。"
  [["题目"
    ("RET" "开始做题" leetcode-cn-solve-current-problem)
    ("o" "打开题面" leetcode-cn-show-current-problem)
    ("b" "浏览器打开" leetcode-cn-open-in-browser)
    ("C" "切换语言" leetcode-cn-set-language)]
   ["过滤"
    ("t" "标签过滤" leetcode-cn-set-filter-tag)
    ("d" "难度过滤" leetcode-cn-set-filter-difficulty)
    ("s" "正则过滤" leetcode-cn-set-filter-regex)
    ("r" "重置过滤" leetcode-cn-reset-filters)]
   ["视图"
    ("T" "标签列开关" leetcode-cn-toggle-tags)
    ("M" "中英文切换" leetcode-cn-toggle-translation)
    ("g" "刷新" leetcode-cn-refresh)
    ("G" "强制刷新" leetcode-cn-refresh-force)]
   ["其他"
    ("a" "每日一题" leetcode-cn-daily)
    ("H" "登录状态" leetcode-cn-status)
    ("q" "退出" leetcode-cn-quit)]])

(transient-define-prefix leetcode-cn-menu-solve ()
  "解题缓冲区里的操作菜单（`h'）。"
  [["解题"
    ("c" "运行测试" leetcode-cn-run-tests)
    ("s" "提交" leetcode-cn-submit)
    ("l" "切换语言" leetcode-cn-set-language)]
   ["布局"
    ("r" "恢复解题布局" leetcode-cn-restore-layout)
    ("o" "浏览器打开" leetcode-cn-open-in-browser)]
   ["其他"
    ("a" "每日一题" leetcode-cn-daily)
    ("H" "登录状态" leetcode-cn-status)
    ("q" "退出" leetcode-cn-quit)]])

(transient-define-prefix leetcode-cn-menu-detail ()
  "题面缓冲区里的操作菜单（`h'）。"
  [["题目"
    ("c" "开始做题" leetcode-cn-solve-detail-problem)
    ("b" "浏览器打开" leetcode-cn-browse-detail-problem)]
   ["其他"
    ("a" "每日一题" leetcode-cn-daily)
    ("H" "登录状态" leetcode-cn-status)
    ("q" "退出" leetcode-cn-quit)]])

(defun leetcode-cn-menu ()
  "按当前缓冲区类型打开对应操作菜单（列表 / 解题 / 题面）。
统一入口是 `h' 与 `C-c C-h'；不同上下文调到不同的 transient 前缀，
避免出现按了没反应的键。无法判断上下文时回退到 dispatch。"
  (interactive)
  (cond
   ((derived-mode-p 'leetcode-cn--problems-mode) (leetcode-cn-menu-problems))
   ((bound-and-true-p leetcode-cn--buffer-detail) (leetcode-cn-menu-solve))
   ((derived-mode-p 'leetcode-cn--detail-mode) (leetcode-cn-menu-detail))
   (t (leetcode-cn-dispatch))))

;;; --------------------------------------------------------------------
;;; dispatch 摘要（纯 ASCII、失败降级、不发新请求的格式化层）
;;;
;;; 设计要点：
;;;   1. 摘要只用 ASCII 字面量排版（`|' `/' `[' `]' `-' 数字），
;;;      不引入框线/emoji，保证终端与窄窗口下宽度稳定。
;;;   2. 任何一项取数失败都只降级为 `?'，绝不让菜单打不开。
;;;   3. 复用已登录查询 `leetcode-cn--query-global-data' 与
;;;      `leetcode-cn--fetch-daily'，不新增接口。
;;; --------------------------------------------------------------------

(defun leetcode-cn--user-status ()
  "返回 `userStatus' alist（缓存在 `leetcode-cn--user'）。
失败时返回 nil（不抛错），供 dispatch 摘要降级使用。"
  (condition-case nil
      (let* ((data (leetcode-cn--query-global-data))
             (status (alist-get 'userStatus data)))
        (setq leetcode-cn--user status)
        (and status (alist-get 'isSignedIn status) status))
    (error nil)))

(defun leetcode-cn--cookie-source-label ()
  "当前 cookie 来源的纯 ASCII 标签：`手工文件' 或 `浏览器'。"
  (if (and (boundp 'leetcode-cn-cookie-file)
           (stringp leetcode-cn-cookie-file)
           (file-exists-p leetcode-cn-cookie-file))
      "手工文件"
    "浏览器"))

(defun leetcode-cn--dispatch-login-summary ()
  "返回一行纯 ASCII 的登录状态摘要。
形如 `登录：liyan (会员) | cookie：浏览器'；未登录时为 `登录：未登录'，
取数失败时为 `登录：?'。"
  (let ((status (leetcode-cn--user-status)))
    (condition-case nil
        (if status
            (format "登录：%s%s | cookie：%s"
                    (or (alist-get 'username status) "?")
                    (if (eq t (alist-get 'isPremium status)) " (会员)" "")
                    (leetcode-cn--cookie-source-label))
          "登录：未登录")
      (error "登录：?"))))

(defun leetcode-cn--dispatch-daily-summary ()
  "返回一行纯 ASCII 的每日一题摘要。
形如 `今日：1. 两数之和 (简单) [未做]'；取数失败时为 `今日：?'。"
  (condition-case nil
      (let ((p (leetcode-cn--fetch-daily)))
        (if p
            (format "今日：%s. %s (%s) [%s]"
                    (leetcode-cn-problem-id p)
                    (leetcode-cn-problem-title p)
                    (or (cdr (assoc (leetcode-cn-problem-difficulty p)
                                    leetcode-cn--difficulty-zh))
                        (leetcode-cn-problem-difficulty p))
                    (if (string= (leetcode-cn-problem-status p) "SOLVED")
                        "已做" "未做"))
          "今日：?"))
    (error "今日：?")))

(defun leetcode-cn--dispatch-progress-summary ()
  "返回一行纯 ASCII 的已做题数摘要（取自已加载的题目列表，不额外请求）。
未登录时显示 `进度：未登录'；列表尚未加载时为 `进度：?'。"
  (let ((status (leetcode-cn--user-status)))
    (cond
     ((null status) "进度：未登录")
     ((and (boundp 'leetcode-cn--accumulated) leetcode-cn--accumulated)
      (let ((solved (cl-count-if (lambda (p)
                                   (string= (leetcode-cn-problem-status p) "SOLVED"))
                                 leetcode-cn--accumulated)))
        (format "进度：已做 %d/%s" solved
                (or (and (leetcode-cn-problems-total leetcode-cn--problems)
                         (leetcode-cn-problems-total leetcode-cn--problems))
                    "?"))))
     (t "进度：?"))))

(defun leetcode-cn--dispatch-summary-string ()
  "把 dispatch 的两行摘要拼成一个字符串（交给 transient 的 `description'）。"
  (concat (leetcode-cn--dispatch-login-summary) "\n"
          (leetcode-cn--dispatch-daily-summary) " | "
          (leetcode-cn--dispatch-progress-summary)))

(defconst leetcode-cn--dispatch-buffer-name "*leetcode-cn-dispatch*"
  "dispatch 仪表盘缓冲区名。")

(defvar leetcode-cn--dispatch-mode-map
  (let ((map (make-sparse-keymap)))
    ;; 不能用 suppress-keymap：RET / TAB 会用来激活按钮。
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "P") #'leetcode-cn-list-problems)
    (define-key map (kbd "a") #'leetcode-cn-daily)
    (define-key map (kbd "H") #'leetcode-cn-status)
    (define-key map (kbd "L") #'leetcode-cn-clear-cookie-cache)
    (define-key map (kbd "C") #'leetcode-cn-open-cookie-file)
    (define-key map (kbd "g") #'leetcode-cn-dispatch-refresh)
    ;; h 在 evil 下是左移，这里不抢。
    ;; 按当前上下文的操作菜单回到 `leetcode-cn-menu'（dispatch 里回落到本页）。
    (define-key map (kbd "?") #'leetcode-cn-menu)
    map)
  "dispatch 仪表盘（`leetcode-cn--dispatch-mode'）的键位。

刻意不再绑定 `h'：evil 的 normal state 会把 `h' 当作左移，
（见 `leetcode-cn--evil-adopt-keymap' 会清掉 local-map 里的 h），
旧 transient 时代 `h' 是重开 dispatch，改成 buffer 后不需要了。")

(define-derived-mode leetcode-cn--dispatch-mode special-mode "LC-CN Dispatch"
  "leetcode.cn 仪表盘模式：只读 buffer，纯 ASCII 渲染。

按钮用 `insert-text-button' 做成可点击项，RET 激活；键位与 transient
菜单同键（P/a/H/L/C/g/q），便于从旧 transient 迁移。
不用 transient 的原因：transient 弹窗太窄，摘要放两行就很挤。"
  ;; 固定视觉宽度，不折行：ASCII 面板按列对齐才稳定。
  (setq-local truncate-lines t)
  (hl-line-mode 1)
  ;; 不开 `leetcode-cn-mode'：它的 minor map 优先级高于 local map，会把
  ;; dispatch 的 P/a/g/q/? 抢成列表键位。这里只用自己的 map 就够。
  (leetcode-cn--evil-adopt-keymap leetcode-cn--dispatch-mode-map))

(defun leetcode-cn--dispatch-button (label command &optional help-echo)
  "插入一个文本按钮：LABEL 显示文字，COMMAND 通过 `call-interactively' 调用。"
  (insert-text-button label
                      'action (lambda (_btn) (call-interactively command))
                      'follow-link t
                      'help-echo (or help-echo (format "call %s" command))))

(defun leetcode-cn--dispatch-render ()
  "把 dispatch 仪表盘渲染进 `leetcode-cn--dispatch-buffer-name'，返回它。"
  (let ((buf (get-buffer-create leetcode-cn--dispatch-buffer-name)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "leetcode.cn\n")
        (insert "===========\n\n")
        ;; 摘要：登录 + cookie 来源
        (insert (leetcode-cn--dispatch-login-summary) "\n")
        ;; 每日一题 + 进度
        (insert (leetcode-cn--dispatch-daily-summary) " | "
                (leetcode-cn--dispatch-progress-summary) "\n\n")
        ;; 入口
        (insert "题目\n")
        (insert "  ")
        (leetcode-cn--dispatch-button "[P] 问题列表" 'leetcode-cn-list-problems)
        (insert "   ")
        (leetcode-cn--dispatch-button "[a] 每日一题" 'leetcode-cn-daily)
        (insert "\n  ")
        (leetcode-cn--dispatch-button "[H] 登录状态" 'leetcode-cn-status)
        (insert "\n\n")
        (insert "登录\n")
        (insert "  ")
        (leetcode-cn--dispatch-button "[L] 重新读取 cookie" 'leetcode-cn-clear-cookie-cache)
        (insert "\n  ")
        (leetcode-cn--dispatch-button "[C] 手工 cookie 文件" 'leetcode-cn-open-cookie-file)
        (insert "\n\n")
        (insert "其他\n")
        (insert "  ")
        (leetcode-cn--dispatch-button "[g] 刷新摘要" 'leetcode-cn-dispatch-refresh)
        (insert "   ")
        (leetcode-cn--dispatch-button "[q] 退出" 'quit-window)
        (insert "\n"))
      ;; 先把 mode 装好（special-mode 只改本地 map / read-only，不动正文），
      ;; 再回到开头；两步都要在 with-current-buffer 里，否则会作用到别的 buffer。
      (leetcode-cn--dispatch-mode)
      (goto-char (point-min)))
    buf))

(defun leetcode-cn-dispatch-refresh ()
  "重新取数并重绘 dispatch 仪表盘（保持光标位置尽量不动）。"
  (interactive)
  (let ((line (line-number-at-pos)))
    (leetcode-cn--dispatch-render)
    (goto-char (point-min))
    (forward-line (1- line))))

(defun leetcode-cn-dispatch-help ()
  "在消息区显示 dispatch 仪表盘的键位（选中按钮后 RET 等价于对应键）。"
  (interactive)
  (message "P 问题列表 | a 每日一题 | H 登录状态 | L 重新读取 cookie | C 手工 cookie 文件 | g 刷新 | ? 菜单 | q 退出 | RET 激活光标处按钮"))

;;;###autoload
(defun leetcode-cn-dispatch ()
  "leetcode.cn 全局入口（M-x leetcode-cn / C-c l 的落点）。

单独渲染一个只读 buffer（`*leetcode-cn-dispatch*'），而不是 transient
弹窗：顶部两行纯 ASCII 摘要（登录态 + cookie 来源、每日一题、已做题数），
下面是可点击的入口按钮。任何一项取数失败都只显示 `?'，不影响打开。"
  (interactive)
  (let ((buf (leetcode-cn--dispatch-render)))
    (display-buffer buf
                    '(display-buffer-use-some-window (inhibit-same-window . t)))))

;;; --------------------------------------------------------------------
;;; 公开命令
;;; --------------------------------------------------------------------

(defun leetcode-cn-clear-cookie-cache ()
  "清除 cookie 缓存，下次请求时重新从浏览器读取。"
  (interactive)
  (leetcode-cn--clear-cookie-cache))

(defun leetcode-cn-quit ()
  "退出当前 leetcode-cn 缓冲区。"
  (interactive)
  (quit-window t))

(defun leetcode-cn-open-cookie-file ()
  "打开手工 cookie 文件以便编辑。"
  (interactive)
  (find-file leetcode-cn-cookie-file)
  (message "在此文件写入 LEETCODE_SESSION=... 与 csrftoken=...，然后 C-x C-s 保存"))

(defvar leetcode-cn--display-tags t
  "若为非 nil，则在列表中显示标签列（默认开启，`T' 可切换）。")

(defvar leetcode-cn--accumulated nil
  "已从服务端累计加载的题目（`leetcode-cn-problem' 列表）。")

(defvar leetcode-cn--buffer-detail nil
  "解题缓冲区绑定的题目详情 plist。自动 buffer-local。")
(make-variable-buffer-local 'leetcode-cn--buffer-detail)

(defvar leetcode-cn--buffer-lang nil
  "解题缓冲区当前使用的语言 slug。自动 buffer-local。")
(make-variable-buffer-local 'leetcode-cn--buffer-lang)

(defvar leetcode-cn--buffer-ext "txt"
  "解题缓冲区对应文件的扩展名。自动 buffer-local。")
(make-variable-buffer-local 'leetcode-cn--buffer-ext)

(defvar leetcode-cn--detail-id nil
  "题面缓冲区关联的题目 ID（buffer-local）。")
(make-variable-buffer-local 'leetcode-cn--detail-id)
(defvar leetcode-cn--detail-slug nil
  "题面缓冲区关联的题目 slug（buffer-local）。")
(make-variable-buffer-local 'leetcode-cn--detail-slug)
(defvar leetcode-cn--detail-title nil
  "题面缓冲区关联的题目标题（buffer-local）。")
(make-variable-buffer-local 'leetcode-cn--detail-title)

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 列表渲染
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defun leetcode-cn--problem-face (difficulty)
  "按难度返回显示 face。"
  (pcase difficulty
    ("Easy" 'leetcode-cn-easy-face)
    ("Medium" 'leetcode-cn-medium-face)
    ("Hard" 'leetcode-cn-hard-face)
    (_ 'default)))

(defun leetcode-cn--format-problem (p)
  "把 `leetcode-cn-problem' P 转成 tabulated-list 的一行。"
  (let* ((solved (string= (leetcode-cn-problem-status p) "SOLVED"))
         (status (if solved
                     (propertize leetcode-cn--ok-mark 'face 'leetcode-cn-ok-face)
                   " "))
         (id (leetcode-cn-problem-id p))
         (title (leetcode-cn-problem-title p))
         (title (if (leetcode-cn-problem-paid-only p)
                    (propertize title 'face 'leetcode-cn-paid-face)
                  title))
         (ac (leetcode-cn-problem-ac-rate p))
         ;; 注意：leetcode.cn 的 acRate 是 0~1 的小数（如 0.5526），
         ;; 不是百分数，必须乘 100，否则会显示成 0.6%。
         (ac-str (if (numberp ac) (format "%.1f%%" (* 100 ac)) "-"))
         (diff (leetcode-cn-problem-difficulty p))
         (diff-zh (or (cdr (assoc diff leetcode-cn--difficulty-zh)) diff))
         (diff-str (propertize diff-zh 'face (leetcode-cn--problem-face diff))))
    (vconcat
     (list status id title ac-str diff-str)
     (when leetcode-cn--display-tags
       ;; tags 现在是 (slug . 显示名) 的 cons，显示时取 cdr
       (list (mapconcat #'cdr (leetcode-cn-problem-tags p) ","))))))

(defun leetcode-cn--tabulated-headers ()
  "返回 tabulated-list 表头定义。"
  (vconcat
   ;; 宽度按“窄窗口也能看全”来分配：题目列原来固定 50，窗口一窄就会把
   ;; 难度 / 标签挤出可见区域，看上去像“没有难度和标签”。
   [("" 2 t)
    ("#" 6 t :right-align)
    ("题目" 38 t)
    ("通过率" 9 t :right-align)
    ("难度" 10 t)]
   (when leetcode-cn--display-tags
     [("标签" 28 t)])))

(defun leetcode-cn--filtered-problems ()
  "对 `leetcode-cn--accumulated' 应用客户端正则过滤。"
  (if (and leetcode-cn--filter-regex
           (not (string-empty-p leetcode-cn--filter-regex)))
      (let ((re (if (fboundp 'regexp-quote)
                    leetcode-cn--filter-regex
                  leetcode-cn--filter-regex)))
        (cl-remove-if-not
         (lambda (p)
           (string-match-p re (format "%s %s"
                                      (leetcode-cn-problem-id p)
                                      (leetcode-cn-problem-title p))))
         leetcode-cn--accumulated))
    leetcode-cn--accumulated))

(defun leetcode-cn--render ()
  "在 `leetcode-cn--buffer-name' 中渲染题目列表。"
  (let* ((rows (leetcode-cn--filtered-problems))
         (buf (get-buffer-create leetcode-cn--buffer-name)))
    (with-current-buffer buf
      (leetcode-cn--problems-mode)
      (setq tabulated-list-format (leetcode-cn--tabulated-headers))
      ;; entry ID 必须用题目 ID（而不是行序号）：`tabulated-list-get-id'
      ;; 的返回值会被 `leetcode-cn--current-problem' 拿去和
      ;; `leetcode-cn-problem-id' 做 equal 比较，用行序号会永远匹配不上，
      ;; 导致 RET / o / O / c / b / s / r 全部报「此处没有题目」。
      (setq tabulated-list-entries
            (mapcar (lambda (p)
                      (list (leetcode-cn-problem-id p)
                            (leetcode-cn--format-problem p)))
                    rows))
      (tabulated-list-init-header)
      (tabulated-list-print t)
      (goto-char (point-min))
      ;; 状态行摘要
      (setq mode-line-process
            (format " [%d/%d%s]"
                    (length rows)
                    (leetcode-cn-problems-total leetcode-cn--problems)
                    (if (leetcode-cn-problems-has-more leetcode-cn--problems)
                        "+" "")))
      (force-mode-line-update))
    buf))

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 列表模式
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defvar leetcode-cn--problems-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "h")   #'leetcode-cn-menu)
    (define-key map (kbd "?")   #'leetcode-cn-help)
    ;; RET 一步到位：直接进入解题模式（题面改用 o / O 查看）
    (define-key map (kbd "RET") #'leetcode-cn-solve-current-problem)
    (define-key map (kbd "o")   #'leetcode-cn-show-current-problem)
    (define-key map (kbd "O")   #'leetcode-cn-view-current-problem)
    (define-key map (kbd "b")   #'leetcode-cn-open-in-browser)
    (define-key map (kbd "c")   #'leetcode-cn-solve-current-problem)
    (define-key map (kbd "C")   #'leetcode-cn-set-language)
    ;; ── 筛选：与上游 leetcode--problems-mode-map 同键同义 ──
    ;;   s = 设置正则筛选    r = 重置全部筛选并刷新
    ;;   注：列表里不放「运行 / 提交」——那两件事需要代码缓冲区，
    ;;   上游同样只把它们放在 solution minor mode 里（C-c C-t / C-c C-s）。
    (define-key map (kbd "s")   #'leetcode-cn-set-filter-regex)
    (define-key map (kbd "r")   #'leetcode-cn-reset-filters)
    (define-key map (kbd "t")   #'leetcode-cn-set-filter-tag)
    (define-key map (kbd "T")   #'leetcode-cn-toggle-tags)
    (define-key map (kbd "d")   #'leetcode-cn-set-filter-difficulty)
    (define-key map (kbd "g")   #'leetcode-cn-refresh)
    (define-key map (kbd "G")   #'leetcode-cn-refresh-force)
    ;; 兼容别名：/ 与 D 是对 s / r 的补充，保留以免破坏既有习惯
    (define-key map (kbd "/")   #'leetcode-cn-set-filter-regex)
    (define-key map (kbd "D")   #'leetcode-cn-reset-filters)
    (define-key map (kbd "M")   #'leetcode-cn-toggle-translation)
    (define-key map (kbd "H")   #'leetcode-cn-status)
    (define-key map (kbd "L")   #'leetcode-cn-clear-cookie-cache)
    (define-key map (kbd "y")   #'leetcode-cn-daily)
    (define-key map (kbd "q")   #'leetcode-cn-quit)
    map)
  "`leetcode-cn--problems-mode' 的键位映射。")

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; leetcode-cn-mode（总开关）
;;;
;;; 设计原则：**本包不占用任何全局键位**。
;;;   - 入口只有 `M-x leetcode-cn'（或 `leetcode-cn-list-problems'）。
;;;   - 其余所有快捷键都挂在 `leetcode-cn-mode' 这个 minor mode 上，
;;;     只在 leetcode-cn 打开的缓冲区（题目列表 / 题面 / 代码 / 结果）里生效，
;;;     离开这些缓冲区即自动失效，不会污染其他 major mode。
;;;
;;; 为什么用 minor mode 而不是只靠各 major mode 的 keymap：
;;;   代码缓冲区是 python-mode / rust-mode / c++-mode 等，
;;;   若把键塞进它们的 keymap 就等于污染全局；用 minor mode 的
;;;   keymap（优先级高于 major mode，但仅在该缓冲区启用）才是正确做法。
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defvar leetcode-cn-mode-map
  (let ((map (make-sparse-keymap)))
    ;; ── 运行 / 提交：只放在代码缓冲区（与上游 `leetcode-solution-mode' 一致）──
    ;; 上游用 C-c C-t 试运行、C-c C-s 提交；这里同键同义。
    (define-key map (kbd "C-c C-t") #'leetcode-cn-run-tests)
    (define-key map (kbd "C-c C-s") #'leetcode-cn-submit)
    (define-key map (kbd "C-c C-l") #'leetcode-cn-set-language)
    ;; ── 布局 ──
    (define-key map (kbd "C-c C-r") #'leetcode-cn-restore-layout)
    ;; ── 菜单 / 帮助 ──
    (define-key map (kbd "C-c C-h") #'leetcode-cn-menu)
    (define-key map (kbd "C-c C-?") #'leetcode-cn-help)
    ;; ── 工程 ──
    (define-key map (kbd "C-c C-o") #'leetcode-cn-open-in-browser)
    (define-key map (kbd "C-c C-n") #'leetcode-cn-list-problems)
    (define-key map (kbd "C-c C-y") #'leetcode-cn-daily)
    (define-key map (kbd "C-c C-q") #'leetcode-cn-quit)
    map)
  "`leetcode-cn-mode' 的键位映射。

所有键都以 `C-c C-' 为前缀：Emacs 保留 `C-c' + 字母给用户，
`C-c C-x' 已是本机其他包的领地（a/m/w/l），故统一用 `C-c C-' + 字母。
这些绑定只在本模式启用时生效。

刻意**不**绑 `C-c C-c'：它在 prog-mode 里冲突面很大
（python-mode 的 `python-shell-send-buffer'、rust-mode 的 `rust-compile' 等），
上游 leetcode 用 `C-c C-t' 试运行正是为了避开这一点。")

(defun leetcode-cn--evil-adopt-keymap (map)
  "把 MAP 接管为当前 buffer 的 `evil-normal-state-local-map'（参照上游做法）。

evil 的 normal state 会把 h/j/k/l/v/b/g 等单键截获，直接吃掉本包的
列表键位（例如 `h' 变成左移而不是菜单）。上游 leetcode 的解法是
把本 mode 的 keymap 整体赋给 `evil-normal-state-local-map'，
并显式清掉其中的移动键，而不是逐键去改 evil 的全局 map。
这样只影响当前 buffer，不污染 evil 本身。"
  (when (bound-and-true-p evil-mode)
    (with-no-warnings
      (let ((local-map (copy-keymap map)))
        ;; 清掉与 evil 移动/选择语义冲突、且本包未使用的键
        (dolist (k '("h" "j" "k" "l" "v" "V"))
          (define-key local-map (kbd k) nil))
        ;; 借 evil 惯用键做同义操作（与上游 `z'/`Z' 的取舍一致）
        (define-key local-map (kbd "z") #'leetcode-cn-refresh)
        (define-key local-map (kbd "Z") #'leetcode-cn-refresh-force)
        (setq evil-normal-state-local-map local-map)))))

;;;###autoload
(define-minor-mode leetcode-cn-mode
  "leetcode.cn 客户端总开关（本包唯一的键位载体）。

启用后 `C-c C-' 前缀下的快捷键才可用：
  C-c C-t  运行测试        C-c C-s  提交
  C-c C-l  切换语言        C-c C-r  恢复解题布局
  C-c C-h  操作菜单        C-c C-?  帮助
  C-c C-o  浏览器打开      C-c C-n  题目列表
  C-c C-y  每日一题        C-c C-q  退出

本包**不设置任何全局键位**；一切入口为 `M-x leetcode-cn'。"
  :lighter " LC-CN"
  :keymap leetcode-cn-mode-map
  (when leetcode-cn-mode
    ;; evil 在 insert/emacs state 里也会截获 `C-c' 前缀，需要让位；
    ;; 只在 evil 确实已加载时访问其变量，避免 free variable 编译警告。
    (with-no-warnings
      (when (bound-and-true-p evil-mode)
        (dolist (map-sym '(evil-insert-state-map evil-emacs-state-map))
          (let ((m (and (boundp map-sym) (symbol-value map-sym))))
            (when (keymapp m)
              (dolist (k '("C-c C-t" "C-c C-s" "C-c C-l" "C-c C-r"))
                (define-key m (kbd k) nil)))))))))


(define-derived-mode leetcode-cn--problems-mode tabulated-list-mode "LC-CN"
  "浏览 leetcode.cn 题目列表的模式。"
  (setq tabulated-list-padding 2)
  (add-hook 'tabulated-list-revert-hook #'leetcode-cn--refresh-data nil t)
  (leetcode-cn-mode 1)
  (leetcode-cn--evil-adopt-keymap leetcode-cn--problems-mode-map)
  (hl-line-mode 1))


;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 数据加载
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defun leetcode-cn--load-page (skip &optional append)
  "加载偏移 SKIP 起的一页题目。APPEND 为真则追加，否则替换。"
  (leetcode-cn--require-login)
  (message "leetcode.cn: 正在获取题目列表...")
  (let ((page (leetcode-cn--fetch-problems skip)))
    (setq leetcode-cn--problems page
          leetcode-cn--accumulated
          (if append
              (append leetcode-cn--accumulated
                      (leetcode-cn-problems-problems page))
            (leetcode-cn-problems-problems page)))
    (message "leetcode.cn: 已加载 %d 题（共 %d）"
             (length leetcode-cn--accumulated)
             (leetcode-cn-problems-total page))))

(defvar leetcode-cn-max-pages 80
  "一次性加载全部题目时最多循环的页数，防止接口异常导致死循环。
默认每页 `leetcode-cn-per-page'（100）题，80 页足够覆盖上万题。")

(defun leetcode-cn--load-all (&optional progress)
  "循环拉取所有分页，一次性加载全部题目。
PROGRESS 为真时每加载一页更新一次进度提示。
返回累计加载的题目数。"
  (leetcode-cn--require-login)
  (setq leetcode-cn--accumulated nil
        leetcode-cn--problems nil)
  (let ((skip 0)
        (page 0)
        (total nil)
        (done nil))
    (while (not done)
      (when (>= page leetcode-cn-max-pages)
        (message "leetcode.cn: 已达到最大页数 %d，停止加载" page)
        (setq done t))
      (unless done
        (let ((result (leetcode-cn--fetch-problems skip)))
          (setq page (1+ page))
          (setq total (or total (leetcode-cn-problems-total result)))
          (let ((batch (leetcode-cn-problems-problems result)))
            (setq leetcode-cn--accumulated
                  (append leetcode-cn--accumulated batch))
            (setq skip (+ skip (length batch)))
            (when (or progress (null leetcode-cn--problems))
              (message "leetcode.cn: 已加载 %d/%s 题...（%d 页）"
                       (length leetcode-cn--accumulated)
                       (or total "?")
                       page))
            ;; 终止条件：没有更多 / 本页为空 / 已够 total
            (when (or (not (leetcode-cn-problems-has-more result))
                      (null batch)
                      (and total (>= (length leetcode-cn--accumulated) total)))
              (setq done t))
            (setq leetcode-cn--problems result)))))
    (length leetcode-cn--accumulated)))

(defun leetcode-cn--refresh-data ()
  "按当前过滤条件重新加载第一页。"
  (leetcode-cn--load-page 0 nil))

;;;###autoload
(defun leetcode-cn-list-problems ()
  "打开 leetcode.cn 题目列表。

直接一次性拉取全部题目（不再每次只加载 100 题），
这样 `t' 标签列、`d'/`D' 难度与标签过滤都能覆盖完整题库。"
  (interactive)
  (let ((existing (get-buffer leetcode-cn--buffer-name)))
    ;; 与上游 `leetcode' 一致：buffer 已在则直接切过去，不重复拉全部题目
    (if (and existing (buffer-live-p existing))
        (pop-to-buffer existing)
      (leetcode-cn--load-all t)
      (let ((buf (leetcode-cn--render)))
        (pop-to-buffer buf)
        (message "leetcode.cn: 已加载全部 %d 题"
                 (length leetcode-cn--accumulated))))))

;;;###autoload
(defun leetcode-cn ()
  "leetcode.cn 客户端入口（本包唯一的启动方式）。

先进入 `leetcode-cn-dispatch' 仪表盘（登录状态 / 每日一题 / 进度 + 入口），
再从里面按 `P' 打开题目列表。本命令**不绑定任何全局键位**，
请用 `M-x leetcode-cn' 调用。与 `C-c l'（`leetcode-cn-dispatch'）是同一落点。"
  (interactive)
  (leetcode-cn-dispatch))

(defun leetcode-cn-refresh ()
  "加载更多题目（追加）。"
  (interactive)
  (if (leetcode-cn-problems-has-more leetcode-cn--problems)
      (progn
        (leetcode-cn--load-page (length leetcode-cn--accumulated) t)
        (leetcode-cn--render)
        (message "leetcode.cn: 继续加载完成，共 %d 题"
                 (length leetcode-cn--accumulated)))
    (message "leetcode.cn: 已经到底了")))

(defun leetcode-cn-refresh-force ()
  "清空并重新获取全部题目列表。"
  (interactive)
  (leetcode-cn--load-all nil)
  (leetcode-cn--render)
  (message "leetcode.cn: 已重新加载全部 %d 题"
           (length leetcode-cn--accumulated)))

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 过滤
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defun leetcode-cn--read-difficulty ()
  "从 minibuffer 读取难度。"
  (let ((c (completing-read "难度（留空为全部）："
                            '("Easy" "Medium" "Hard") nil t)))
    (if (string-empty-p c) nil c)))

(defun leetcode-cn-set-filter-difficulty ()
  "设置难度过滤。"
  (interactive)
  (let ((d (leetcode-cn--read-difficulty)))
    (setq leetcode-cn--filter-difficulty d)
    (leetcode-cn-refresh-force)
    (message "leetcode.cn: 难度过滤 = %s" (or d "全部"))))

(defun leetcode-cn--read-tag ()
  "从已加载题目中收集标签供选择，返回 (SLUG . 显示名)。
留空则返回 nil。
用户看到的是中文显示名，但返回的 car 是服务端过滤所需的英文 slug。"
  (let* ((pairs (delete-dups
                 (apply #'append
                        (mapcar #'leetcode-cn-problem-tags
                                leetcode-cn--accumulated))))
         ;; 兼容历史数据：若 tags 仍是纯字符串，则 slug 与显示名都取它
         (pairs (mapcar (lambda (x)
                          (if (consp x) x (cons x x)))
                        pairs))
         (name (completing-read "标签（留空为全部）："
                                (mapcar #'cdr pairs) nil t)))
    (when (not (string-empty-p name))
      (or (cl-find name pairs :key #'cdr :test #'equal)
          ;; 万一 name 本身就是 slug（用户手打了 slug），也接受
          (cl-find name pairs :key #'car :test #'equal)
          (cons name name)))))

(defun leetcode-cn-set-filter-tag ()
  "设置标签过滤。

注意：服务端过滤需要标签的英文 slug，而列表显示的是中文名，
故此处按中文名反查已加载题目里的标签；若无法反查则退回客户端过滤。"
  (interactive)
  (let* ((tag (leetcode-cn--read-tag))
         (slug (car-safe tag))
         (name (cdr-safe tag)))
    (setq leetcode-cn--filter-tag slug)
    (setq leetcode-cn--accumulated nil)
    (if slug
        (condition-case err
            (progn
              (leetcode-cn--load-page 0 nil)
              (leetcode-cn--render))
          (error
           (message "leetcode.cn: 服务端标签过滤失败（%s），改用本地过滤"
                    (error-message-string err))
           (setq leetcode-cn--filter-tag nil)
           (leetcode-cn-refresh-force)))
      (leetcode-cn-refresh-force))
    (message "leetcode.cn: 标签过滤 = %s%s"
             (or name "全部")
             (if slug (format "（%s）" slug) ""))))

(defun leetcode-cn-set-filter-regex ()
  "按正则本地过滤当前已加载的题目。"
  (interactive)
  (let ((re (read-string "过滤正则（留空清除）：" leetcode-cn--filter-regex)))
    (setq leetcode-cn--filter-regex (if (string-empty-p re) nil re))
    (leetcode-cn--render)
    (message "leetcode.cn: 过滤正则 = %s" (or re "无"))))

(defun leetcode-cn-reset-filters ()
  "清除所有过滤条件。"
  (interactive)
  (setq leetcode-cn--filter-tag nil
        leetcode-cn--filter-difficulty nil
        leetcode-cn--filter-regex nil)
  (leetcode-cn-refresh-force)
  (message "leetcode.cn: 已清除所有过滤条件"))

(defun leetcode-cn-toggle-tags ()
  "显示/隐藏标签列。"
  (interactive)
  (setq leetcode-cn--display-tags (not leetcode-cn--display-tags))
  (leetcode-cn--render)
  (message "leetcode.cn: 标签列 %s"
           (if leetcode-cn--display-tags "显示" "隐藏")))

(defun leetcode-cn-toggle-translation ()
  "切换中英文题名。"
  (interactive)
  (setq leetcode-cn-prefer-chinese (not leetcode-cn-prefer-chinese))
  (leetcode-cn-refresh-force)
  (message "leetcode.cn: 题面语言 = %s"
           (if leetcode-cn-prefer-chinese "中文" "English")))

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 当前题目的读取
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defun leetcode-cn--current-problem ()
  "返回光标所在行的 `leetcode-cn-problem'。"
  (let ((id (tabulated-list-get-id)))
    (or (cl-find id leetcode-cn--accumulated
                 :key #'leetcode-cn-problem-id :test #'equal)
        (user-error "leetcode-cn: 此处没有题目"))))

(defun leetcode-cn-help ()
  "显示键位说明。"
  (interactive)
  (message "h 菜单（按当前缓冲区） | RET/c 做题 | o 题面 | O 只看不切窗 | b 浏览器 | C 语言 | t 标签 | d 难度 | s 正则 | r 重置 | T 标签列 | g 刷新 | G 强制刷新 | M 中英 | H 状态 | y 每日一题 | C-c C-h 菜单 | M-x leetcode-cn 入口仪表盘"))

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 题面
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defconst leetcode-cn--detail-query
  "query questionData($titleSlug: String!) {
  question(titleSlug: $titleSlug) {
    questionFrontendId
    title
    translatedTitle
    titleSlug
    content
    translatedContent
    difficulty
    exampleTestcaseList
    sampleTestCase
    metaData
    enableRunCode
    enableSubmit
    isPaidOnly
    translatedContent
    hints
    topicTags { slug name translatedName }
    codeSnippets { lang langSlug code }
  }
}"
  "题面查询。

与 leetcode.com 的差异（实测）：
  * translatedContent 为 cn 独有；
  * hints 的类型是 [String]，不是对象数组，不能写 `hints { translatedContent }`；
  * 这里的 topicTags 类型是 TopicTagNode，中文字段叫 translatedName；
    而列表接口的 topicTags 类型是 CommonTagNode，中文字段叫 nameTranslated。
    两者恰好相反，不能混用。")

(defun leetcode-cn--fetch-detail (title-slug)
  "按 TITLE-SLUG 获取题目详情，返回 plist。"
  (let* ((data (leetcode-cn--graphql leetcode-cn--detail-query
                                    `((titleSlug . ,title-slug))
                                    "questionData"))
         (q (alist-get 'question data)))
    (unless q
      (user-error "leetcode-cn: 找不到题目 %s" title-slug))
    (list :id (alist-get 'questionFrontendId q)
          :title (alist-get 'title q)
          :title-zh (alist-get 'translatedTitle q)
          :slug (alist-get 'titleSlug q)
          :content (alist-get 'content q)
          :content-zh (alist-get 'translatedContent q)
          :difficulty (leetcode-cn--normalize-difficulty (alist-get 'difficulty q))
          :examples (leetcode-cn--json-array->list (alist-get 'exampleTestcaseList q))
          :sample (alist-get 'sampleTestCase q)
          :metadata (alist-get 'metaData q)
          :paid (eq t (alist-get 'isPaidOnly q))
          :tags (mapcar (lambda (tag)
                          (cons (alist-get 'slug tag)
                                (if leetcode-cn-prefer-chinese
                                    (or (alist-get 'translatedName tag)
                                        (alist-get 'name tag))
                                  (alist-get 'name tag))))
                        (leetcode-cn--json-array->list (alist-get 'topicTags q)))
          :snippets (mapcar (lambda (sn)
                              (make-leetcode-cn-snippet
                               :lang (alist-get 'lang sn)
                               :lang-slug (alist-get 'langSlug sn)
                               :code (alist-get 'code sn)))
                            (leetcode-cn--json-array->list
                             (alist-get 'codeSnippets q))))))

(defun leetcode-cn--detail-buffer-name (id)
  "题面缓冲区名。"
  (format "*leetcode-cn-detail-%s*" id))

(defun leetcode-cn--problem-link (title-slug)
  "题目的网页地址。"
  (format "%s/problems/%s/" leetcode-cn--url-base title-slug))

(defun leetcode-cn--render-html (html)
  "把 HTML 字符串渲染成纯文本并返回。
在独立临时 buffer 中渲染，避免与目标 buffer 的内容混淆。"
  (with-temp-buffer
    ;; shr-use-fonts 必须为 nil：否则 shr 用“像素宽度”计算换行，
    ;; 而 batch / 无真实字体环境下像素宽度接近 0，会导致每行只有一个字。
    ;; 关掉后 shr 按 shr-width 的字符数换行。
    (let ((shr-width (max 60 (min 100 (window-width))))
          (shr-use-fonts nil))
      (insert html)
      ;; 必须先解析成 DOM 再清空 buffer：shr-insert-document 是“插入”，
      ;; 若不清空，原始 HTML 会残留在渲染结果前面。
      (let ((dom (libxml-parse-html-region (point-min) (point-max))))
        (erase-buffer)
        (shr-insert-document dom)
        (buffer-string)))))

(defun leetcode-cn--detail-actions (d)
  "在题面 header 之后插入可点击的操作按钮。
参照上游 leetcode.el:1211-1221 的 text-button 做法：让「题面」这个
只读视图本身也能发起操作，而不必回想键位或退回列表。"

  (let* ((id (plist-get d :id))
         (slug (plist-get d :slug))
         (title (or (plist-get d :title-zh) (plist-get d :title)))
         (problem (make-leetcode-cn-problem
                   :id id :title title :title-slug slug)))
    ;; 「做题」：直接在本题上建立四窗口解题布局
    (insert-text-button "[做题]"
                        'action (lambda (_btn)
                                  (leetcode-cn--solve problem))
                        'help-echo "为本题打开解题布局（等价于列表里按 RET）")
    (insert "  ")
    ;; 「浏览器」：在外部浏览器打开题目页
    (insert-text-button "[浏览器]"
                        'action (lambda (_btn)
                                  (browse-url (leetcode-cn--problem-link slug)))
                        'help-echo "在浏览器中打开本题")
    (insert "  ")
    ;; 「题解」：题解页是题目页的子路径
    (insert-text-button "[题解]"
                        'action (lambda (_btn)
                                  (browse-url (concat (leetcode-cn--problem-link slug)
                                                      "solution/")))
                        'help-echo "在浏览器中打开本题的题解页")
    (insert "\n\n")))

(defun leetcode-cn--make-detail-buffer (d id)
  "用详情 plist D 渲染 ID 的题面缓冲区并返回它（不显示）。
把渲染逻辑独立出来，便于解题布局直接复用同一个缓冲区。"
  (let* ((buf-name (leetcode-cn--detail-buffer-name id))
         (title (if leetcode-cn-prefer-chinese
                    (plist-get d :title-zh)
                  (plist-get d :title)))
         (html-body (if leetcode-cn-prefer-chinese
                        (or (plist-get d :content-zh) (plist-get d :content))
                      (plist-get d :content)))
         (diff (plist-get d :difficulty))
         (tags (mapconcat #'cdr (plist-get d :tags) " "))
         (header (format "%s. %s\n难度：%s　标签：%s\n\n"
                         id title
                         (or (cdr (assoc diff leetcode-cn--difficulty-zh)) diff)
                         tags))
         (rendered (leetcode-cn--render-html
                    (or html-body "<p>（本题无题面）</p>")))
         (target (get-buffer-create buf-name)))
    (with-current-buffer target
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert header)
        ;; 操作按钮紧跟 header，保证一打开题面就能看到入口
        (leetcode-cn--detail-actions d)
        (insert rendered))
      (leetcode-cn--detail-mode)
      ;; 记录本题标识，供题面模式里的 c / b 键位回溯使用
      (setq leetcode-cn--detail-id id
            leetcode-cn--detail-slug (plist-get d :slug)
            leetcode-cn--detail-title (or (plist-get d :title-zh)
                                          (plist-get d :title)))
      ;; 题面是长文本，开启按窗口宽度的软换行，避免横向滚动
      (visual-line-mode 1)
      (goto-char (point-min)))
    target))

(defun leetcode-cn--show-detail (problem)
  "在新窗口中显示 PROBLEM 的题面。"
  (let* ((d (leetcode-cn--fetch-detail (leetcode-cn-problem-title-slug problem)))
         (target (leetcode-cn--make-detail-buffer d (plist-get d :id))))
    (display-buffer target
                    '(display-buffer-use-some-window (inhibit-same-window . t)))))

(defun leetcode-cn-show-current-problem ()
  "显示当前题目的题面。"
  (interactive)
  (leetcode-cn--show-detail (leetcode-cn--current-problem)))

(defun leetcode-cn-view-current-problem ()
  "显示当前题目的题面（不切换窗口）。"
  (interactive)
  (let ((cur (current-buffer)))
    (leetcode-cn--show-detail (leetcode-cn--current-problem))
    (select-window (get-buffer-window cur))))

(defun leetcode-cn-open-in-browser ()
  "在浏览器中打开当前题目。"
  (interactive)
  (browse-url (leetcode-cn--problem-link
               (leetcode-cn-problem-title-slug (leetcode-cn--current-problem)))))

(defun leetcode-cn--detail-problem ()
  "返回题面缓冲区对应的 `leetcode-cn-problem'（用于按钮之外的键位命令）。"
  (let ((id (and (boundp 'leetcode-cn--detail-id) leetcode-cn--detail-id)))
    (unless id
      (user-error "leetcode-cn: 当前缓冲区没有关联题目"))
    (make-leetcode-cn-problem
     :id id
     :title leetcode-cn--detail-title
     :title-slug leetcode-cn--detail-slug)))

(defvar leetcode-cn--detail-mode-map
  (let ((map (make-sparse-keymap)))
    ;; 不能 suppress-keymap：那会把 RET / TAB 等自插入绑定清掉，
    ;; 连带使 text-button 的可点击（RET 按下按钮）失效。
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "h") #'leetcode-cn-menu)
    (define-key map (kbd "c") #'leetcode-cn-solve-detail-problem)
    (define-key map (kbd "b") #'leetcode-cn-browse-detail-problem)
    map)
  "题面模式键位。")

(defun leetcode-cn-solve-detail-problem ()
  "在题面缓冲区中，为本题打开解题布局。"
  (interactive)
  (leetcode-cn--solve (leetcode-cn--detail-problem)))

(defun leetcode-cn-browse-detail-problem ()
  "在题面缓冲区中，用浏览器打开本题。"
  (interactive)
  (browse-url (leetcode-cn--problem-link
               (leetcode-cn-problem-title-slug (leetcode-cn--detail-problem)))))

(define-derived-mode leetcode-cn--detail-mode special-mode "LC-CN Detail"
  "显示 leetcode.cn 题面的模式。"
  (leetcode-cn-mode 1)
  (leetcode-cn--evil-adopt-keymap leetcode-cn--detail-mode-map))

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 解题布局（参照上游 leetcode 插件）
;;;    +---------------+----------------+
;;;    |               |     Detail     |
;;;    |               +----------------+
;;;    |     Code      |   Testcases    |
;;;    |               +----------------+
;;;    |               |     Result     |
;;;    +---------------+----------------+
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defvar leetcode-cn--layout-windows nil
  "解题布局中保存的窗口，形如 (:code W :detail W :testcase W :result W)。
用窗口对象而不是靠 `window-left-child' 之类的树形关系推导，
因为窗口树会随用户操作变化，推导出来的位置不可靠。")

(defun leetcode-cn--testcase-buffer-name (id)
  "测试用例缓冲区名。"
  (format "*leetcode-cn-testcases-%s*" id))

(defun leetcode-cn--result-buffer-name (id)
  "判题结果缓冲区名。"
  (format "*leetcode-cn-result-%s*" id))

(defun leetcode-cn--ensure-testcase-buffer (d id)
  "返回 ID 的测试用例缓冲区，内容取自题面 D 的 :sample。
已有内容则保留（不覆盖用户可能的修改）。"
  (let ((buf (get-buffer-create (leetcode-cn--testcase-buffer-name id))))
    (with-current-buffer buf
      (when (= (buffer-size) 0)
        (let ((inhibit-read-only t)
              (sample (plist-get d :sample)))
          (insert (if (and sample (not (string-empty-p sample)))
                      sample
                    "（本题没有提供示例测试用例）"))))
      (special-mode)
      (visual-line-mode 1)
      (goto-char (point-min)))
    buf))

(defun leetcode-cn--ensure-result-buffer (id)
  "返回 ID 的判题结果缓冲区；为空时写入提示文字。"
  (let ((buf (get-buffer-create (leetcode-cn--result-buffer-name id))))
    (with-current-buffer buf
      (when (= (buffer-size) 0)
        (let ((inhibit-read-only t))
          (insert "等待运行（C-c C-c）或提交（C-c C-s）结果...\n")))
      (special-mode)
      (visual-line-mode 1)
      (goto-char (point-min)))
    buf))

(defun leetcode-cn--build-solving-layout ()
  "建立解题用的四窗口布局，返回保存窗口的 plist。

布局：左 Code，右侧上下三分（Detail / Testcase / Result）。

拆分方式参照上游 `leetcode--solving-window-layout\='（leetcode.el:1012）：
用 `other-window\=' 把光标游走回左侧窗口，而不是 `with-selected-window\='
包裹 `split-window\='。后者在 daemon / 非选中 frame 的情形下不会真正
切换选中窗口，表现为「窗口建出来了但当前布局没刷新」——这是本函数
最初版本的 bug。`other-window\=' 会真实移动选区并触发 redisplay。

返回后*选中窗口*是 :code 窗口（左侧），与上游一致。"
  (delete-other-windows)
  (let ((code-win (selected-window))
        detail-win testcase-win result-win)
    ;; 左侧是 code；在当前（code）窗口上向右拆出右侧一列
    (setq detail-win (split-window-horizontally))
    (other-window 1)
    (setq testcase-win (split-window-below))
    (other-window 1)
    (setq result-win (split-window-below))
    ;; 游走回左侧 code 窗口（上游用两次 other-window -1）
    (other-window -1)
    (other-window -1)
    (setq leetcode-cn--layout-windows
          (list :code code-win :detail detail-win
                :testcase testcase-win :result result-win))
    leetcode-cn--layout-windows))

(defun leetcode-cn--layout-show (key buffer)
  "把 BUFFER 显示在布局中 KEY 对应的窗口里。"
  (let ((win (plist-get leetcode-cn--layout-windows key)))
    (unless (window-live-p win)
      ;; 用户关掉了窗口 → 重建布局
      (setq win (plist-get (leetcode-cn--build-solving-layout) key)))
    (set-window-buffer win buffer)
    (with-selected-window win
      (when (and (derived-mode-p 'special-mode)
                 (not (eq key :code)))
        (set-window-point win (point-min))))
    win))

(defun leetcode-cn-restore-layout ()
  "在当前解题缓冲区恢复解题布局（题面 / 测试用例 / 结果）。"
  (interactive)
  (let* ((d (leetcode-cn--current-detail))
         (id (plist-get d :id))
         (code-buf (current-buffer)))
    (leetcode-cn--build-solving-layout)
    (set-window-buffer (plist-get leetcode-cn--layout-windows :code) code-buf)
    ;; 题面（若还没拉过，先拉）
    (let ((dbuf (get-buffer (leetcode-cn--detail-buffer-name id))))
      (unless dbuf
        (setq dbuf (leetcode-cn--make-detail-buffer d id)))
      (leetcode-cn--layout-show :detail dbuf))
    (leetcode-cn--layout-show :testcase (leetcode-cn--ensure-testcase-buffer d id))
    (leetcode-cn--layout-show :result (leetcode-cn--ensure-result-buffer id))
    (select-window (plist-get leetcode-cn--layout-windows :code))
    (message "leetcode.cn: 已恢复解题布局（q 关闭当前窗格）")))


;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 判题（运行 / 提交）
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defconst leetcode-cn--status-code-alist
  '((10 . "通过")
    (11 . "解答错误")
    (12 . "内存溢出")
    (13 . "输出超限")
    (14 . "超时")
    (15 . "运行时错误")
    (16 . "编译错误")
    (20 . "编译出错")
    (21 . "未知错误")
    (30 . "超时"))
  "判题 status_code 含义。")

(defun leetcode-cn--status-code-name (code)
  "把 CODE 转成可读名称。"
  (or (cdr (assoc code leetcode-cn--status-code-alist))
      (format "状态码 %s" code)))

(defun leetcode-cn--csrf-token ()
  "返回 csrftoken，供判题请求头使用。"
  (leetcode-cn--cookie-get leetcode-cn--cookie-csrftoken))

(defun leetcode-cn--json-request (url &optional payload)
  "向 URL 发请求并返回解析后的 JSON。
PAYLOAD 非 nil 时用 POST + JSON body，否则用 GET（无 body）。
用于判题这类非 GraphQL 的 REST 接口。"
  (let* ((headers
          `(("Cookie" . ,(leetcode-cn--cookie-header))
            ("User-Agent" . ,leetcode-cn--user-agent)
            ("x-csrftoken" . ,(or (leetcode-cn--csrf-token) ""))
            ("Referer" . ,(format "%s/problemset/" leetcode-cn--url-base))))
         (url-request-method (if payload "POST" "GET"))
         (url-request-extra-headers
          (if payload
              (cons '("Content-Type" . "application/json") headers)
            headers))
         (url-request-data
          (when payload (encode-coding-string (json-serialize payload) 'utf-8)))
         (buf (url-retrieve-synchronously url t nil 30)))
    (unless buf
      (user-error "leetcode-cn: 请求失败（无响应）：%s" url))
    (with-current-buffer buf
      (goto-char (point-min))
      (unless (re-search-forward "^$" nil t)
        (kill-buffer (current-buffer))
        (user-error "leetcode-cn: 响应无 body：%s" url))
      (let ((body (decode-coding-string
                   (buffer-substring-no-properties (1+ (point)) (point-max))
                   'utf-8)))
        (kill-buffer (current-buffer))
        (if (string-empty-p (string-trim body))
            nil
          (json-parse-string body
                             :object-type 'alist
                             :array-type 'list
                             :null-object nil
                             :false-object nil))))))

(defun leetcode-cn--json-post (url payload)
  "向 URL POST PAYLOAD（alist），返回解析后的 JSON。"
  (leetcode-cn--json-request url payload))

(defun leetcode-cn--interpret (payload)
  "提交运行请求 PAYLOAD，返回 interpret_id。"
  (let* ((url (format "%s/problems/%s/interpret_solution/"
                      leetcode-cn--url-base
                      (plist-get payload :slug)))
         (res (leetcode-cn--json-post
               url
               `((lang . ,(plist-get payload :lang))
                 (question_id . ,(plist-get payload :question-id))
                 (typed_code . ,(plist-get payload :code))
                 (data_input . ,(plist-get payload :data-input))
                 (judge_type . "small")))))
    (or (alist-get 'interpret_id res)
        (user-error "leetcode-cn: 运行请求被拒绝：%s"
                    (or (alist-get 'error res) res)))))

(defun leetcode-cn--submit-code (payload)
  "提交代码 PAYLOAD，返回 submission_id。"
  (let* ((url (format "%s/problems/%s/submit/"
                      leetcode-cn--url-base
                      (plist-get payload :slug)))
         (res (leetcode-cn--json-post
               url
               `((lang . ,(plist-get payload :lang))
                 (question_id . ,(plist-get payload :question-id))
                 (typed_code . ,(plist-get payload :code))))))
    (or (alist-get 'submission_id res)
        (user-error "leetcode-cn: 提交被拒绝：%s" (or (alist-get 'error res) res)))))

(defun leetcode-cn--poll-check (check-id)
  "轮询 CHECKS-ID 直到判题完成，返回结果 alist。"
  (let ((url (format "%s/submissions/detail/%s/check/"
                     leetcode-cn--url-base check-id))
        (tries 0)
        (result nil))
    (while (and (< tries 40)
                (not (and result (alist-get 'status_code result))))
      (setq tries (1+ tries))
      (setq result (ignore-errors (leetcode-cn--json-request url)))
      ;; state 为 PENDING/STARTED 时继续等待
      (when (and result (not (alist-get 'status_code result))
                 (member (alist-get 'state result) '("PENDING" "STARTED")))
        (setq result nil)
        (sleep-for 1.0))
      (unless result (sleep-for 1.0)))
    (or result
        (user-error "leetcode-cn: 判题超时或失败"))))

(defun leetcode-cn--show-result (id res &optional kind)
  "在结果缓冲区显示 ID 的判题结果 RES。KIND 为 \"运行\"/\"提交\"。"
  (let* ((code (alist-get 'status_code res))
         (ok (eql code 10))
         (name (leetcode-cn--status-code-name code))
         (buf (get-buffer-create (leetcode-cn--result-buffer-name id))))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (propertize (format "【%s】%s\n\n" (or kind "运行") name)
                            'face (if ok 'leetcode-cn-ok-face 'error)))
        (let ((runtime (or (alist-get 'status_runtime res)
                           (alist-get 'display_runtime res)))
              (mem (alist-get 'memory res)))
          (when runtime
            (insert (format "耗时：%s\n" runtime)))
          (when (and mem (numberp mem))
            ;; 实测 memory 字段单位是【字节】（19384000 → 18.5 MB），
            ;; 必须除以 1048576，除以 1024 会得到荒谬的 18929 MB。
            (insert (format "内存：%.1f MB\n" (/ (float mem) 1048576.0))))
          (insert "\n"))
        (let ((answers (leetcode-cn--json-array->list (alist-get 'code_answer res)))
              (expected (leetcode-cn--json-array->list
                         (alist-get 'expected_code_answer res)))
              (input (alist-get 'test_case res)))
          (when input
            (insert (format "输入：\n%s\n\n" input)))
          (when answers
            (insert (format "你的输出：\n%s\n\n"
                            (mapconcat #'identity
                                       (mapcar (lambda (a) (format "%s" a)) answers)
                                       "\n"))))
          (when (and expected (not ok))
            (insert (format "预期输出：\n%s\n\n"
                            (mapconcat #'identity
                                       (mapcar (lambda (a) (format "%s" a)) expected)
                                       "\n"))))
          (let ((err (or (alist-get 'runtime_error res)
                         (alist-get 'full_runtime_error res)
                         (alist-get 'compile_error res)
                         (alist-get 'full_compile_error res))))
            (when err
              (insert (propertize "错误信息：\n" 'face 'bold))
              (insert err "\n\n")))
          (let ((stdout (leetcode-cn--json-array->list
                         (alist-get 'std_output_list res))))
            (when (and stdout (cl-remove-if #'string-empty-p stdout))
              (insert "标准输出：\n")
              (insert (mapconcat #'identity stdout ""))))))
      (special-mode)
      (goto-char (point-min)))
    (display-buffer buf '(display-buffer-below-selected))))

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
;;; 解题缓冲区
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(defconst leetcode-cn--lang-modes
  '(("python3" . python-mode) ("python" . python-mode)
    ("cpp" . c++-mode) ("c" . c-mode)
    ("java" . java-mode) ("csharp" . csharp-mode)
    ("javascript" . js-mode) ("typescript" . typescript-mode)
    ("golang" . go-mode) ("rust" . rust-mode)
    ("kotlin" . kotlin-mode) ("swift" . swift-mode)
    ("ruby" . ruby-mode) ("php" . php-mode)
    ("scala" . scala-mode) ("dart" . dart-mode))
  "语言 slug 到 major mode 的映射。
set-auto-mode 依赖 buffer-file-name，而解题缓冲区没有文件名，
所以必须显式指定 mode。")

(defun leetcode-cn--solution-buffer-name (id)
  "解题缓冲区名。"
  (format "*leetcode-cn-solution-%s*" id))

(defun leetcode-cn--code-for-lang (snippets lang)
  "从 SNIPPETS 中取出 LANG 的初始代码。"
  (let ((sn (cl-find lang snippets
                     :key #'leetcode-cn-snippet-lang-slug :test #'equal)))
    (if sn
        (leetcode-cn-snippet-code sn)
      (user-error "leetcode-cn: 该题不支持语言 %s" lang))))


(defun leetcode-cn--solution-buffer (file)
  "返回与 FILE 关联的缓冲区。
不用 `find-file-noselect'，因为它会跑 `find-file-hook'（在 batch 模式下
可能挂起或触发提示），而这里只需要一个可编辑缓冲区 + 正确的
`buffer-file-name'（供 `C-x C-s' 用）。"
  (or (get-file-buffer file)
      (let ((buf (generate-new-buffer (file-name-nondirectory file))))
        (with-current-buffer buf
          (setq buffer-file-name file)
          (setq default-directory (file-name-directory file))
          (setq buffer-offer-save nil)
          (auto-save-mode -1)
          (set-buffer-modified-p nil))
        buf)))

(defun leetcode-cn--solve (problem &optional lang force-new)
  "为 PROBLEM 打开解题缓冲区。
LANG 指定语言，默认 `leetcode-cn-prefer-language'。
若根目录下已有该语言的文件，则读取该文件；FORCE-NEW 非 nil 时
忽略已有文件、重新拉取模板并覆盖。"
  (let* ((d (leetcode-cn--fetch-detail (leetcode-cn-problem-title-slug problem)))
         (id (plist-get d :id))
         (slug (plist-get d :slug))
         (lang (or lang leetcode-cn-prefer-language))
         (ext (or (cdr (assoc lang leetcode-cn--lang-extensions)) "txt"))
         (dir (leetcode-cn--ensure-directory))
         (file (leetcode-cn-solution-file id slug lang))
         (existing (and (not force-new) (file-readable-p file)))
         (code (if existing
                   (with-temp-buffer
                     (insert-file-contents file)
                     (buffer-string))
                 (leetcode-cn--code-for-lang (plist-get d :snippets) lang)))
         (buf (leetcode-cn--solution-buffer file)))
    (with-current-buffer buf
      (setq buffer-read-only nil)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert code))
      ;; 显式启用 major mode（set-auto-mode 依赖 auto-mode-alist 匹配文件名）
      (let ((mode (cdr (assoc lang leetcode-cn--lang-modes))))
        (when (and mode (fboundp mode))
          (funcall mode)))
      ;; 代码 buffer 是 python-mode / rust-mode 等外来 major mode，
      ;; 只能靠 minor mode 挂键位（与上游 leetcode-solution-mode 同理）
      (leetcode-cn-mode 1)
      (setq-local leetcode-cn--buffer-detail d)
      (setq-local leetcode-cn--buffer-lang lang)
      (setq-local leetcode-cn--buffer-ext ext)
      (setq buffer-file-name file)
      (setq default-directory dir)
      (when (derived-mode-p 'prog-mode)
        (display-line-numbers-mode 1))
      (goto-char (point-min))
      ;; 模板尚未落盘 → 标记为 modified，提示用户保存
      (unless existing
        (write-region (point-min) (point-max) file nil 'silent)
        ;; write-region 不会自动清除 modified 标记，必须显式清掉，
        ;; 否则 set-language 会误认为用户改过代码而弹出丢弃警告
        (set-buffer-modified-p nil)))
    (pop-to-buffer buf)
    ;; 建立四窗口布局并铺开三块：题面 / 测试用例 / 判题结果。
    ;; 顺序参照上游 `leetcode--start-coding\='（leetcode.el:1415-1449）：
    ;; 先建布局（光标会自动回到左侧 code 窗口），再逐块 set-window-buffer。
    (leetcode-cn--build-solving-layout)
    (set-window-buffer (plist-get leetcode-cn--layout-windows :code) buf)
    (leetcode-cn--layout-show :detail (leetcode-cn--make-detail-buffer d id))
    (leetcode-cn--layout-show :testcase (leetcode-cn--ensure-testcase-buffer d id))
    (leetcode-cn--layout-show :result (leetcode-cn--ensure-result-buffer id))
    (select-window (plist-get leetcode-cn--layout-windows :code))
    (message "leetcode.cn: %s. %s（%s，%s） C-c C-c 运行 / C-c C-s 提交 / R 恢复布局"
             id (or (plist-get d :title-zh) (plist-get d :title)) lang
             (if existing "读取已有文件" "已写入模板文件"))))

(defun leetcode-cn-solve-current-problem ()
  "为当前题目打开解题缓冲区。"
  (interactive)
  (leetcode-cn--solve (leetcode-cn--current-problem)))

(defun leetcode-cn--in-problems-buffer-p ()
  "当前缓冲区是否为题目列表（`leetcode-cn--problems-mode'）。"
  (derived-mode-p 'leetcode-cn--problems-mode))

(defun leetcode-cn--detail-from-problems-buffer ()
  "从题目列表的当前行取出该题的详情 plist。
只做一次网络请求，不建立解题布局。"
  (let ((problem (leetcode-cn--current-problem)))
    (leetcode-cn--fetch-detail (leetcode-cn-problem-title-slug problem))))

(defun leetcode-cn--ensure-solving-context ()
  "确保处于可运行/提交/切语言的上下文，返回题目详情 plist。

在解题缓冲区里直接返回 `leetcode-cn--buffer-detail'。
在题目列表里则读取当前行的题目详情，**并切换到该题的解题缓冲区**
（等价于按 RET），然后返回详情。

注意：不依赖 `leetcode-cn--buffer-detail' 在被调方执行后的动态变化——
`leetcode-cn--solve' 内部会 `pop-to-buffer'，调用方所在的 buffer 可能已经
不是解题缓冲区。这里显式返回 plist，让调用方用它 + `current-buffer'
（此时已由 pop-to-buffer 切到 code buffer）。"
  (cond
   ((bound-and-true-p leetcode-cn--buffer-detail)
    leetcode-cn--buffer-detail)
   ((leetcode-cn--in-problems-buffer-p)
    (let ((d (leetcode-cn--detail-from-problems-buffer)))
      (leetcode-cn--solve
       (make-leetcode-cn-problem
        :id (plist-get d :id)
        :title (or (plist-get d :title-zh) (plist-get d :title))
        :title-slug (plist-get d :slug)))
      ;; `leetcode-cn--solve' 结束时光标停在 code 缓冲区
      d))
   (t
    (user-error "leetcode-cn: 当前缓冲区没有关联题目"))))

(defun leetcode-cn--buffer-language ()
  "返回当前解题缓冲区的语言 slug。"
  (or (bound-and-true-p leetcode-cn--buffer-lang)
      leetcode-cn-prefer-language))

(defun leetcode-cn--current-detail ()
  "返回当前缓冲区的题目详情 plist。"
  (or (bound-and-true-p leetcode-cn--buffer-detail)
      (user-error "leetcode-cn: 当前缓冲区不是解题缓冲区")))

(defun leetcode-cn--payload (slug language code)
  "构造判题请求体。"
  (let ((d (or (bound-and-true-p leetcode-cn--buffer-detail)
               (leetcode-cn--fetch-detail slug))))
    (list :slug (or slug (plist-get d :slug))
          :lang language
          :question-id (plist-get d :id)
          :code code
          :data-input (or (plist-get d :sample)
                          (car (plist-get d :examples))
                          ""))))

(defun leetcode-cn-run-tests ()
  "运行当前解题缓冲区中的代码（用示例用例）。"
  (interactive)
  (let* ((d (leetcode-cn--ensure-solving-context))
         (code (buffer-string))
         (lang (leetcode-cn--buffer-language))
         (id (plist-get d :id)))
    (message "leetcode.cn: 正在运行...")
    (let* ((iid (leetcode-cn--interpret (leetcode-cn--payload (plist-get d :slug) lang code)))
           (res (leetcode-cn--poll-check iid)))
      (leetcode-cn--show-result id res "运行"))))

(defun leetcode-cn-submit ()
  "提交当前解题缓冲区中的代码。"
  (interactive)
  (let* ((d (leetcode-cn--ensure-solving-context))
         (code (buffer-string))
         (lang (leetcode-cn--buffer-language))
         (id (plist-get d :id)))
    (when (yes-or-no-p (format "确认提交题目 %s（%s）？" id lang))
      (message "leetcode.cn: 正在提交...")
      (let* ((sid (leetcode-cn--submit-code (leetcode-cn--payload (plist-get d :slug) lang code)))
             (res (leetcode-cn--poll-check sid)))
        (leetcode-cn--show-result id res "提交")
        ;; 通过后刷新列表中的对勾
        (when (eql (alist-get 'status_code res) 10)
          (message "leetcode.cn: 提交通过！"))))))

(defun leetcode-cn-set-language ()
  "切换解题语言。
在解题缓冲区中会切换到该语言的解答文件；切换前若当前缓冲区有未保存
的修改，会明确提示这些代码将被丢弃。"
  (interactive)
  (let* ((in-solution (and (bound-and-true-p leetcode-cn--buffer-detail) t))
         ;; 在题目列表中按 C 时，先取到当前行题目的详情，切换后直接进入
         ;; 该语言的解题缓冲区——否则「切了语言却什么都没发生」同样属于死键。
         (from-list (and (not in-solution) (leetcode-cn--in-problems-buffer-p)))
         (d (cond
             (in-solution leetcode-cn--buffer-detail)
             (from-list (leetcode-cn--fetch-detail
                         (leetcode-cn-problem-title-slug
                          (leetcode-cn--current-problem))))
             (t nil))))
    (unless d (user-error "leetcode-cn: 当前缓冲区没有关联题目"))
    (let* ((langs (mapcar #'leetcode-cn-snippet-lang-slug (plist-get d :snippets)))
           (cur (if in-solution leetcode-cn--buffer-lang
                  leetcode-cn-prefer-language))
           (choice (completing-read
                    (format "语言（当前 %s）：" cur)
                    langs nil t nil nil cur)))
      (if (equal choice cur)
          (message "leetcode.cn: 已经是 %s，未切换" choice)
        ;; 只有在解题缓冲区、且确实有改动时才警告
        (when (and in-solution
                   (buffer-modified-p)
                   (not (string-empty-p (string-trim (buffer-string)))))
          (unless (yes-or-no-p
                   (format "当前缓冲区有未保存的代码，切换到 %s 将丢弃它（已保存到文件的内容不受影响）。继续？"
                           choice))
            (user-error "leetcode.cn: 已取消切换")))
        (if (or in-solution from-list)
            (progn
              ;; 丢弃前先尝试保存，避免真的丢失
              (when (and in-solution (buffer-modified-p))
                (save-buffer))
              (let ((id (plist-get d :id))
                    (slug (plist-get d :slug))
                    (title (or (plist-get d :title-zh) (plist-get d :title))))
                (leetcode-cn--solve
                 (make-leetcode-cn-problem :id id :title title :title-slug slug)
                 choice)
                ;; 顺带记住用户的选择，下次从列表按 RET 就用这门语言
                (setq leetcode-cn-prefer-language choice)))
          (setq leetcode-cn-prefer-language choice)
          (message "leetcode.cn: 默认语言 = %s" choice))))))

(defun leetcode-cn-save-solution ()
  "保存当前解题缓冲区到 `leetcode-cn-directory'。"
  (interactive)
  (unless (bound-and-true-p leetcode-cn--buffer-detail)
    (user-error "leetcode-cn: 当前缓冲区不是解题缓冲区"))
  (unless buffer-file-name
    (user-error "leetcode-cn: 当前缓冲区没有关联文件"))
  (leetcode-cn--ensure-directory)
  (write-region (point-min) (point-max) buffer-file-name nil 'silent)
  (set-buffer-modified-p nil)
  (message "leetcode.cn: 已保存到 %s" buffer-file-name))

(defconst leetcode-cn--daily-query
  "query questionOfToday {
  todayRecord {
    date
    question {
      questionFrontendId
      titleSlug
      title
      translatedTitle
      difficulty
      status
    }
  }
}"
  "每日一题查询。
leetcode.com 的 activeDailyCodingChallengeQuestion 在 cn 不存在，
必须改用 todayRecord。注意其 difficulty 返回首字母大写（Easy），
而列表接口返回全大写（EASY）。")

(defun leetcode-cn--fetch-daily ()
  "获取每日一题，返回 `leetcode-cn-problem' 或 nil。"
  (let* ((data (leetcode-cn--graphql leetcode-cn--daily-query nil "questionOfToday"))
         (rec (car (leetcode-cn--json-array->list (alist-get 'todayRecord data))))
         (q (alist-get 'question rec)))
    (when q
      (make-leetcode-cn-problem
       :id (alist-get 'questionFrontendId q)
       :title (if leetcode-cn-prefer-chinese
                  (or (alist-get 'translatedTitle q) (alist-get 'title q))
                (alist-get 'title q))
       :title-slug (alist-get 'titleSlug q)
       :difficulty (leetcode-cn--normalize-difficulty (alist-get 'difficulty q))
       :status (alist-get 'status q)))))

(defun leetcode-cn-daily ()
  "打开每日一题的题面。"
  (interactive)
  (let ((p (leetcode-cn--fetch-daily)))
    (unless p (user-error "leetcode-cn: 无法获取每日一题"))
    (leetcode-cn--show-detail p)
    (message "leetcode.cn 每日一题：%s. %s"
             (leetcode-cn-problem-id p)
             (leetcode-cn-problem-title p))))

(defun leetcode-cn-status ()
  "显示当前登录状态。"
  (interactive)
  (condition-case err
      (if (leetcode-cn-login-p)
          (message "已登录 leetcode.cn，用户名：%s%s"
                   (alist-get 'username leetcode-cn--user)
                   (if (eq t (alist-get 'isPremium leetcode-cn--user))
                       "（会员）" ""))
        (message "未登录 leetcode.cn"))
    (error (message "查询失败：%s" (error-message-string err)))))

(provide 'leetcode-cn)
;;; leetcode-cn.el ends here
