#!/usr/bin/env bash
# The kit in a real sandbox check-java. Usage: tests/check.sh [main]
# The single-quoted check commands expand in the sandbox's shell, in the workspace, not here.
# shellcheck disable=SC2016
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-main}
name=check-java
env_file=$repo/tests/sbxenv.yaml
kit_args=()
log=$(mktemp)
fails=0

remove_sandbox() {
  sbx env rm --force --no-input --name "$name" "$env_file" >/dev/null 2>&1 || true
}

cleanup() {
  remove_sandbox
  rm -f "$log"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }

fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# check <what> <command>: the command runs in the sandbox, in the workspace
check() {
  local what=$1
  shift
  if sbx exec "$name" sh -c "$*" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# mac <what> <command...>: the command runs on the Mac
mac() {
  local what=$1
  shift
  if "$@" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

create() {
  if ! sbx env create --force --no-input --name "$name" ${kit_args[@]+"${kit_args[@]}"} "$env_file" >>"$log" 2>&1; then
    tail -20 "$log"
    echo "FAIL create $name"
    exit 1
  fi
}

case $mode in
  main) ;;
  *)
    echo "usage: tests/check.sh [main]" >&2
    exit 2
    ;;
esac

mac "the kit is valid" sbx kit validate "$repo"
create

check "java 25 of temurin is the default" \
  '. /opt/java/current/release && case $JAVA_VERSION in 25*) ;; *) exit 1;; esac && grep -qi temurin /opt/java/current/release'
check "JAVA_HOME is /opt/java/current" '[ "$JAVA_HOME" = /opt/java/current ]'
check "java and javac are on PATH" 'java -version && javac -version'
check "the log names the resolved version and a checked sha256" 'grep -q "sha256 ok" /var/log/sbx-java.log'

if [ "$fails" -ne 0 ]; then
  mkdir -p "$repo/scratchpad"
  cp "$log" "$repo/scratchpad/check.log"
fi

remove_sandbox
mac "no sandbox $name is left" sh -c "! sbx ls 2>/dev/null | grep -qw $name"

[ "$fails" -eq 0 ]
