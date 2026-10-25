#!/bin/sh
# 一次性跑完字节编译与全部测试，任一失败即非零退出。
# 用法：./test/run-tests.sh
set -e
cd "$(dirname "$0")/.."

echo "== byte-compile =="
rm -f *.elc
emacs -Q --batch -L . -f batch-byte-compile leetcode-cn.el 2>&1 \
  | grep -iE 'error' && { echo "byte-compile 失败"; exit 1; }
echo "ok"

for t in test/test-unit.el test/test-lang-switch.el; do
  echo "== $t =="
  emacs -Q --batch -L . -l "$t" 2>&1 | grep -vE '^Loading|^leetcode\.cn:'
done

echo "全部测试通过"
