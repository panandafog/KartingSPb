.PHONY: build test ci lint project

build:
	xcodebuild -project Karting.xcodeproj -scheme Karting -configuration Debug \
		-destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData \
		CODE_SIGNING_ALLOWED=NO build

test:
	sh Scripts/test.sh

ci: test

lint:
	swiftlint lint --strict --no-cache

project:
	xcodegen generate

.PHONY: store-check store-capture
store-check:
	python3 -m Scripts.release.cli check
	python3 -m unittest Scripts.release.test_store

store-capture:
	sh Scripts/framepilot.sh prepare
	sh Scripts/framepilot.sh capture light
	sh Scripts/framepilot.sh capture dark
