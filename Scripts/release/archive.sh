#!/bin/bash
set -euo pipefail

# The runner can also build other apps. Preserve its keychain search list.
keychain="$RUNNER_TEMP/windowrow.keychain-db"
certificate="$RUNNER_TEMP/windowrow.p12"
umask 077
security list-keychains -d user > "$RUNNER_TEMP/windowrow-keychains"
printf '%s' "${DEVELOPER_ID_CERT_BASE64:?}" | base64 -D > "$certificate"
security create-keychain -p "${KEYCHAIN_PASSWORD:?}" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$keychain"
security import "$certificate" -k "$keychain" -P "${DEVELOPER_ID_CERT_PASSWORD:?}" -T /usr/bin/codesign
rm -f "$certificate"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$keychain"
unset DEVELOPER_ID_CERT_BASE64 DEVELOPER_ID_CERT_PASSWORD KEYCHAIN_PASSWORD
xargs security list-keychains -d user -s "$keychain" < "$RUNNER_TEMP/windowrow-keychains"
umask 022

archive=.build/WindowRow-Distribution.xcarchive
xcodebuild archive -scheme WindowRow -destination 'generic/platform=macOS' \
    -configuration Release -xcconfig Config/Distribution.xcconfig \
    -derivedDataPath DerivedData -onlyUsePackageVersionsFromResolvedFile -archivePath "$archive" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" OTHER_CODE_SIGN_FLAGS=--timestamp \
    MARKETING_VERSION="${VERSION%%-*}" CURRENT_PROJECT_VERSION="$GITHUB_RUN_NUMBER"
xcodebuild -exportArchive -archivePath "$archive" -exportPath .build/export \
    -exportOptionsPlist Scripts/release/ExportOptions.plist

app=".build/export/Window Row.app"
requirement='anchor apple generic and certificate leaf[subject.OU] = "9C2C8XK2UW"'
requirement+=' and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
codesign --verify --deep --strict -R="$requirement" "$app"
lipo "$app/Contents/MacOS/Window Row" -verify_arch arm64
lipo "$app/Contents/MacOS/Window Row" -verify_arch x86_64
plist="$app/Contents/Info.plist"
test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "${VERSION%%-*}"
test "$(plutil -extract CFBundleVersion raw "$plist")" = "$GITHUB_RUN_NUMBER"
for key in PolarOrganizationID PolarLicenseBenefitID PolarCheckoutURL PolarCustomerPortalURL SUPublicEDKey; do
    value=$(plutil -extract "$key" raw "$plist")
    [[ -n "$value" && "$value" != *sandbox* ]]
done
