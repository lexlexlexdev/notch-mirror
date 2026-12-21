.PHONY: build run

APP := .build/Notch Mirror.app
BINARY := .build/debug/NotchMirror
ICON := Resources/AppIcon.icns

build:
	swift build --product NotchMirror
	@if ! cmp -s "$(BINARY)" "$(APP)/Contents/MacOS/NotchMirror" || \
	    ! cmp -s Info.plist "$(APP)/Contents/Info.plist" || \
	    ! cmp -s "$(ICON)" "$(APP)/Contents/Resources/AppIcon.icns"; then \
		mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources" && \
		cp Info.plist "$(APP)/Contents/Info.plist" && \
		cp "$(BINARY)" "$(APP)/Contents/MacOS/NotchMirror" && \
		cp "$(ICON)" "$(APP)/Contents/Resources/AppIcon.icns" && \
		codesign --force --sign - "$(APP)"; \
	else \
		codesign --verify "$(APP)" || codesign --force --sign - "$(APP)"; \
	fi

run: build
	open "$(APP)"
