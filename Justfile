xcode := "xcodebuild -scheme WindowRow -destination platform=macOS -derivedDataPath DerivedData"

[private]
default:
    @just --list

# Build the Debug app.
build:
    {{ xcode }} -configuration Debug build

# Build and open the Debug app.
run: build
    open "DerivedData/Build/Products/Debug/Window Row.app"

# Run the macOS test suite without code signing.
test:
    {{ xcode }} test CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO

# Check Swift formatting and lint rules without changing files.
lint:
    swiftformat --lint --cache ignore .
    swiftlint lint --strict --no-cache

# Format Swift sources in place.
format:
    swiftformat --cache ignore .

# Run formatting checks, lint and tests.
check: lint test

# Clean Xcode build products.
clean:
    {{ xcode }} clean

# Build the Release app locally.
release:
    {{ xcode }} -configuration Release build

# Create a local Release archive for export in Xcode.
archive:
    {{ xcode }} -configuration Release archive -archivePath .build/WindowRow.xcarchive

# Archive the official app with production licensing and Sparkle updates.
distribution:
    {{ xcode }} -configuration Release -xcconfig Config/Distribution.xcconfig archive -archivePath .build/WindowRow-Distribution.xcarchive

# Test Sparkle and the appcast publisher using a disposable signing key.
test-release: build
    Scripts/release/test.sh "$PWD/DerivedData/Build/Products/Debug/Window Row.app"


# Build the installer locally without submitting or publishing anything.
dmg-preview: distribution
    Scripts/release/dmg.sh ".build/WindowRow-Distribution.xcarchive/Products/Applications/Window Row.app" .build/WindowRow-preview.dmg

# Run the full signing and notarization check on GitHub without publishing.
release-check version="0.1.0":
    gh workflow run release.yml --ref main -f version={{quote(version)}} -f publish=false

# Publish the tested main branch. Beta versions go to GitHub only.
publish version:
    gh workflow run release.yml --ref main -f version={{quote(version)}} -f publish=true
