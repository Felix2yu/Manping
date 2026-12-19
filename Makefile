# 满屏（Manping）—— 目标约定见 Felix2yu/.github/docs/makefile.md
# 原生 macOS SwiftUI 客户端：无 Dockerfile，docker 目标豁免（NO_DOCKER 登记）。
.PHONY: build dev test lint fmt clean

build:
	swift build

dev:
	swift run Manping

test:
	swift test

lint:
	swift build

fmt:
	@if command -v swift-format >/dev/null 2>&1; then \
		swift-format format -i -r Sources Tests; \
	else \
		echo "  （未安装 swift-format，跳过）"; \
	fi

clean:
	swift package clean
