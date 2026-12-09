#!/usr/bin/env bash
# eval output from scripts/testflight_ci.py. Only the names that script emits
# are accepted, so a bug in that output cannot run a command next to the API key.
eval_assignments() {
  local output="$1"
  local line key value
  if [ -z "$output" ]; then
    echo "Refusing an empty assignment." >&2
    return 1
  fi
  # A quoted here-string does not run $(...) that might be hiding in the text.
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    key=${line%%=*}
    value=${line#*=}
    case "$key" in
      MARKETING_VERSION|BUILD_NUMBER|LATEST_UPLOADED|COMMITTED_VERSION|COMMITTED_BUILD|NEXT_BUILD|KIND|RETRY) ;;
      *)
        echo "Refusing an unexpected assignment." >&2
        return 1
        ;;
    esac
    case "$value" in
      *[!A-Za-z0-9._]*)
        echo "Refusing an unexpected assignment." >&2
        return 1
        ;;
      "")
        echo "Refusing an unexpected assignment." >&2
        return 1
        ;;
    esac
  done <<< "$output"
  eval "$output"
}
