APP := build/Build/Products/Debug/ReviewQueue.app
RELEASE_APP := build/Build/Products/Release/ReviewQueue.app
VERSION ?= 0.0.0

.PHONY: project build run demo test release

project:
	xcodegen generate --quiet

build: project
	xcodebuild -project ReviewQueue.xcodeproj -scheme ReviewQueue -configuration Debug -derivedDataPath build -quiet build

run: build
	-pkill -x ReviewQueue
	open $(APP)

# Fake data, no GitHub calls and no notifications. Handy for UI work.
demo: build
	-pkill -x ReviewQueue
	open $(APP) --args -demo YES

test:
	cd Core && swift test

# Universal (Apple silicon + Intel), ad-hoc signed build, zipped for GitHub Releases.
# CI runs this when a version tag is pushed: make release VERSION=1.2.3
release: project
	xcodebuild -project ReviewQueue.xcodeproj -scheme ReviewQueue -configuration Release -derivedDataPath build -quiet MARKETING_VERSION=$(VERSION) ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
	rm -f build/ReviewQueue.zip
	ditto -c -k --sequesterRsrc --keepParent $(RELEASE_APP) build/ReviewQueue.zip
