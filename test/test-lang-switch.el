;;; test-lang-switch.el --- 语言切换丢弃提示的行为测试  -*- lexical-binding: t; -*-

;;; Commentary:
;; 在 batch 模式下验证 `leetcode-cn-set-language' 的三种情形：
;;   A) 有未保存改动 + 用户拒绝 → 取消切换，提示文案提到"丢弃"
;;   B) 有未保存改动 + 用户同意 → 切换成功
;;   C) 无改动 → 不询问
;; 运行：emacs -Q --batch -L . -l test/test-lang-switch.el

;;; Code:

(require 'leetcode-cn)

(setq leetcode-cn--cookie-cache nil
      leetcode-cn-directory "/tmp/lctest2")

(defun test-lang-switch--run ()
  "依次执行 A/B/C 三组断言，返回非 nil 表示全部通过。"
  (let ((p (make-leetcode-cn-problem :id "1"
                                     :title "Two Sum"
                                     :title-slug "two-sum"))
        (ok t))
    (leetcode-cn--solve p)

    ;; A) 有未保存改动 + 用户拒绝 → 应取消，且提示文案提到"丢弃"
    (goto-char (point-max))
    (insert "# unsaved\n")
    (let (asked)
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "cpp"))
                ((symbol-function 'yes-or-no-p)
                 (lambda (prompt) (setq asked prompt) nil)))
        (condition-case err
            (progn (leetcode-cn-set-language)
                   (setq ok nil)
                   (message "A) 失败：应当取消却切换了"))
          (user-error (message "A) 已取消：%s" (error-message-string err))))
        (message "A) 提示文案 = %s" asked)
        (unless (and asked (string-match-p "丢弃" asked))
          (setq ok nil)
          (message "A) 失败：提示文案未提到丢弃"))))

    ;; B) 用户同意 → 切到 cpp
    (with-current-buffer (get-file-buffer "/tmp/lctest2/1-two-sum.py")
      (let (asked)
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "cpp"))
                  ((symbol-function 'yes-or-no-p)
                   (lambda (prompt) (setq asked prompt) t)))
          (leetcode-cn-set-language))
        (message "B) 提示文案 = %s" asked)
        (message "B) 现在 buf=%s mode=%s" (buffer-name) major-mode)
        (unless (equal leetcode-cn--buffer-lang "cpp")
          (setq ok nil)
          (message "B) 失败：语言未切到 cpp"))))

    ;; C) 无改动 → 不应询问
    (with-current-buffer (get-file-buffer "/tmp/lctest2/1-two-sum.cpp")
      (let (called)
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "java"))
                  ((symbol-function 'yes-or-no-p)
                   (lambda (&rest _) (setq called t) t)))
          (leetcode-cn-set-language))
        (message "C) 无改动时是否询问 = %s / buf=%s" called (buffer-name))
        (unless (eq called nil)
          (setq ok nil)
          (message "C) 失败：无改动却仍询问"))))
    ok))

(let ((result (test-lang-switch--run)))
  (message "%s" (if result "全部通过" "存在失败项")))

(provide 'test-lang-switch)
;;; test-lang-switch.el ends here
