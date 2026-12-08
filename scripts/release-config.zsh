# Shared by build-app.sh and notarize.sh for Developer ID releases. Sourced, not run.
#
# Settings, highest priority first:
#   SIGN_IDENTITY      identity to sign with: a SHA-1 or a full
#                      "Developer ID Application: …" name
#   CODESIGN_IDENTITY  else this name
#   APPLE_TEAM_ID      else the Developer ID Application identity of this team;
#                      when set, the signed app must also carry this team
#   NOTARY_PROFILE     notarytool keychain profile (notarize.sh)
#
# The last three fall back to ~/.config/mac-release/env (under $XDG_CONFIG_HOME
# when that is set; KEY=value lines, no quotes) when it exists. The file is
# read, never sourced, and a variable already set in the environment wins, even
# when set to "" (so `NOTARY_PROFILE= make release` really has no profile).

load_mac_release_env() {
  local file="${XDG_CONFIG_HOME:-$HOME/.config}/mac-release/env" key value
  [[ -f "$file" ]] || return 0
  setopt localoptions extendedglob
  while IFS='=' read -r key value || [[ -n "$key" ]]; do
    # Tolerate `export KEY=value` and spaces around the "=".
    key=${${key## #}#export }
    key=${key// /}
    value=${value%$'\r'}
    value=${value## #}
    value=${value%% #}
    [[ "$key" == (CODESIGN_IDENTITY|APPLE_TEAM_ID|NOTARY_PROFILE) ]] || continue
    # Set in the environment, even to "", beats the file.
    [[ -v $key ]] || export "$key=$value"
  done < "$file"
}

# Prints the SHA-1 of the one valid Developer ID Application identity that
# matches the settings above. Refuses rather than guesses when several match:
# a renewed certificate has the same name as the one it replaces.
resolve_sign_identity() {
  local matches want
  # The same certificate in two keychains is listed twice: count it once.
  matches=$(security find-identity -v -p codesigning | grep -F '"Developer ID Application: ' | awk '!seen[$2]++' || true)
  if [[ "${SIGN_IDENTITY:-}" =~ '^[0-9A-Fa-f]{40}$' ]]; then
    # A SHA-1 must still be one of the valid Developer ID identities.
    want="SHA-1 $SIGN_IDENTITY"
    matches=$(awk -v sha="${(U)SIGN_IDENTITY}" 'toupper($2) == sha' <<< "$matches")
  elif [[ -n "${SIGN_IDENTITY:-}" ]]; then
    want="$SIGN_IDENTITY"
    matches=$(grep -F -- "\"$want\"" <<< "$matches" || true)
  elif [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    want="$CODESIGN_IDENTITY"
    matches=$(grep -F -- "\"$want\"" <<< "$matches" || true)
  elif [[ -n "${APPLE_TEAM_ID:-}" ]]; then
    want="team $APPLE_TEAM_ID"
    matches=$(grep -F -- "($APPLE_TEAM_ID)\"" <<< "$matches" || true)
  else
    want="any Developer ID Application identity"
  fi
  local count
  count=$(grep -c . <<< "$matches" || true)
  if (( count == 0 )); then
    echo "No valid Developer ID Application identity matches $want." >&2
    echo "Set SIGN_IDENTITY, CODESIGN_IDENTITY or APPLE_TEAM_ID (see docs/RELEASING.md)." >&2
    return 1
  elif (( count > 1 )); then
    echo "$count valid identities match $want; delete the old one or set SIGN_IDENTITY to a SHA-1:" >&2
    echo "$matches" >&2
    return 1
  fi
  awk '{print $2}' <<< "$matches"
}

# Prints the team ID that ends a valid identity's name: "… (TEAMID)".
identity_team() {
  security find-identity -v -p codesigning \
    | awk -v sha="${(U)1}" 'toupper($2) == sha' \
    | sed -nE 's/.*\(([A-Z0-9]+)\)"$/\1/p' | head -1
}

# Fails when APPLE_TEAM_ID is set and the signed app belongs to another team.
# A wrong-team certificate signs fine and is only rejected by the notary.
check_team() {
  local app="$1" team
  [[ -n "${APPLE_TEAM_ID:-}" ]] || return 0
  team=$(codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  if [[ "$team" != "$APPLE_TEAM_ID" ]]; then
    echo "$app is signed by team '$team', expected $APPLE_TEAM_ID." >&2
    return 1
  fi
  echo "Signed by team $team"
}
