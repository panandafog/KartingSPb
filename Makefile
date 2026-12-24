.PHONY: build test ci lint project

build:
	xcodebuild -project Karting.xcodeproj -scheme Karting -configuration Debug \
		-onlyUsePackageVersionsFromResolvedFile -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData \
		CODE_SIGNING_ALLOWED=NO build

test:
	sh Scripts/test.sh

ci: test
	cmp DerivedData/Tests/SourcePackages/checkouts/KartingCore/Resources/ActivityBoxVenues.json Karting/Resources/ActivityBoxVenues.json

.PHONY: resolve-core
resolve-core: project
	xcodebuild -resolvePackageDependencies -project Karting.xcodeproj -scheme Karting -derivedDataPath DerivedData
	cp DerivedData/SourcePackages/checkouts/KartingCore/Resources/ActivityBoxVenues.json Karting/Resources/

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
