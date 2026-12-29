xcode := "xcodebuild -scheme WindowRow -destination platform=macOS -derivedDataPath DerivedData"

[private]
default:
    @just --list

# Build the Debug app.
build:
    {{ xcode }} -configuration Debug build

# Build and open the Debug app.
run: build
    open DerivedData/Build/Products/Debug/WindowRow.app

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
