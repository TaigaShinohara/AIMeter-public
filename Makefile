.PHONY: run restart build test verify help

run:
	@./run.sh

restart:
	@./run.sh -r

build:
	@./scripts/build_app.sh

test:
	@swift test -j 2
	@PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s Tests -p 'test_*.py'

verify:
	@PYTHONDONTWRITEBYTECODE=1 python3 scripts/verify.py

help:
	@echo "AIMeter コマンド一覧:"
	@echo "  make run       - AIMeter を起動 (変更があれば自動ビルド、起動中なら前面表示)"
	@echo "  make restart   - 実行中の AIMeter を終了して最新版を再起動"
	@echo "  make build     - 新規のローカル用アプリと検証済みZIPを生成（設置なし）"
	@echo "  make test      - Swiftと Pythonの単体テストを実行"
	@echo "  make verify    - テスト・Store構成ビルド・参照照合を実行し、成功を記録"
