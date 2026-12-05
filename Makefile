APP := build/Build/Products/Debug/ReviewQueue.app

.PHONY: project build run demo test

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
