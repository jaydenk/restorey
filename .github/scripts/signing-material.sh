#!/usr/bin/env bash
# signing-material.sh: puts the release signing material on a CI runner, and takes it off again (release.yml).
#
#   install  a keychain of its own at $KEYCHAIN_PATH (random password), the Developer ID certificate imported into it
#            with its private key non-extractable and usable by codesign only, the keychain first in the search
#            list, both provisioning profiles installed under their UUIDs, and the notary credentials stored in the
#            keychain as the profile restorey-notary. Each part is proved before it returns.
#   check    install, then remove on every exit path: proves the secrets work, leaving nothing behind.
#   remove   deletes the keychain, the installed profiles and any decoded file, and restores the search list.
#            Tolerates any of them being gone already.
#
# Secrets come only from the environment, under the secrets' own names (DEVELOPER_ID_P12_BASE64,
# DEVELOPER_ID_P12_PASSWORD, PROFILE_APP_BASE64, PROFILE_AGENT_BASE64, NOTARY_APPLE_ID, NOTARY_PASSWORD,
# NOTARY_TEAM_ID), never from arguments. Two commands take one as an argument, because they offer no other way but a
# GUI prompt: security import (the .p12 password) and notarytool store-credentials (the notary password; the design's
# stated exception). The runner is single-use and GitHub masks
# the values in the log. Nothing decoded is written to standard output, and commands are never traced.
# Also reads KEYCHAIN_PATH and RUNNER_TEMP. Runs under macOS's bash 3.2.
set -euo pipefail

TEAM="X72LEXP4DY"
NOTARY_PROFILE="restorey-notary"
APP_PROFILE_NAME="Restorey Developer ID"
AGENT_PROFILE_NAME="Restorey Agent Developer ID"
: "${KEYCHAIN_PATH:?KEYCHAIN_PATH must name the temporary keychain}"
: "${RUNNER_TEMP:?RUNNER_TEMP must be set}"
WORK="$RUNNER_TEMP/signing-material"
SEARCH_LIST="$WORK/search-list.txt"
INSTALLED="$WORK/installed-profiles.txt"
PROFILE_DIRS=(
  "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
  "$HOME/Library/MobileDevice/Provisioning Profiles"
)

fail() { echo "::error::$*"; exit 1; }

# The user keychain search list, one path per line, without security's quotes and indentation.
search_list() {
  local keychain
  security list-keychains -d user | while IFS= read -r keychain; do
    keychain="${keychain#"${keychain%%[![:space:]]*}"}"
    keychain="${keychain#\"}"
    keychain="${keychain%\"}"
    if [[ -n "$keychain" ]]; then echo "$keychain"; fi
  done
}

require_secrets() {
  local variable
  for variable in DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_P12_PASSWORD PROFILE_APP_BASE64 PROFILE_AGENT_BASE64 \
      NOTARY_APPLE_ID NOTARY_PASSWORD NOTARY_TEAM_ID; do
    [[ -n "${!variable:-}" ]] \
      || fail "the secret $variable is empty or missing in the release environment (docs/releasing.md, setup e)"
  done
}

# install_profile <secret variable> <expected name>
install_profile() {
  local variable="$1" expected="$2" file uuid name dir
  file="$WORK/profile.provisionprofile"
  printf '%s' "${!variable}" | base64 --decode >"$file" || fail "$variable isn't valid base64"
  uuid=$(security cms -D -i "$file" 2>/dev/null | plutil -extract UUID raw -o - - 2>/dev/null) \
    || fail "$variable isn't a readable provisioning profile"
  name=$(security cms -D -i "$file" | plutil -extract Name raw -o - -)
  [[ "$name" == "$expected" ]] || fail "$variable holds the profile '$name', not '$expected'"
  for dir in "${PROFILE_DIRS[@]}"; do
    # Noted before the copy, so remove deletes a partly written copy too.
    echo "$dir/$uuid.provisionprofile" >>"$INSTALLED"
    mkdir -p "$dir"
    cp "$file" "$dir/$uuid.provisionprofile"
  done
  rm -f "$file"
  echo "Installed the profile '$name' ($uuid)"
}

install() {
  require_secrets
  [[ ! -e "$KEYCHAIN_PATH" ]] || fail "$KEYCHAIN_PATH exists already; remove runs first"
  mkdir -p "$WORK"
  search_list >"$SEARCH_LIST"
  : >"$INSTALLED"

  # GitHub's "Sign Xcode applications" sequence. The password is made here and never leaves this process: the
  # keychain stays unlocked for 6 hours (-lut 21600), longer than the job may run.
  local password certificate identities
  password=$(openssl rand -hex 24)
  echo "::add-mask::$password"
  security create-keychain -p "$password" "$KEYCHAIN_PATH"
  security set-keychain-settings -lut 21600 "$KEYCHAIN_PATH"
  security unlock-keychain -p "$password" "$KEYCHAIN_PATH"
  certificate="$WORK/developer-id.p12"
  printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 --decode >"$certificate" \
    || fail "DEVELOPER_ID_P12_BASE64 isn't valid base64"
  # The private key can't be exported again (-x) and only codesign may use it (-T), not any application (-A).
  if ! security import "$certificate" -P "$DEVELOPER_ID_P12_PASSWORD" -x -t cert -f pkcs12 -k "$KEYCHAIN_PATH" \
      -T /usr/bin/codesign; then
    rm -f "$certificate"
    fail "importing the Developer ID certificate failed: check DEVELOPER_ID_P12_BASE64 and DEVELOPER_ID_P12_PASSWORD"
  fi
  rm -f "$certificate"
  # Lets Apple's signing tools use the key without a prompt.
  security set-key-partition-list -S apple-tool:,apple: -k "$password" "$KEYCHAIN_PATH" >/dev/null
  # First in the search list (release.sh looks for the identity there), the keychains already listed after it.
  local listed=() keychain
  while IFS= read -r keychain; do listed+=("$keychain"); done <"$SEARCH_LIST"
  security list-keychains -d user -s "$KEYCHAIN_PATH" ${listed[@]+"${listed[@]}"}

  identities=$(security find-identity -v -p codesigning "$KEYCHAIN_PATH")
  if ! grep -E "\"Developer ID Application: .+ \\($TEAM\\)\"" <<<"$identities"; then
    echo "$identities"
    fail "no valid Developer ID Application identity for $TEAM in the imported certificate (above)." \
      "With \"0 valid identities found\", the runner may lack Apple's Developer ID G2 intermediate:" \
      "docs/releasing.md, \"If a dry run fails\""
  fi

  install_profile PROFILE_APP_BASE64 "$APP_PROFILE_NAME"
  install_profile PROFILE_AGENT_BASE64 "$AGENT_PROFILE_NAME"

  # It checks the credentials with Apple before storing them; history proves the stored profile works the way
  # release.sh uses it (--keychain-profile with --keychain).
  xcrun notarytool store-credentials "$NOTARY_PROFILE" --apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" \
    --password "$NOTARY_PASSWORD" --keychain "$KEYCHAIN_PATH" \
    || fail "Apple refused the notary credentials: check NOTARY_APPLE_ID, NOTARY_PASSWORD and NOTARY_TEAM_ID"
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" --keychain "$KEYCHAIN_PATH" >/dev/null \
    || fail "the stored notary profile can't be used (notarytool history failed)"
  echo "The Developer ID identity, both profiles and the notary profile are in place"
}

remove() {
  local file listed=() keychain
  if [[ -e "$KEYCHAIN_PATH" ]]; then
    security delete-keychain "$KEYCHAIN_PATH" || echo "::warning::couldn't delete $KEYCHAIN_PATH"
    rm -f "$KEYCHAIN_PATH"
    echo "Deleted the temporary keychain"
  fi
  if [[ -f "$SEARCH_LIST" ]]; then
    while IFS= read -r keychain; do
      if [[ "$keychain" != "$KEYCHAIN_PATH" ]]; then listed+=("$keychain"); fi
    done <"$SEARCH_LIST"
    if (( ${#listed[@]} > 0 )); then
      security list-keychains -d user -s "${listed[@]}" || echo "::warning::couldn't restore the keychain search list"
    fi
  fi
  if [[ -f "$INSTALLED" ]]; then
    while IFS= read -r file; do
      if [[ -e "$file" ]]; then rm -f "$file" && echo "Deleted $file"; fi
    done <"$INSTALLED"
  fi
  rm -rf "$WORK"
  # Captured first: grep -q exiting early under pipefail could hide a match behind the writer's SIGPIPE.
  local remaining
  remaining=$(search_list)
  if grep -qxF "$KEYCHAIN_PATH" <<<"$remaining"; then fail "$KEYCHAIN_PATH is still in the keychain search list"; fi
}

case "${1:-}" in
  install) install ;;
  remove) remove ;;
  check)
    trap 'remove' EXIT
    install
    echo "The signing credentials work; removing them until the release step"
    ;;
  *) echo "usage: $0 install | check | remove" >&2; exit 2 ;;
esac
