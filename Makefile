# 满屏（Manping）—— 目标约定见 Felix2yu/.github/docs/makefile.md
# 原生 macOS SwiftUI 客户端：无 Dockerfile，docker 目标豁免（NO_DOCKER 登记）。
.PHONY: help build dev test lint lint-strict fmt clean

help:
	@echo "make build       编译（swift build）"
	@echo "make dev         运行 Manping（swift run Manping）"
	@echo "make test        单元测试（swift test）"
	@echo "make lint        编译期类型检查（swift build）"
	@echo "make lint-strict 追加 xcrun swift-format lint --strict（存量告警未清零）"
	@echo "make fmt         xcrun swift-format format -i 写回"
	@echo "make clean       swift package clean"

build:
	swift build

dev:
	swift run Manping

test:
	swift test

lint: build

lint-strict: lint
	xcrun swift-format lint -r --strict Sources Tests

fmt:
	xcrun swift-format format -i -r Sources Tests

clean:
	swift package clean
