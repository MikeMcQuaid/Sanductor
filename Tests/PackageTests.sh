#!/bin/bash
# Exercise iCloud signing and notarisation without credentials or network access.
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p .test-scratch
scratch="$(mktemp -d "${PWD}/.test-scratch/package.XXXXXX")"
trap 'rm -rf "${scratch}"' EXIT
contents="${scratch}/.DerivedData/Build/Products/Release/Sanductor.app/Contents"
mkdir -p "${scratch}/script" "${scratch}/bin" "${scratch}/tmp" "${scratch}/App" "${contents}/MacOS"
cp script/package "${scratch}/script/"
cp App/Sanductor-iCloud.entitlements "${scratch}/App/"
echo 'int main(void) { return 0; }' | xcrun clang -x c - -o "${contents}/MacOS/Sanductor"
/usr/libexec/PlistBuddy -c 'Add CFBundleIdentifier string com.mikemcquaid.Sanductor' \
  -c 'Add CFBundleExecutable string Sanductor' -c 'Add CFBundlePackageType string APPL' "${contents}/Info.plist"
python3 - "${scratch}/profile.plist" <<'PROFILE'
import plistlib, sys
with open(sys.argv[1], 'wb') as profile:
    plistlib.dump({
        'TeamIdentifier': ['TEAM000001'],
        'DeveloperCertificates': [b'def', b'abc'],
        'Entitlements': {
            'com.apple.application-identifier': 'PREFIX0001.com.mikemcquaid.Sanductor',
            'com.apple.developer.icloud-services': '*',
            'com.apple.developer.icloud-container-identifiers': ['iCloud.com.mikemcquaid.Sanductor'],
            'com.apple.developer.icloud-container-environment': ['Production'],
        },
    }, profile)
PROFILE
cat >"${scratch}/script/zip" <<'ZIP'
#!/bin/bash
echo zip >>events
echo .build/Sanductor.zip
ZIP
cat >"${scratch}/bin/security" <<'SECURITY'
#!/bin/bash
case "$1" in
  cms) cat "$4" ;;
  find-identity) echo '  1) A9993E364706816ABA3E25717850C26C9CD0D89D "Developer ID Application: Fixture"' ;;
  list-keychains) [[ $# -gt 3 ]] || echo '"fixture.keychain-db"' ;;
  delete-keychain) echo cleanup >>events ;;
esac
exit 0
SECURITY
cat >"${scratch}/bin/xcrun" <<'XCRUN'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >>calls
submission=39ecde57-af81-4b28-a369-1ec62f3a145f
case "$1 $2" in
  'notarytool submit')
    [[ "${PACKAGE_TEST_MODE}" != submit-failure ]] || exit 65
    if [[ " $* " == *' --wait '* ]]; then
      echo 'The request timed out.' >&2
      exit 65
    fi
    printf '<plist version="1.0"><dict><key>id</key><string>%s</string></dict></plist>\n' "${submission}"
    ;;
  'notarytool wait')
    [[ "$3" == "${submission}" ]] || exit 99
    attempt=$(($(cat attempts 2>/dev/null || echo 0) + 1))
    echo "${attempt}" >attempts
    if [[ "${PACKAGE_TEST_MODE}" == persistent || ("${PACKAGE_TEST_MODE}" == transient && "${attempt}" == 1) ]]; then
      echo 'The request timed out.' >&2
      exit 65
    fi
    status=Accepted
    [[ "${PACKAGE_TEST_MODE}" != invalid ]] || status=Invalid
    printf '<plist version="1.0"><dict><key>status</key><string>%s</string></dict></plist>\n' "${status}"
    [[ "${status}" == Accepted ]] || exit 65
    ;;
  'notarytool log')
    [[ "$3" == "${submission}" ]] || exit 99
    echo 'Invalid signature diagnostic'
    ;;
  'stapler staple') echo staple >>events ;;
  *) exit 99 ;;
esac
XCRUN
cat >"${scratch}/bin/codesign" <<'CODESIGN'
#!/bin/bash
set -euo pipefail
if [[ "$1" == --force ]]; then
  while [[ "$1" != --entitlements ]]; do shift; done
  case "${PACKAGE_TEST_MODE}" in
    wrong-environment) /usr/libexec/PlistBuddy -c 'Set :com.apple.developer.icloud-container-environment Development' "$2" ;;
    wrong-container) /usr/libexec/PlistBuddy -c 'Set :com.apple.developer.icloud-container-identifiers:0 iCloud.other' "$2" ;;
    missing-service) /usr/libexec/PlistBuddy -c 'Delete :com.apple.developer.icloud-services' "$2" ;;
  esac
  exec /usr/bin/codesign --force --sign - --entitlements "$2" "$3"
fi
exec /usr/bin/codesign "$@"
CODESIGN
for command in spctl sleep; do
  printf '#!/bin/bash\necho %s >>events\n' "${command}" >"${scratch}/bin/${command}"
done
chmod +x "${scratch}/script/"* "${scratch}/bin/"*

for mode in wrong-environment wrong-container missing-service wrong-profile missing-profile-environment wrong-certificate \
  transient success persistent invalid submit-failure; do
  : >"${scratch}/calls"
  : >"${scratch}/events"
  echo 0 >"${scratch}/attempts"
  result=0
  diagnostic='com.apple.developer.icloud-'
  cp "${scratch}/profile.plist" "${scratch}/selected.plist"
  if [[ "${mode}" == wrong-profile ]]; then
    /usr/libexec/PlistBuddy -c 'Set :Entitlements:com.apple.developer.icloud-container-identifiers:0 iCloud.other' "${scratch}/selected.plist"
  elif [[ "${mode}" == missing-profile-environment ]]; then
    /usr/libexec/PlistBuddy -c 'Delete :Entitlements:com.apple.developer.icloud-container-environment' "${scratch}/selected.plist"
    diagnostic='Developer ID profile must allow com.apple.developer.icloud-container-environment = Production'
  elif [[ "${mode}" == wrong-certificate ]]; then
    /usr/libexec/PlistBuddy -c 'Delete :DeveloperCertificates:1' "${scratch}/selected.plist"
    diagnostic='signing certificate A9993E364706816ABA3E25717850C26C9CD0D89D (profile certificates: 589C22335A381F122D129225F5C0BA3056ED5811)'
  fi
  env -i PATH="${scratch}/bin:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${scratch}/tmp/" \
    DEVELOPER_ID_APPLICATION_CERTIFICATE=Zml4dHVyZQ== DEVELOPER_ID_APPLICATION_CERTIFICATE_PASSWORD=fixture \
    SANDUCTOR_DEVELOPER_ID_PROFILE="$(base64 -i "${scratch}/selected.plist")" \
    NOTARIZATION_KEY=fixture NOTARIZATION_KEY_ID=fixture NOTARIZATION_ISSUER_ID=fixture PACKAGE_TEST_MODE="${mode}" \
    "${scratch}/script/package" >"${scratch}/package.log" 2>&1 || result=$?
  case "${mode}" in
    wrong-* | missing-*)
      if [[ "${result}" == 0 || -s "${scratch}/calls" ]] || grep -qx zip "${scratch}/events"; then
        echo "Packaging advanced with invalid CloudKit entitlements (${mode})" >&2
        exit 1
      fi
      grep -Fq "${diagnostic}" "${scratch}/package.log"
      grep -qx cleanup "${scratch}/events"
      continue
      ;;
    transient | success)
      if [[ "${result}" != 0 ]]; then
        cat "${scratch}/package.log"
        echo "Packaging failed after ${mode} notarisation" >&2
        exit 1
      fi
      attempts=1
      [[ "${mode}" != transient ]] || attempts=2
      [[ "$(cat "${scratch}/attempts")" == "${attempts}" ]]
      grep -qx staple "${scratch}/events"
      grep -qx spctl "${scratch}/events"
      [[ "$(grep -cx zip "${scratch}/events")" == 2 ]]
      cmp "${scratch}/selected.plist" "${contents}/embedded.provisionprofile"
      /usr/bin/codesign --display --entitlements - --xml "${contents}/MacOS/Sanductor" >"${scratch}/signed.plist"
      [[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.application-identifier' "${scratch}/signed.plist")" == PREFIX0001.com.mikemcquaid.Sanductor ]]
      ;;
    *)
      [[ "${result}" != 0 ]]
      ! grep -qx staple "${scratch}/events"
      ! grep -qx spctl "${scratch}/events"
      [[ "$(grep -cx zip "${scratch}/events")" == 1 ]]
      case "${mode}" in
        persistent)
          [[ "$(cat "${scratch}/attempts")" == 3 ]]
          ruby -ryaml - "${scratch}/calls" <<'WORKFLOW'
jobs = YAML.load_file('.github/workflows/tests.yml').fetch('jobs')
wait_minutes = File.readlines(ARGV.fetch(0)).sum do |call|
  call[/\Anotarytool wait .* --timeout (\d+)m\b/, 1].to_i
end
build_minutes = jobs.fetch('build-and-test').fetch('timeout-minutes')
unless jobs.fetch('analyze').fetch('timeout-minutes') >= build_minutes + wait_minutes
  abort 'CI analysis must allow time for builds and every notarisation wait'
end
WORKFLOW
          ;;
        invalid)
          [[ "$(cat "${scratch}/attempts")" == 1 ]]
          grep -q 'Invalid signature diagnostic' "${scratch}/package.log"
          ;;
        submit-failure) [[ "$(cat "${scratch}/attempts")" == 0 ]] ;;
        *) exit 1 ;;
      esac
      ;;
  esac
  [[ "$(grep -c '^notarytool submit ' "${scratch}/calls")" == 1 ]]
  grep -qx cleanup "${scratch}/events"
done
echo 'iCloud signing and notarisation script tests passed'
