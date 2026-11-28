# Secret Santa Draw: Gift Swap (iPhone)

A gift exchange app with no server: everything lives in iCloud (CloudKit).

- The organizer's group is a record zone in their private database, shared with a
  zone-wide CKShare. Two CKSyncEngines (private + shared) keep phones in step.
- The draw runs on the organizer's phone. Each match is sealed to the giver's
  Curve25519 key (iCloud Keychain), so nobody else can read it.
- Join codes and push notifications use the app's public database
  (`Core/JoinCodes.swift`, `Core/Notices.swift`).

## Build

Needs Xcode 26.3 and XcodeGen. Don't edit the `.pbxproj`; change `project.yml`.

    export DEVELOPER_DIR=/Applications/Xcode-26.3.app/Contents/Developer
    xcodegen generate
    xcodebuild test -scheme SecretSanta -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath build

Screenshots (debug builds): launch with `-screenshotDemo YES -screenshotScreen home|reveal|organizer|invite|wishlist`.
The Simulator only redraws while its window is in front.

Support and privacy pages: `docs/` (GitHub Pages).
