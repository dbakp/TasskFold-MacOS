#!/bin/zsh
# Match the distributed app's widget-free entitlements while retaining Debug fixtures.
# Usage: Scripts/test_mac.sh [test|build-for-testing] [additional xcodebuild arguments]
# The checked-in project is used as it is, minus the widget/share extension targets while the
# test runs; the project file is restored afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
action="${1:-test}"
[ "$#" -gt 0 ] && shift
backup="$(mktemp -d)"
cp Taskfold.xcodeproj/project.pbxproj "$backup/project.pbxproj"
restore_project() { cp "$backup/project.pbxproj" Taskfold.xcodeproj/project.pbxproj; rm -rf "$backup"; }
trap restore_project EXIT
python3 Scripts/project_variants.py Taskfold.xcodeproj/project.pbxproj --widgets 0 --share 0
xcodebuild -project Taskfold.xcodeproj -scheme Taskfold -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "${TASKFOLD_TEST_BUILD:-$HOME/Library/Caches/TaskfoldBuild/tests}" \
  CODE_SIGN_ENTITLEMENTS=Taskfold/Taskfold-Distribution.entitlements \
  -allowProvisioningUpdates "$action" "$@"
