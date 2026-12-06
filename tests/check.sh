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

# A Java HTTPS request with no options: the proxy comes from JAVA_TOOL_OPTIONS (sbx), the trust from cacerts (kit).
java_https='cat >/tmp/H.java <<EOF
public class H { public static void main(String[] a) throws Exception {
  var c = java.net.http.HttpClient.newBuilder().proxy(java.net.ProxySelector.getDefault()).build();
  var r = java.net.http.HttpRequest.newBuilder(java.net.URI.create("https://repo.maven.apache.org/maven2/")).build();
  System.exit(c.send(r, java.net.http.HttpResponse.BodyHandlers.discarding()).statusCode() == 200 ? 0 : 1); } }
EOF
java /tmp/H.java'

# policy_check <host:port>: the policy log of this run allowed the host, and blocked nothing beyond the known
# harmless ones. The Claude kit's apt refresh is blocked in every sandbox (plain HTTP, and with sbx v0.55.0 its SRV
# lookup of the proxy); every other blocked host is a finding.
policy_check() {
  local policy blocked
  policy=$(sbx policy log "$name" --json --limit 0 2>>"$log" || true)
  if jq -e --arg since "$since" --arg host "$1" \
    '[.allowed[]? | select(.last_seen[0:19] >= $since) | .host] | index($host) != null' <<<"$policy" >/dev/null 2>&1; then
    pass "the policy log of this run allowed $1"
  else
    fail "the policy log of this run allowed $1"
  fi
  blocked=$(jq -r --arg since "$since" '[.blocked[]? | select(.last_seen[0:19] >= $since) | .host
    | select(. != "deb.debian.org:80" and . != "dhi.io:80" and . != "_http._tcp.gateway.docker.internal")] | unique
    | join(" ")' <<<"$policy" 2>>"$log" || true)
  if [ -z "$blocked" ]; then
    pass "the network policy blocks nothing the kit needs"
  else
    fail "the network policy blocks: $blocked"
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
# sbx keeps the policy log of a removed sandbox under its name: only entries after this create count.
since=$(date +%Y-%m-%dT%H:%M:%S)
create

check "java 25 of temurin is the default" \
  '. /opt/java/current/release && case $JAVA_VERSION in 25*) ;; *) exit 1;; esac && grep -qi temurin /opt/java/current/release'
check "JAVA_HOME is /opt/java/current" '[ "$JAVA_HOME" = /opt/java/current ]'
check "java and javac are on PATH" 'java -version && javac -version'
check "the log names the resolved version and a checked sha256" 'grep -q "sha256 ok" /var/log/sbx-java.log'

check "every entry has its link" 'test -x /opt/java/25/bin/java && test -x /opt/java/21/bin/java'
check "the first entry stays the default" '. /opt/java/current/release && case $JAVA_VERSION in 25*) ;; *) exit 1;; esac'
check "toolchains.xml lists 25 and 21 with the marker" \
  'grep -q "sbx-kit-java: managed" ~/.m2/toolchains.xml && grep -q "<version>25</version>" ~/.m2/toolchains.xml && grep -q "<version>21</version>" ~/.m2/toolchains.xml'
check "Maven runs on 21 when JAVA_HOME says so" 'JAVA_HOME=/opt/java/21 ./mvnw -v | grep -q "Java version: 21"'

check "mvn is Maven 3.9.11" 'mvn -v | grep -q "Apache Maven 3.9.11"'
check "the log has a checked sha512 for Maven" 'grep -q "sha512 ok apache-maven-3.9.11" /var/log/sbx-java.log'

check "a Java HTTPS request with no options reaches Central" "$java_https"
check "cacerts holds the proxy authority once" \
  '[ "$(keytool -list -cacerts -storepass changeit 2>/dev/null | grep -c "^sbx-proxy,")" -eq 1 ]'
check "settings.xml has the proxy of this sandbox and the marker" \
  'h=${HTTPS_PROXY#*://}; h=${h%%:*}; grep -q "sbx-kit-java: managed" ~/.m2/settings.xml && grep -q "<host>$h</host>" ~/.m2/settings.xml'
check "the wrapper builds and tests the app" './mvnw -B -q verify'
# before the deploy, which must be blocked
policy_check repo.maven.apache.org:443
check "a deploy to Central fails at the proxy" \
  '[ "$(curl -s -o /dev/null -w "%{http_code}" -X PUT https://repo.maven.apache.org/maven2/probe/x/1/x-1.jar)" = 403 ]'

if [ "$fails" -ne 0 ]; then
  mkdir -p "$repo/scratchpad"
  cp "$log" "$repo/scratchpad/check.log"
fi

remove_sandbox
mac "no sandbox $name is left" sh -c "! sbx ls 2>/dev/null | grep -qw $name"

[ "$fails" -eq 0 ]
