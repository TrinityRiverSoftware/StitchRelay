# Contributing to StitchRelay

Use a Mac with full Xcode, Swift 6 and an iOS simulator runtime. Open Package.swift to work on the libraries or Examples/RelayDemo/RelayDemo.xcodeproj to run StitchRelay Lab. Simulator builds work without a signing team. For physical devices, create the ignored file `Examples/RelayDemo/Local.xcconfig` with your own values. Omit the second line if you can use the default identifier.

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = com.example.stitchrelay.lab
```

Both Debug and Release load these settings. Selecting a team in the Xcode project editor can write it into the tracked project file, so check your diff before committing.

## Before submitting

1. Run `swift test`. Tests use local TCP and Apple graphics services.
2. For transport, room or sync changes, run `STITCH_BONJOUR_TEST=1 swift test` on a Mac with local network access. These tests open Bonjour listeners and run multiple clients on one Mac.
3. Run `swift build -c release` and `Scripts/check-docs.sh`. The latter builds both iOS DocC archives under `.build/documentation` and treats documentation warnings as errors.
4. For Lab changes run the unsigned simulator build below. Test camera and network permission flows on physical devices when possible.
5. Review `git diff --cached --check` and the staged diff. Update tests and documentation with changes to public behavior.

```sh
xcodebuild -project Examples/RelayDemo/RelayDemo.xcodeproj \
  -scheme RelayDemo -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

Use a focused commit subject such as `fix(room): reserve reconnecting seats` or `docs: explain saved replica ownership`. Explain observable behavior and compatibility in the pull request. Avoid including live codes, signing teams or data from personal devices. See [SECURITY.md](SECURITY.md) for private reporting.

## Release checks

Use an unsigned clean checkout to verify package imports and demo builds. Run the full Bonjour suite. On separate devices, check first-run permissions, automatic and approved entry, decline, disconnect and recovery, host removal, and Sync relaunch. Confirm the intended tag points to the tested commit. Tagging locally, pushing to GitHub and publishing a GitHub release are separate actions.
