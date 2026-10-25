;;; test-unit.el --- 纯函数离线单元测试  -*- lexical-binding: t; -*-

;;; Commentary:
;; 不联网、不读 cookie，只测纯函数与数据表。
;; 运行：emacs -Q --batch -L . -l test/test-unit.el
;; 退出码非 0 表示有失败项。

;;; Code:

(require 'leetcode-cn)

(defvar test-unit--failures nil)

(defun test-unit--check (name form)
  "若 FORM 求值为 nil 则记录 NAME 为失败。"
  (unless (eval form t)
    (push (format "%s => %S" name form) test-unit--failures)
    (message "FAIL: %s => %S" name form)))

(defmacro test-unit--checks (&rest specs)
  "SPECS 每项为 (NAME FORM) 或 NAME。"
  (declare (indent 0))
  `(progn
     ,@(mapcar (lambda (spec)
                 (if (consp spec)
                     `(test-unit--check ',(car spec) ',(cadr spec))
                   `(test-unit--check ',spec ',spec)))
               specs)))

;;; 语言 → 扩展名
(test-unit--checks
  (equal (cdr (assoc "python3" leetcode-cn--lang-extensions)) "py")
  (equal (cdr (assoc "cpp" leetcode-cn--lang-extensions)) "cpp")
  (equal (cdr (assoc "rust" leetcode-cn--lang-extensions)) "rs")
  (equal (cdr (assoc "golang" leetcode-cn--lang-extensions)) "go")
  ;; 表内每个值都是非空字符串，且没有重复 slug
  (cl-every (lambda (pair)
              (and (stringp (car pair))
                   (stringp (cdr pair))
                   (> (length (cdr pair)) 0)))
            leetcode-cn--lang-extensions)
  (= (length leetcode-cn--lang-extensions)
     (length (delete-dups (mapcar #'car leetcode-cn--lang-extensions)))))

;;; 解答文件路径
(let ((leetcode-cn-directory "/tmp/lc-unit"))
  (test-unit--checks
    (equal (leetcode-cn-solution-file "1" "two-sum" "python3")
           "/tmp/lc-unit/1-two-sum.py")
    (equal (leetcode-cn-solution-file "1" "two-sum" "cpp")
           "/tmp/lc-unit/1-two-sum.cpp")
    ;; 未知语言回退到 txt，不报错
    (equal (leetcode-cn-solution-file "1" "two-sum" "cobol")
           "/tmp/lc-unit/1-two-sum.txt")
    ;; 目录参数可以带 ~，expand-file-name 应展开
    (tilde-expansion
     (let ((leetcode-cn-directory "~/lc-unit"))
       (string-prefix-p (expand-file-name "~") (leetcode-cn-solution-file "2" "x" "java"))))))

;;; 状态码
(test-unit--checks
  (equal (leetcode-cn--status-code-name 10) "通过")
  (equal (leetcode-cn--status-code-name 11) "解答错误")
  (equal (leetcode-cn--status-code-name 15) "运行时错误")
  ;; 未知状态码要有可读回退，不能返回 nil
  (stringp (leetcode-cn--status-code-name 999))
  (string-match-p "999" (leetcode-cn--status-code-name 999)))

;;; 难度中文名
(test-unit--checks
  (equal (cdr (assoc "Easy" leetcode-cn--difficulty-zh)) "简单")
  (equal (cdr (assoc "Medium" leetcode-cn--difficulty-zh)) "中等")
  (equal (cdr (assoc "Hard" leetcode-cn--difficulty-zh)) "困难"))

;;; 结果
(if test-unit--failures
    (progn
      (message "\n%d 项失败：" (length test-unit--failures))
      (dolist (f (nreverse test-unit--failures))
        (message "  - %s" f))
      (kill-emacs 1))
  (message "全部通过"))

(provide 'test-unit)
;;; test-unit.el ends here
