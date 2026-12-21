.PHONY: build run

APP := .build/Notch Mirror.app
BINARY := .build/debug/NotchMirror

build:
	swift build --product NotchMirror
	@if ! cmp -s "$(BINARY)" "$(APP)/Contents/MacOS/NotchMirror" || \
	    ! cmp -s Info.plist "$(APP)/Contents/Info.plist"; then \
		mkdir -p "$(APP)/Contents/MacOS" && \
		cp Info.plist "$(APP)/Contents/Info.plist" && \
		cp "$(BINARY)" "$(APP)/Contents/MacOS/NotchMirror" && \
		codesign --force --sign - "$(APP)"; \
	else \
		codesign --verify "$(APP)" || codesign --force --sign - "$(APP)"; \
	fi

run: build
	open "$(APP)"
