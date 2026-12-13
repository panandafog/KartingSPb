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
